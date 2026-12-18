// mn_shim.cpp — llama.cpp + mtmd 推理的纯 C 封装
#include "mn_shim.h"
#include "llama.h"
#include "mtmd.h"
#include "mtmd-helper.h"

#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <climits>
#include <cmath>
#include <string>
#include <vector>
#include <chrono>
#include <atomic>
#include <new>

// 只初始化一次 llama backend（重复 init 有开销；且 mn_free 不再 free backend，便于后续复用）
static bool g_backend_inited = false;
static inline double mn_now_ms() {
    using namespace std::chrono;
    return duration<double, std::milli>(steady_clock::now().time_since_epoch()).count();
}

struct mn_ctx {
    struct llama_model   *model = nullptr;
    struct llama_context *lctx  = nullptr;
    mtmd_context         *mctx  = nullptr;
    int n_threads = 4;
    int32_t n_batch = 4096;
    int32_t n_ubatch = 512;
    bool vision = false;
    std::string architecture;
    std::string chat_template;
    int32_t add_bos_token = -1;
    int32_t bos_token_id = -1;
    int32_t eos_token_id = -1;
};

struct mn_cancel_token {
    std::atomic<bool> cancelled{false};
};

static const char * const MN_DEFAULT_MEDIA_MARKER = "<__media__>";
static const char * const MN_LFM3_BOS_TEXT = "<|startoftext|>";

static int copy_string_out(const std::string &value, char *out, int out_cap) {
    int len = value.size() > (size_t) INT_MAX ? INT_MAX : (int) value.size();
    if (out && out_cap > 0) {
        int n = len < out_cap - 1 ? len : out_cap - 1;
        if (n > 0) memcpy(out, value.data(), (size_t) n);
        out[n] = '\0';
    }
    return len;
}

static bool valid_template_family(int value) {
    return value >= MN_TEMPLATE_MINICPMV46 && value <= MN_TEMPLATE_QWEN35;
}

static bool valid_thinking_mode(int value) {
    return value >= MN_THINKING_UNAVAILABLE && value <= MN_THINKING_TOGGLEABLE;
}

static bool valid_bos_policy(int value) {
    return value >= MN_BOS_POLICY_TOKENIZER_DEFAULT && value <= MN_BOS_POLICY_TEMPLATE_MANAGED;
}

static bool valid_generation_config(const mn_generation_config *config) {
    return config
        && valid_template_family((int) config->template_family)
        && valid_thinking_mode((int) config->thinking_mode)
        && valid_bos_policy((int) config->bos_policy);
}

static std::string trim_ascii_whitespace(const std::string &value) {
    size_t begin = 0;
    size_t end = value.size();
    while (begin < end) {
        unsigned char c = (unsigned char) value[begin];
        if (c != ' ' && c != '\t' && c != '\n' && c != '\r' && c != '\v' && c != '\f') break;
        ++begin;
    }
    while (end > begin) {
        unsigned char c = (unsigned char) value[end - 1];
        if (c != ' ' && c != '\t' && c != '\n' && c != '\r' && c != '\v' && c != '\f') break;
        --end;
    }
    return value.substr(begin, end - begin);
}

static bool effective_thinking(const mn_generation_config &config) {
    // 模板硬约束优先于调用方配置：这两族永远不能进入思考态。
    if (config.template_family == MN_TEMPLATE_VISIONPSY2
        || config.template_family == MN_TEMPLATE_MINICPMV47
        || config.template_family == MN_TEMPLATE_SMOLVLM2) {
        return false;
    }
    return config.thinking_mode == MN_THINKING_TOGGLEABLE && config.thinking_enabled != 0;
}

static bool allow_tokenizer_bos(const mn_generation_config &config) {
    // LFM3 / SmolVLM2 的模板正文已经自带起始标记；即便调用方误传 tokenizer default，
    // 这里也强制关闭自动补 BOS，保证只出现一次。
    if (config.template_family == MN_TEMPLATE_LFM3 || config.template_family == MN_TEMPLATE_SMOLVLM2) {
        return false;
    }
    return config.bos_policy == MN_BOS_POLICY_TOKENIZER_DEFAULT;
}

