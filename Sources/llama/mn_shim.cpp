// mn_shim.cpp — llama.cpp + mtmd 推理的纯 C 封装
#include "mn_shim.h"
#include "llama.h"
#include "mtmd.h"
#include "mtmd-helper.h"

#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <string>
#include <vector>

struct mn_ctx {
    struct llama_model   *model = nullptr;
    struct llama_context *lctx  = nullptr;
    mtmd_context         *mctx  = nullptr;
    int n_threads = 4;
    bool vision = false;
};

// 采样 + 生成循环（文本 prompt 已通过 chunks 送入后，从当前位置续写）
static int generate_loop(mn_ctx *c, char *out, int out_cap, int max_tokens, float temperature) {
    if (!c || !c->lctx) return -1;
    const llama_vocab *vocab = llama_model_get_vocab(c->model);

    // 采样器链：top_k + top_p + temp + dist（temperature<=0 用 greedy）
    llama_sampler_chain_params scp = llama_sampler_chain_default_params();
    llama_sampler *smpl = llama_sampler_chain_init(scp);
    if (temperature <= 0.0f) {
        llama_sampler_chain_add(smpl, llama_sampler_init_greedy());
    } else {
        llama_sampler_chain_add(smpl, llama_sampler_init_top_k(40));
        llama_sampler_chain_add(smpl, llama_sampler_init_top_p(0.9f, 1));
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
    }

    int written = 0;
    int n_cur = 0;
    std::string acc;
    for (int i = 0; i < max_tokens; i++) {
        llama_token id = llama_sampler_sample(smpl, c->lctx, -1);
        if (llama_vocab_is_eog(vocab, id)) break;

        char piece[256];
        int n = llama_token_to_piece(vocab, id, piece, sizeof(piece), 0, true);
        if (n < 0) break;
        if (written + n < out_cap) {
            memcpy(out + written, piece, n);
            written += n;
        } else break;
        acc.append(piece, n);

        // 喂回解码下一步
        llama_batch batch = llama_batch_get_one(&id, 1);
        if (llama_decode(c->lctx, batch) != 0) break;
        n_cur++;
    }
    if (written < out_cap) out[written] = '\0';
    llama_sampler_free(smpl);
    return written;
}

// 共享：加载模型
mn_ctx * mn_load(const char *model_path, const char *mmproj_path, int n_threads) {
    if (!model_path) return nullptr;
    llama_backend_init();

    auto *c = new mn_ctx();
    c->n_threads = n_threads > 0 ? n_threads : 4;

    llama_model_params mparams = llama_model_default_params();
#if TARGET_OS_SIMULATOR
    mparams.n_gpu_layers = 0;   // 模拟器 Metal 支持不完整 → 纯 CPU
#else
    mparams.n_gpu_layers = 99;  // 真机走 Metal（全量 offload）
#endif
    c->model = llama_model_load_from_file(model_path, mparams);
    if (!c->model) { delete c; return nullptr; }

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx     = 2048;
    cparams.n_batch   = 512;
    cparams.n_threads = c->n_threads;
    cparams.n_threads_batch = c->n_threads;
    c->lctx = llama_init_from_model(c->model, cparams);
    if (!c->lctx) { llama_model_free(c->model); delete c; return nullptr; }

    if (mmproj_path && mmproj_path[0]) {
        mtmd_context_params mp = mtmd_context_params_default();
#if TARGET_OS_SIMULATOR
        mp.use_gpu = false;   // 模拟器 CPU
#else
        mp.use_gpu = true;    // 真机视觉编码走 GPU
#endif
        mp.print_timings = false;
        c->mctx = mtmd_init_from_file(mmproj_path, c->model, mp);
        if (c->mctx) c->vision = mtmd_support_vision(c->mctx);
    }
    return c;
}

void mn_free(mn_ctx *c) {
    if (!c) return;
    if (c->mctx) mtmd_free(c->mctx);
    if (c->lctx) llama_free(c->lctx);
    if (c->model) llama_model_free(c->model);
    delete c;
    llama_backend_free();
}

int mn_support_vision(const mn_ctx *c) {
    return (c && c->vision) ? 1 : 0;
}

// 纯文本推理
int mn_gen_text(mn_ctx *c, const char *prompt, char *out, int out_cap,
                int max_tokens, float temperature) {
    if (!c || !c->model || !c->lctx || !prompt) return -1;
    out[0] = '\0';

    const llama_vocab *vocab = llama_model_get_vocab(c->model);
    bool add_special = true;
    // tokenize
    int n_tok = -llama_tokenize(vocab, prompt, (int)strlen(prompt), nullptr, 0, add_special, true);
    if (n_tok <= 0) return -1;
    std::vector<llama_token> toks(n_tok);
    if (llama_tokenize(vocab, prompt, (int)strlen(prompt), toks.data(), n_tok, add_special, true) < 0)
        return -1;

    // 预处理：先清空 KV
    llama_memory_clear(llama_get_memory(c->lctx), true);

    // 分批 decode prompt
    llama_batch batch = llama_batch_get_one(toks.data(), n_tok);
    if (llama_decode(c->lctx, batch) != 0) return -1;

    return generate_loop(c, out, out_cap, max_tokens, temperature);
}

// 图文推理
int mn_gen_image(mn_ctx *c, const char *prompt,
                 const uint8_t *rgb, int w, int h,
                 char *out, int out_cap, int max_tokens, float temperature) {
    if (!c || !c->mctx || !c->lctx || !prompt || !rgb) return -1;
    out[0] = '\0';

    // 构造 bitmap（RGB888）
    mtmd_bitmap *bitmap = mtmd_bitmap_init(w, h, rgb);
    if (!bitmap) return -1;

    // 图文混合 prompt：用默认 marker 包裹图像占位，再拼接文本
    std::string full = std::string(mtmd_default_marker()) + "\n" + prompt;
    mtmd_input_text itext;
    itext.text = full.c_str();
    itext.text_len = full.size();
    itext.add_special = true;
    itext.parse_special = true;

    mtmd_input_chunks *chunks = mtmd_input_chunks_init();
    const mtmd_bitmap *bmp_arr[1] = { bitmap };
    int32_t r = mtmd_tokenize(c->mctx, chunks, &itext, bmp_arr, 1);
    if (r != 0) { mtmd_bitmap_free(bitmap); mtmd_input_chunks_free(chunks); return -1; }

    llama_memory_clear(llama_get_memory(c->lctx), true);

    llama_pos n_past = 0;
    if (mtmd_helper_eval_chunks(c->mctx, c->lctx, chunks, 0, 0, 512, true, &n_past) != 0) {
        mtmd_bitmap_free(bitmap); mtmd_input_chunks_free(chunks); return -1;
    }

    int written = generate_loop(c, out, out_cap, max_tokens, temperature);
    mtmd_bitmap_free(bitmap);
    mtmd_input_chunks_free(chunks);
    return written;
}