// 单条 user 消息（可选一张图）的显式模板。返回完整 prompt 字节数，<0 表示配置/组合非法。
static int render_chat_prompt(const mn_generation_config &config,
                              const char *prompt,
                              bool has_image,
                              const char *media_marker,
                              std::string &out) {
    if (!valid_generation_config(&config) || !prompt) return -1;
    const char *marker = (media_marker && media_marker[0]) ? media_marker : MN_DEFAULT_MEDIA_MARKER;
    const bool think = effective_thinking(config);
    std::string content(prompt);

    switch (config.template_family) {
        case MN_TEMPLATE_QWEN3:
            if (has_image) return -1;   // Qwen3-1.7B 是纯文本模型
            out.clear();
            out += "<|im_start|>user\n";
            out += content;
            out += "<|im_end|>\n<|im_start|>assistant\n";
            if (!think) out += "<think>\n\n</think>\n\n";
            break;

        case MN_TEMPLATE_MINICPMV46: {
            content = trim_ascii_whitespace(content);
            out.clear();
            out += "<|im_start|>user\n";
            if (has_image) {
                out += marker;
                out += "\n";
            }
            out += content;
            out += "<|im_end|>\n<|im_start|>assistant\n";
            out += think ? "<think>\n" : "<think>\n\n</think>\n\n";
            break;
        }

        case MN_TEMPLATE_VISIONPSY2:
            content = trim_ascii_whitespace(content);
            out.clear();
            out += "<|im_start|>user\n";
            if (has_image) out += marker;
            out += content;
            out += "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n";
            break;

        case MN_TEMPLATE_MINICPMV47:
            content = trim_ascii_whitespace(content);
            out.clear();
            out += "<|im_start|>user\n";
            if (has_image) {
                out += marker;
                out += "\n";
            }
            out += content;
            out += "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n";
            break;

        case MN_TEMPLATE_LFM3:
            out.clear();
            out += MN_LFM3_BOS_TEXT;
            out += "\n<|im_start|>user\n";
            if (has_image) out += marker;
            out += content;
            out += "<|im_end|>\n<|im_start|>assistant\n";
            out += think ? "<think>" : "<think></think>";
            break;

        case MN_TEMPLATE_SMOLVLM2:
            out.clear();
            out += "<|im_start|>User:";
            if (has_image) {
                out += marker;
                out += content;
            } else {
                out += " ";
                out += content;
            }
            out += "<end_of_utterance>\nAssistant:";
            break;

        case MN_TEMPLATE_QWEN35:
            content = trim_ascii_whitespace(content);
            out.clear();
            out += "<|im_start|>user\n";
            if (has_image) out += marker;
            out += content;
            out += "<|im_end|>\n<|im_start|>assistant\n";
            out += think ? "<think>\n" : "<think>\n\n</think>\n\n";
            break;

        default:
            return -1;
    }
    return out.size() > (size_t) INT_MAX ? -1 : (int) out.size();
}

static mn_generation_config legacy_generation_config(float temperature, bool thinking) {
    mn_generation_config config{};
    config.template_family = MN_TEMPLATE_MINICPMV46;
    config.thinking_mode = MN_THINKING_TOGGLEABLE;
    config.thinking_enabled = thinking ? 1 : 0;
    config.bos_policy = MN_BOS_POLICY_TOKENIZER_DEFAULT;
    config.temperature = temperature;
    config.top_k = 100;
    config.top_p = 0.95f;
    config.min_p = 0.0f;
    config.repeat_penalty = 1.03f;
    config.repeat_last_n = 64;
    return config;
}

static bool mn_is_cancelled(const mn_cancel_token *token) {
    return token && token->cancelled.load(std::memory_order_acquire);
}

mn_cancel_token * mn_cancel_token_create(void) {
    return new (std::nothrow) mn_cancel_token();
}

void mn_cancel_token_cancel(mn_cancel_token *token) {
    if (token) token->cancelled.store(true, std::memory_order_release);
}

int mn_cancel_token_is_cancelled(const mn_cancel_token *token) {
    return mn_is_cancelled(token) ? 1 : 0;
}

void mn_cancel_token_free(mn_cancel_token *token) {
    delete token;
}

static bool mn_abort_callback(void *data) {
    return mn_is_cancelled(static_cast<const mn_cancel_token *>(data));
}

struct mn_abort_guard {
    mn_ctx *ctx = nullptr;

    mn_abort_guard(mn_ctx *c, mn_cancel_token *token) : ctx(c) {
        if (ctx && ctx->lctx && token) {
            llama_set_abort_callback(ctx->lctx, mn_abort_callback, token);
        }
    }

    ~mn_abort_guard() {
        if (ctx && ctx->lctx) {
            llama_set_abort_callback(ctx->lctx, nullptr, nullptr);
        }
    }
};

// prompt 已占用的 token 之外还能生成多少个；保证 prompt + 输出始终不超过 n_ctx。
static int remaining_gen_tokens(mn_ctx *c, int used, int requested) {
    if (!c || !c->lctx || used < 0 || requested <= 0) return 0;
    int n_ctx = (int)llama_n_ctx(c->lctx);
    if (used >= n_ctx) return 0;
    int remaining = n_ctx - used;
    return requested < remaining ? requested : remaining;
}

static bool contains_ascii_case_insensitive(const std::string &haystack, const char *needle) {
    if (!needle || !needle[0]) return false;
    const size_t n = std::strlen(needle);
    if (n > haystack.size()) return false;
    for (size_t i = 0; i + n <= haystack.size(); ++i) {
        bool matches = true;
        for (size_t j = 0; j < n; ++j) {
            unsigned char a = (unsigned char) haystack[i + j];
            unsigned char b = (unsigned char) needle[j];
            if (a >= 'A' && a <= 'Z') a = (unsigned char) (a - 'A' + 'a');
            if (b >= 'A' && b <= 'Z') b = (unsigned char) (b - 'A' + 'a');
            if (a != b) {
                matches = false;
                break;
            }
        }
        if (matches) return true;
    }
    return false;
}

static bool contains_thinking_close(const std::string &text) {
    return contains_ascii_case_insensitive(text, "</think>")
        || contains_ascii_case_insensitive(text, "</thinking>");
}

// 采样 + 生成循环（文本 prompt 已通过 chunks 送入后，从当前位置续写）
// token_cb：若不为空，每生成一个 token 就回调一次（流式）
// grammar：GBNF 语法（非空时用 llama_sampler_init_grammar 约束输出）
static int generate_loop(mn_ctx *c, char *out, int out_cap, int max_tokens,
                         const mn_generation_config &config,
                         mn_token_cb token_cb = nullptr, void *token_user = nullptr,
                         const char *grammar = nullptr, mn_cancel_token *cancel = nullptr,
                         mn_generation_stats *stats = nullptr,
                         bool context_limited = false) {
    if (!c || !c->lctx) return -1;
    if (mn_is_cancelled(cancel)) return MN_GEN_CANCELLED;
    const llama_vocab *vocab = llama_model_get_vocab(c->model);

    llama_sampler_chain_params scp = llama_sampler_chain_default_params();
    llama_sampler *smpl = llama_sampler_chain_init(scp);
    if (grammar && grammar[0]) {                          // 语法约束（只准出合法 JSON）
        llama_sampler_chain_add(smpl, llama_sampler_init_grammar(vocab, grammar, "root"));
    }
    const float temperature = std::isfinite(config.temperature) ? config.temperature : 0.0f;
    if (temperature <= 0.0f) {
        llama_sampler_chain_add(smpl, llama_sampler_init_greedy());
    } else {
        if (config.top_k > 0) {
            llama_sampler_chain_add(smpl, llama_sampler_init_top_k(config.top_k));
        }
        if (std::isfinite(config.top_p) && config.top_p > 0.0f && config.top_p < 1.0f) {
            llama_sampler_chain_add(smpl, llama_sampler_init_top_p(config.top_p, 1));
        }
        if (std::isfinite(config.min_p) && config.min_p > 0.0f && config.min_p < 1.0f) {
            llama_sampler_chain_add(smpl, llama_sampler_init_min_p(config.min_p, 1));
        }
        if (std::isfinite(config.repeat_penalty)
            && config.repeat_penalty > 0.0f
            && config.repeat_penalty != 1.0f) {
            const int32_t last_n = config.repeat_last_n > 0 ? config.repeat_last_n : 64;
            llama_sampler_chain_add(smpl, llama_sampler_init_penalties(
                llama_vocab_n_tokens(vocab), last_n, config.repeat_penalty, 0.0f, 0.0f));
        }
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
    }

    int written = 0;
    int generated = 0;
    int token_limit = max_tokens;
    bool reasoning_open = effective_thinking(config);
    int reasoning_tokens = 0;
    bool reasoning_budget_applied = false;
    bool answer_budget_applied = false;
    int finish_reason = MN_FINISH_NONE;

    if (reasoning_open && config.thinking_max_tokens > 0
        && config.thinking_max_tokens < token_limit) {
        token_limit = config.thinking_max_tokens;
        reasoning_budget_applied = true;
    }

    std::string acc;
    bool was_cancelled = false;
    while (generated < token_limit) {
        if (mn_is_cancelled(cancel)) {
            was_cancelled = true;
            finish_reason = MN_FINISH_CANCELLED;
            break;
        }
        llama_token id = llama_sampler_sample(smpl, c->lctx, -1);
        if (llama_vocab_is_eog(vocab, id)) {
            finish_reason = MN_FINISH_EOS;
            break;
        }

        char piece[256];
        int n = llama_token_to_piece(vocab, id, piece, sizeof(piece), 0, true);
        if (n < 0) {
            finish_reason = MN_FINISH_ERROR;
            break;
        }
        if (out && written + n < out_cap) {
            memcpy(out + written, piece, n);
            written += n;
        } else {
            finish_reason = MN_FINISH_OUTPUT_LIMIT;
            break;
        }
        if (token_cb) token_cb(piece, n, token_user);   // 流式：逐 token 回调
        if (mn_is_cancelled(cancel)) {
            was_cancelled = true;
            finish_reason = MN_FINISH_CANCELLED;
            break;
        }
        acc.append(piece, n);
        ++generated;

        if (reasoning_open) {
            if (contains_thinking_close(acc)) {
                reasoning_open = false;
                reasoning_tokens = generated;
                if (config.answer_max_tokens > 0) {
                    const int with_answer_budget = generated + config.answer_max_tokens;
                    const int next_limit = with_answer_budget < max_tokens
                        ? with_answer_budget : max_tokens;
                    if (next_limit < token_limit) {
                        token_limit = next_limit;
                        answer_budget_applied = true;
                    } else if (next_limit > token_limit) {
                        token_limit = next_limit;
                    }
                }
            } else if (config.thinking_max_tokens > 0
                       && generated >= config.thinking_max_tokens) {
                finish_reason = (context_limited && max_tokens <= config.thinking_max_tokens)
                    ? MN_FINISH_CONTEXT : MN_FINISH_THINKING_BUDGET;
                break;
            }
        }

        // 喂回解码下一步
        llama_batch batch = llama_batch_get_one(&id, 1);
        if (llama_decode(c->lctx, batch) != 0) {
            was_cancelled = mn_is_cancelled(cancel);
            finish_reason = was_cancelled ? MN_FINISH_CANCELLED : MN_FINISH_ERROR;
            break;
        }
    }
    if (reasoning_open) reasoning_tokens = generated;
    if (finish_reason == MN_FINISH_NONE) {
        if (reasoning_open && reasoning_budget_applied) {
            finish_reason = (context_limited && max_tokens <= config.thinking_max_tokens)
                ? MN_FINISH_CONTEXT : MN_FINISH_THINKING_BUDGET;
        } else {
            finish_reason = context_limited && !answer_budget_applied
                ? MN_FINISH_CONTEXT : MN_FINISH_MAX_TOKENS;
        }
    }
    if (stats) {
        stats->generated_tokens = generated;
        stats->reasoning_tokens = reasoning_tokens;
        stats->effective_max_tokens = token_limit;
        stats->finish_reason = finish_reason;
    }
    if (out && out_cap > 0 && written < out_cap) out[written] = '\0';
    llama_sampler_free(smpl);
    if (was_cancelled || mn_is_cancelled(cancel)) return MN_GEN_CANCELLED;
    return written;
}

static int decode_prompt(mn_ctx *c, std::vector<llama_token> &tokens, mn_cancel_token *cancel) {
    const uint32_t ctx_batch = llama_n_batch(c->lctx);
    const size_t batch_size = ctx_batch > 0 ? (size_t) ctx_batch : (size_t) 1;
    for (size_t offset = 0; offset < tokens.size(); offset += batch_size) {
        if (mn_is_cancelled(cancel)) return MN_GEN_CANCELLED;
        size_t count = tokens.size() - offset;
        if (count > batch_size) count = batch_size;
        llama_batch batch = llama_batch_get_one(tokens.data() + offset, (int32_t)count);
        if (llama_decode(c->lctx, batch) != 0) {
            return mn_is_cancelled(cancel) ? MN_GEN_CANCELLED : -1;
        }
    }
    return mn_is_cancelled(cancel) ? MN_GEN_CANCELLED : 0;
}

static void read_model_metadata(mn_ctx *c) {
    if (!c || !c->model) return;

    char architecture[256] = {};
    const int32_t arch_len = llama_model_meta_val_str(
        c->model, "general.architecture", architecture, sizeof(architecture));
    if (arch_len >= 0) {
        c->architecture = architecture;
    }

    const char *chat_template = llama_model_chat_template(c->model, nullptr);
    if (chat_template) {
        c->chat_template = chat_template;
    }

    const llama_vocab *vocab = llama_model_get_vocab(c->model);
    if (vocab) {
        c->add_bos_token = llama_vocab_get_add_bos(vocab) ? 1 : 0;
        c->bos_token_id = (int32_t) llama_vocab_bos(vocab);
        c->eos_token_id = (int32_t) llama_vocab_eos(vocab);
    }

    fprintf(stderr,
            "[mn_load] arch=%s template=%d bytes=%d add_bos=%d bos=%d eos=%d\n",
            c->architecture.empty() ? "<unknown>" : c->architecture.c_str(),
            c->chat_template.empty() ? 0 : 1,
            c->chat_template.size() > (size_t) INT_MAX ? -1 : (int) c->chat_template.size(),
            c->add_bos_token,
            c->bos_token_id,
            c->eos_token_id);
}

// 共享：加载模型
mn_ctx * mn_load(const char *model_path, const char *mmproj_path, int n_threads) {
    return mn_load_ex(model_path, mmproj_path, n_threads, nullptr);
}

mn_ctx * mn_load_ex(const char *model_path, const char *mmproj_path, int n_threads,
                    const mn_context_config *context_config) {
    if (!model_path) return nullptr;
    if (!g_backend_inited) { llama_backend_init(); g_backend_inited = true; }

    int32_t n_ctx = context_config && context_config->n_ctx > 0 ? context_config->n_ctx : 4096;
    int32_t n_batch = context_config && context_config->n_batch > 0 ? context_config->n_batch : n_ctx;
    if (n_batch > n_ctx) n_batch = n_ctx;
    int32_t n_ubatch = context_config && context_config->n_ubatch > 0
        ? context_config->n_ubatch
        : (n_batch < 512 ? n_batch : 512);
    if (n_ubatch > n_batch) n_ubatch = n_batch;

    double t0 = mn_now_ms();
    auto *c = new mn_ctx();
    c->n_threads = n_threads > 0 ? n_threads : 4;
    c->n_batch = n_batch;
    c->n_ubatch = n_ubatch;

    llama_model_params mparams = llama_model_default_params();
#if TARGET_OS_SIMULATOR
    mparams.n_gpu_layers = 0;   // 模拟器 Metal 支持不完整 → 纯 CPU
#else
    mparams.n_gpu_layers = 99;  // 真机走 Metal（全量 offload）
#endif
    c->model = llama_model_load_from_file(model_path, mparams);
    if (!c->model) { delete c; return nullptr; }
    double t1 = mn_now_ms();
    read_model_metadata(c);

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx     = n_ctx;  // 由 ModelDescriptor.context 驱动；默认 4096 足够图像切片 + prompt
    // n_batch 必须 >= 一次 llama_decode 提交的 token 数（≥ prompt token 数），否则 Debug 下 GGML_ASSERT → abort。
    // 旧值 1024 只够老版短 prompt；Agent 的 systemPrompt（12 个工具的 JSON Schema）约 2961 字 → token 数可能 >1024 → 崩。
    cparams.n_batch   = n_batch;
    cparams.n_ubatch  = n_ubatch;
    cparams.n_threads = c->n_threads;
    cparams.n_threads_batch = c->n_threads;
    c->lctx = llama_init_from_model(c->model, cparams);
    if (!c->lctx) { llama_model_free(c->model); delete c; return nullptr; }
    double t2 = mn_now_ms();

    if (mmproj_path && mmproj_path[0]) {
        mtmd_context_params mp = mtmd_context_params_default();
#if TARGET_OS_SIMULATOR
        mp.use_gpu = false;   // 模拟器 CPU
#else
        mp.use_gpu = true;    // 真机视觉编码走 GPU
#endif
        mp.print_timings = false;
        if (context_config && context_config->image_max_tokens > 0) {
            mp.image_max_tokens = context_config->image_max_tokens;
        }
        c->mctx = mtmd_init_from_file(mmproj_path, c->model, mp);
        if (!c->mctx) {
            // 真机 Metal 初始化失败时退回 CPU 视觉编码，避免文本可用但识图永久不可用。
            fprintf(stderr, "[mn_load] mtmd GPU 初始化失败，改用 CPU 重试\n");
            mp.use_gpu = false;
            c->mctx = mtmd_init_from_file(mmproj_path, c->model, mp);
        }
        if (!c->mctx) {
            fprintf(stderr, "[mn_load] mtmd 初始化失败（mmproj 与当前 llama.cpp 不兼容或内存不足）\n");
        }
        if (c->mctx) c->vision = mtmd_support_vision(c->mctx);
    }
    double t3 = mn_now_ms();
    fprintf(stderr, "[mn_load] model=%.0fms ctx=%.0fms mtmd=%.0fms total=%.0fms\n",
            t1 - t0, t2 - t1, t3 - t2, t3 - t0);
    return c;
}

void mn_free(mn_ctx *c) {
    if (!c) return;
    if (c->mctx) mtmd_free(c->mctx);
    if (c->lctx) llama_free(c->lctx);
    if (c->model) llama_model_free(c->model);
    delete c;
    // 不调 llama_backend_free()：backend 保持初始化态，下次 mn_load 复用（避免重复 init 开销）
}

int mn_support_vision(const mn_ctx *c) {
    return (c && c->vision) ? 1 : 0;
}

int mn_get_model_metadata(const mn_ctx *c, mn_model_metadata *metadata) {
    if (!c || !metadata) return -1;
    metadata->chat_template_present = c->chat_template.empty() ? 0 : 1;
    metadata->chat_template_length =
        c->chat_template.size() > (size_t) INT_MAX ? INT_MAX : (int32_t) c->chat_template.size();
    metadata->add_bos_token = c->add_bos_token;
    metadata->bos_token_id = c->bos_token_id;
    metadata->eos_token_id = c->eos_token_id;
    return 0;
}

int mn_copy_model_architecture(const mn_ctx *c, char *out, int out_cap) {
    if (!c) return -1;
    return copy_string_out(c->architecture, out, out_cap);
}

int mn_copy_chat_template(const mn_ctx *c, char *out, int out_cap) {
    if (!c) return -1;
    return copy_string_out(c->chat_template, out, out_cap);
}

int mn_render_chat_prompt(const mn_generation_config *config, const char *prompt,
                          int has_image, char *out, int out_cap) {
    if (!config) return -1;
    std::string full;
    if (render_chat_prompt(*config, prompt, has_image != 0, MN_DEFAULT_MEDIA_MARKER, full) < 0) {
        return -1;
    }
    return copy_string_out(full, out, out_cap);
}

// MARK: - 纯文本推理

static int generate_text_impl(mn_ctx *c,
                              const char *prompt,
                              char *out,
                              int out_cap,
                              int max_tokens,
                              const mn_generation_config &config,
                              mn_token_cb token_cb,
                              void *token_user,
                              const char *grammar,
                              mn_cancel_token *cancel,
                              mn_generation_stats *stats = nullptr) {
    if (stats) {
        *stats = {};
        stats->finish_reason = MN_FINISH_ERROR;
    }
    if (!c || !c->model || !c->lctx || !prompt || !valid_generation_config(&config)) return -1;
    if (out && out_cap > 0) out[0] = '\0';
    if (mn_is_cancelled(cancel)) {
        if (stats) stats->finish_reason = MN_FINISH_CANCELLED;
        return MN_GEN_CANCELLED;
    }
    mn_abort_guard abort_guard(c, cancel);

    std::string full;
    if (render_chat_prompt(config, prompt, false, nullptr, full) < 0) return -1;
    if (full.size() > (size_t) INT_MAX) return -1;

    const llama_vocab *vocab = llama_model_get_vocab(c->model);
    const bool add_special = allow_tokenizer_bos(config);
    int n_tok = -llama_tokenize(
        vocab, full.data(), (int32_t) full.size(), nullptr, 0, add_special, true);
    if (n_tok <= 0) return -1;
    std::vector<llama_token> toks((size_t) n_tok);
    if (llama_tokenize(vocab, full.data(), (int32_t) full.size(), toks.data(), n_tok,
                       add_special, true) < 0) {
        return -1;
    }
    if (stats) {
        stats->prompt_tokens = n_tok;
        stats->finish_reason = MN_FINISH_NONE;
    }

    // 保护：prompt 与生成 token 合计不能超过 n_ctx，否则 llama_decode 可能断言退出。
    int gen_tokens = remaining_gen_tokens(c, n_tok, max_tokens);
    if (gen_tokens <= 0) {
        if (stats) stats->finish_reason = MN_FINISH_CONTEXT;
        fprintf(stderr, "[mn_shim] prompt token %d 无剩余上下文 → 拒绝\n", n_tok);
        return -1;
    }
    if (stats) stats->effective_max_tokens = gen_tokens;

    llama_memory_clear(llama_get_memory(c->lctx), true);
    if (mn_is_cancelled(cancel)) {
        if (stats) stats->finish_reason = MN_FINISH_CANCELLED;
        return MN_GEN_CANCELLED;
    }
    int decode_result = decode_prompt(c, toks, cancel);
    if (decode_result != 0) {
        if (stats) {
            stats->finish_reason = decode_result == MN_GEN_CANCELLED
                ? MN_FINISH_CANCELLED : MN_FINISH_ERROR;
        }
        return decode_result;
    }

    return generate_loop(c, out, out_cap, gen_tokens, config,
                         token_cb, token_user, grammar, cancel, stats,
                         max_tokens > gen_tokens);
}

int mn_gen_text_ex(mn_ctx *c, const char *prompt, char *out, int out_cap,
                   int max_tokens, const mn_generation_config *config) {
    if (!config) return -1;
    return generate_text_impl(c, prompt, out, out_cap, max_tokens, *config,
                              nullptr, nullptr, nullptr, nullptr);
}

int mn_gen_text_ex_cancellable(mn_ctx *c, const char *prompt, char *out, int out_cap,
                               int max_tokens, const mn_generation_config *config,
                               mn_cancel_token *cancel) {
    if (!config) return -1;
    return generate_text_impl(c, prompt, out, out_cap, max_tokens, *config,
                              nullptr, nullptr, nullptr, cancel);
}

int mn_gen_text_stream_ex(mn_ctx *c, const char *prompt,
                          mn_token_cb token_cb, void *user,
                          char *out, int out_cap, int max_tokens,
                          const mn_generation_config *config,
                          const char *grammar) {
    if (!config) return -1;
    return generate_text_impl(c, prompt, out, out_cap, max_tokens, *config,
                              token_cb, user, grammar, nullptr);
}

int mn_gen_text_stream_ex_cancellable(mn_ctx *c, const char *prompt,
                                      mn_token_cb token_cb, void *user,
                                      char *out, int out_cap, int max_tokens,
                                      const mn_generation_config *config,
                                      const char *grammar,
                                      mn_cancel_token *cancel) {
    if (!config) return -1;
    return generate_text_impl(c, prompt, out, out_cap, max_tokens, *config,
                              token_cb, user, grammar, cancel);
}

int mn_gen_text_stream_ex_cancellable_stats(
    mn_ctx *c, const char *prompt,
    mn_token_cb token_cb, void *user,
    char *out, int out_cap, int max_tokens,
    const mn_generation_config *config,
    const char *grammar,
    mn_cancel_token *cancel,
    mn_generation_stats *stats) {
    if (stats) {
        *stats = {};
        stats->finish_reason = MN_FINISH_ERROR;
    }
    if (!config) return -1;
    return generate_text_impl(c, prompt, out, out_cap, max_tokens, *config,
                              token_cb, user, grammar, cancel, stats);
}

// MARK: - 旧版文本 wrapper（保留 MiniCPM-V 4.6 ChatML + tokenizer 默认 BOS 行为）

int mn_gen_text(mn_ctx *c, const char *prompt, char *out, int out_cap,
                int max_tokens, float temperature) {
    return mn_gen_text_cancellable(c, prompt, out, out_cap, max_tokens, temperature, nullptr);
}

int mn_gen_text_cancellable(mn_ctx *c, const char *prompt, char *out, int out_cap,
                            int max_tokens, float temperature, mn_cancel_token *cancel) {
    const mn_generation_config config = legacy_generation_config(temperature, false);
    return mn_gen_text_ex_cancellable(c, prompt, out, out_cap, max_tokens, &config, cancel);
}

int mn_gen_text_stream(mn_ctx *c, const char *prompt, mn_token_cb token_cb, void *user,
                       char *out, int out_cap, int max_tokens, float temperature, int enable_thinking,
                       const char *grammar) {
    return mn_gen_text_stream_cancellable(c, prompt, token_cb, user, out, out_cap, max_tokens, temperature,
                                          enable_thinking, grammar, nullptr);
}

int mn_gen_text_stream_cancellable(mn_ctx *c, const char *prompt, mn_token_cb token_cb, void *user,
                                   char *out, int out_cap, int max_tokens, float temperature,
                                   int enable_thinking, const char *grammar, mn_cancel_token *cancel) {
    const mn_generation_config config = legacy_generation_config(temperature, enable_thinking != 0);
    return mn_gen_text_stream_ex_cancellable(
        c, prompt, token_cb, user, out, out_cap, max_tokens, &config, grammar, cancel);
}

// MARK: - 图文推理

static int generate_image_impl(mn_ctx *c,
                               const char *prompt,
                               const uint8_t *rgb,
                               int w,
                               int h,
                               char *out,
                               int out_cap,
                               int max_tokens,
                               const mn_generation_config &config,
                               mn_cancel_token *cancel) {
    if (!c || !c->lctx || !prompt || !rgb || w <= 0 || h <= 0
        || !valid_generation_config(&config)) {
        fprintf(stderr, "[mn_shim] image: 参数无效\n");
        return MN_IMAGE_ERR_INVALID;
    }
    if (!c->mctx) {
        fprintf(stderr, "[mn_shim] image: 视觉组件未初始化\n");
        return MN_IMAGE_ERR_MTMD;
    }
    if (out && out_cap > 0) out[0] = '\0';
    if (mn_is_cancelled(cancel)) return MN_GEN_CANCELLED;
    mn_abort_guard abort_guard(c, cancel);

    std::string full;
    const char *marker = mtmd_default_marker();
    if (render_chat_prompt(config, prompt, true, marker, full) < 0) {
        fprintf(stderr, "[mn_shim] image: 模板渲染失败 template=%d\n", (int) config.template_family);
        return MN_IMAGE_ERR_RENDER;
    }

    // 构造 bitmap（RGB888）
    mtmd_bitmap *bitmap = mtmd_bitmap_init(w, h, rgb);
    if (!bitmap) {
        fprintf(stderr, "[mn_shim] image: bitmap 初始化失败 %dx%d\n", w, h);
        return MN_IMAGE_ERR_INVALID;
    }

    mtmd_input_text itext{};
    itext.text = full.c_str();
    itext.text_len = full.size();
    itext.add_special = allow_tokenizer_bos(config);
    itext.parse_special = true;

    mtmd_input_chunks *chunks = mtmd_input_chunks_init();
    if (!chunks) {
        mtmd_bitmap_free(bitmap);
        return MN_IMAGE_ERR_INVALID;
    }
    const mtmd_bitmap *bmp_arr[1] = { bitmap };
    int32_t r = mtmd_tokenize(c->mctx, chunks, &itext, bmp_arr, 1);
    if (r != 0) {
        fprintf(stderr, "[mn_shim] image: mtmd_tokenize 失败 code=%d prompt=%zu字\n",
                r, strlen(prompt));
        mtmd_bitmap_free(bitmap);
        mtmd_input_chunks_free(chunks);
        return MN_IMAGE_ERR_TOKENIZE;
    }
    const size_t n_chunks = mtmd_input_chunks_size(chunks);
    size_t input_tokens = 0;
    for (size_t i = 0; i < n_chunks; i++) {
        const mtmd_input_chunk *chunk = mtmd_input_chunks_get(chunks, i);
        if (!chunk) {
            mtmd_bitmap_free(bitmap);
            mtmd_input_chunks_free(chunks);
            return MN_IMAGE_ERR_TOKENIZE;
        }
        input_tokens += mtmd_input_chunk_get_n_tokens(chunk);
    }
    const uint32_t n_ctx = llama_n_ctx(c->lctx);
    if (input_tokens >= (size_t) n_ctx) {
        fprintf(stderr, "[mn_shim] mtmd input tokens %zu >= n_ctx %u → 拒绝\n",
                input_tokens, n_ctx);
        mtmd_bitmap_free(bitmap);
        mtmd_input_chunks_free(chunks);
        return MN_IMAGE_ERR_CONTEXT;
    }
    if (mn_is_cancelled(cancel)) {
        mtmd_bitmap_free(bitmap);
        mtmd_input_chunks_free(chunks);
        return MN_GEN_CANCELLED;
    }

    llama_memory_clear(llama_get_memory(c->lctx), true);

    int32_t eval_batch = (int32_t) llama_n_batch(c->lctx);
    if (eval_batch <= 0) eval_batch = 1024;
    llama_pos n_past = 0;
    int32_t eval_result = 0;
    if (cancel) {
        for (size_t i = 0; i < n_chunks; i++) {
            if (mn_is_cancelled(cancel)) {
                eval_result = MN_GEN_CANCELLED;
                break;
            }
            const mtmd_input_chunk *chunk = mtmd_input_chunks_get(chunks, i);
            if (!chunk) {
                eval_result = -1;
                break;
            }
            if (mtmd_helper_eval_chunk_single(c->mctx, c->lctx, chunk, n_past, 0, eval_batch,
                                              i + 1 == n_chunks, &n_past) != 0) {
                eval_result = mn_is_cancelled(cancel) ? MN_GEN_CANCELLED : -1;
                break;
            }
        }
    } else if (mtmd_helper_eval_chunks(c->mctx, c->lctx, chunks, 0, 0, eval_batch, true, &n_past) != 0) {
        eval_result = -1;
    }
    if (eval_result != 0) {
        fprintf(stderr, "[mn_shim] image: eval 失败 code=%d input_tokens=%zu eval_batch=%d\n",
                eval_result, input_tokens, eval_batch);
        mtmd_bitmap_free(bitmap);
        mtmd_input_chunks_free(chunks);
        return eval_result == MN_GEN_CANCELLED ? MN_GEN_CANCELLED : MN_IMAGE_ERR_EVAL;
    }
    if (mn_is_cancelled(cancel)) {
        mtmd_bitmap_free(bitmap);
        mtmd_input_chunks_free(chunks);
        return MN_GEN_CANCELLED;
    }

    int gen_tokens = remaining_gen_tokens(c, (int) n_past, max_tokens);
    if (gen_tokens <= 0) {
        fprintf(stderr, "[mn_shim] image: 剩余上下文为 0 n_past=%d n_ctx=%u\n",
                (int) n_past, (unsigned) n_ctx);
        mtmd_bitmap_free(bitmap);
        mtmd_input_chunks_free(chunks);
        return MN_IMAGE_ERR_CONTEXT;
    }
    int written = generate_loop(c, out, out_cap, gen_tokens, config,
                                nullptr, nullptr, nullptr, cancel);
    mtmd_bitmap_free(bitmap);
    mtmd_input_chunks_free(chunks);
    if (written < 0 && written != MN_GEN_CANCELLED) {
        fprintf(stderr, "[mn_shim] image: 生成阶段失败 code=%d\n", written);
        return MN_IMAGE_ERR_DECODE;
    }
    return written;
}

int mn_gen_image_ex(mn_ctx *c, const char *prompt,
                    const uint8_t *rgb, int w, int h,
                    char *out, int out_cap, int max_tokens,
                    const mn_generation_config *config) {
    if (!config) return -1;
    return generate_image_impl(c, prompt, rgb, w, h, out, out_cap, max_tokens, *config, nullptr);
}

int mn_gen_image_ex_cancellable(mn_ctx *c, const char *prompt,
                                const uint8_t *rgb, int w, int h,
                                char *out, int out_cap, int max_tokens,
                                const mn_generation_config *config,
                                mn_cancel_token *cancel) {
    if (!config) return -1;
    return generate_image_impl(c, prompt, rgb, w, h, out, out_cap, max_tokens, *config, cancel);
}

// MARK: - 旧版图文 wrapper

int mn_gen_image(mn_ctx *c, const char *prompt,
                 const uint8_t *rgb, int w, int h,
                 char *out, int out_cap, int max_tokens, float temperature) {
    return mn_gen_image_cancellable(c, prompt, rgb, w, h, out, out_cap, max_tokens, temperature, nullptr);
}

int mn_gen_image_cancellable(mn_ctx *c, const char *prompt,
                             const uint8_t *rgb, int w, int h,
                             char *out, int out_cap, int max_tokens, float temperature,
                             mn_cancel_token *cancel) {
    const mn_generation_config config = legacy_generation_config(temperature, false);
    return mn_gen_image_ex_cancellable(c, prompt, rgb, w, h, out, out_cap, max_tokens, &config, cancel);
}
