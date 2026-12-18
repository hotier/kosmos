// mn_shim.h — 纯 C 接口，供 Swift 通过 `import llama` 调用 llama.cpp + mtmd 推理
#ifndef MN_SHIM_H
#define MN_SHIM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct mn_ctx mn_ctx;
typedef struct mn_cancel_token mn_cancel_token;

#define MN_GEN_CANCELLED (-2)

// 图像生成的失败阶段（Swift 侧映射为可读原因）。
#define MN_IMAGE_ERR_INVALID (-10)   // 参数/图片缓冲无效
#define MN_IMAGE_ERR_MTMD (-11)      // 视觉组件未初始化
#define MN_IMAGE_ERR_RENDER (-12)    // 聊天模板渲染失败
#define MN_IMAGE_ERR_TOKENIZE (-13)  // 图文 tokenize 失败
#define MN_IMAGE_ERR_CONTEXT (-14)   // 输入或剩余上下文不足
#define MN_IMAGE_ERR_EVAL (-15)      // 图像编码/解码失败
#define MN_IMAGE_ERR_DECODE (-16)    // 生成阶段失败

// 与 ModelDescriptor.templateFamily 一一对应。渲染范围是「单条 user 消息 + 可选图片」，
// 不实现 Jinja；每条规则都是从内置 GGUF 的内嵌模板提炼出的固定字节形态。
typedef enum mn_prompt_template_family {
    MN_TEMPLATE_MINICPMV46 = 0,   // ChatML；可选 thinking（开启时预填 "<think>\n"）
    MN_TEMPLATE_QWEN3 = 1,        // ChatML；可选 thinking（开启时不预填 think）
    MN_TEMPLATE_VISIONPSY2 = 2,   // ChatML；强制空 think；图片 marker 后紧接文本
    MN_TEMPLATE_MINICPMV47 = 3,   // ChatML；强制空 think；图文内容以换行分隔
    MN_TEMPLATE_LFM3 = 4,         // 显式 bos_token；<think></think> / <think>
    MN_TEMPLATE_SMOLVLM2 = 5,     // User:/Assistant: + <end_of_utterance>
    MN_TEMPLATE_QWEN35 = 6,       // ChatML；图文 marker 紧接正文；可选 thinking
} mn_prompt_template_family;

// thinking 能力与渲染模式。即使调用方把 thinking_enabled 设为 1，
// UNAVAILABLE / FORCED_OFF 族也不会渲染思考入口。
typedef enum mn_thinking_mode {
    MN_THINKING_UNAVAILABLE = 0,
    MN_THINKING_FORCED_OFF = 1,
    MN_THINKING_TOGGLEABLE = 2,
} mn_thinking_mode;

// 模板作用域：由谁负责提供 BOS。
// TEMPLATE_MANAGED 与 DISABLED 都关闭 tokenizer 自动 BOS；前者表示模板正文自带起始标记
// （LFM3 的 <|startoftext|>、SmolVLM2 的 <|im_start|>），绝不能再次自动补 BOS。
typedef enum mn_bos_policy {
    MN_BOS_POLICY_TOKENIZER_DEFAULT = 0,
    MN_BOS_POLICY_DISABLED = 1,
    MN_BOS_POLICY_TEMPLATE_MANAGED = 2,
} mn_bos_policy;

typedef struct mn_generation_config {
    mn_prompt_template_family template_family;
    mn_thinking_mode thinking_mode;
    int32_t thinking_enabled;
    mn_bos_policy bos_policy;
    float temperature;       // <= 0 使用 greedy
    int32_t top_k;           // <= 0 关闭 top-k
    float top_p;             // <= 0 或 >= 1 关闭 top-p
    float min_p;             // <= 0 或 >= 1 关闭 min-p
    float repeat_penalty;    // <= 0 或 == 1 关闭 repetition penalty
    int32_t repeat_last_n;
    int32_t thinking_max_tokens; // 0 = 不单独限制；思考闭合前最多生成
    int32_t answer_max_tokens;   // 0 = 不单独限制；思考闭合后最终回答最多生成
} mn_generation_config;

#define MN_FINISH_NONE 0
#define MN_FINISH_EOS 1
#define MN_FINISH_MAX_TOKENS 2
#define MN_FINISH_THINKING_BUDGET 3
#define MN_FINISH_CONTEXT 4
#define MN_FINISH_OUTPUT_LIMIT 5
#define MN_FINISH_CANCELLED 6
#define MN_FINISH_ERROR 7

typedef struct mn_generation_stats {
    int32_t prompt_tokens;
    int32_t generated_tokens;
    int32_t reasoning_tokens;
    int32_t effective_max_tokens;
    int32_t finish_reason;
} mn_generation_stats;

typedef struct mn_context_config {
    int32_t n_ctx;
    int32_t n_batch;
    int32_t n_ubatch;
    int32_t image_max_tokens; // <= 0 使用 mtmd 模型默认值
} mn_context_config;

typedef struct mn_model_metadata {
    int32_t chat_template_present;
    int32_t chat_template_length;
    int32_t add_bos_token;   // -1 = 元数据未声明，0 = false，1 = true
    int32_t bos_token_id;
    int32_t eos_token_id;
} mn_model_metadata;

// 日志回调（可选，打印到 stdout 或转发）
typedef void (*mn_log_cb)(const char *msg);

// 流式 token 回调：每生成一个 token 调一次（piece 可能不是合法 UTF-8 的完整字符，调用方自行拼接）
typedef void (*mn_token_cb)(const char *piece, int n, void *user);

// 加载模型。mmproj_path 为空(NULL) 表示纯文本模型。
// 返回句柄；失败返回 NULL。
mn_ctx * mn_load(const char *model_path, const char *mmproj_path, int n_threads);
// 带上下文配置的加载入口；context_config 为 NULL 或字段 <=0 时采用 4096 / 4096 / 512。
mn_ctx * mn_load_ex(const char *model_path, const char *mmproj_path, int n_threads,
                    const mn_context_config *context_config);
void     mn_free(mn_ctx *ctx);

// 加载后读取的 GGUF 元数据与内嵌 chat template（只用于诊断/形态校验）。
// 返回值 0 表示已填写 metadata，<0 表示 ctx/metadata 无效。
int mn_get_model_metadata(const mn_ctx *ctx, mn_model_metadata *metadata);
// 拷贝 general.architecture（UTF-8 + NUL）；返回完整字节数（不含 NUL）。
int mn_copy_model_architecture(const mn_ctx *ctx, char *out, int out_cap);
// 拷贝 tokenizer.chat_template（UTF-8 + NUL）；返回完整字节数（不含 NUL）。
// out == NULL / out_cap == 0 时可直接查询长度；缓冲不足时安全截断并补 NUL。
int mn_copy_chat_template(const mn_ctx *ctx, char *out, int out_cap);

// 跨线程取消令牌：Swift 取消处理器置位，推理线程在 token/chunk 间读取并终止。
mn_cancel_token * mn_cancel_token_create(void);
void              mn_cancel_token_cancel(mn_cancel_token *token);
int               mn_cancel_token_is_cancelled(const mn_cancel_token *token);
void              mn_cancel_token_free(mn_cancel_token *token);

// 是否为视觉模型（已加载 mmproj 且支持 vision）
int      mn_support_vision(const mn_ctx *ctx);

// 仅渲染提示词（不 tokenize、不加载模型），用于诊断与字节级快照测试。
// has_image != 0 时在对应模板位置插入 <__media__>。返回完整字节数；失败返回 <0。
int      mn_render_chat_prompt(const mn_generation_config *config, const char *prompt,
                               int has_image, char *out, int out_cap);

// MARK: 旧版兼容入口（等价于 MiniCPM-V 4.6 ChatML + tokenizer 默认 BOS 策略）

// 纯文本推理。prompt 输入，out 输出缓冲，out_cap 容量。返回写入字节数，<0 失败。
int      mn_gen_text(mn_ctx *ctx, const char *prompt, char *out, int out_cap,
                     int max_tokens, float temperature);

// 图文推理（需视觉模型）。rgb 为 RGB888 像素，w*h*3 字节。
int      mn_gen_image(mn_ctx *ctx, const char *prompt,
                      const uint8_t *rgb, int w, int h,
                      char *out, int out_cap,
                      int max_tokens, float temperature);

// 可取消版本：取消时尽快返回 MN_GEN_CANCELLED（普通失败仍返回 <0）。
int      mn_gen_text_cancellable(mn_ctx *ctx, const char *prompt, char *out, int out_cap,
                                 int max_tokens, float temperature,
                                 mn_cancel_token *cancel);
int      mn_gen_image_cancellable(mn_ctx *ctx, const char *prompt,
                                  const uint8_t *rgb, int w, int h,
                                  char *out, int out_cap,
                                  int max_tokens, float temperature,
                                  mn_cancel_token *cancel);

// 流式文本推理：每生成一个 token 就回调 token_cb(piece, n, user)。
// enable_thinking: 1 = 开 thinking（<think>\n），0 = 关（<think>\n\n</think>\n\n）。
// grammar: 可选 GBNF 语法（NULL/空 = 不约束）；非空时用 llama_sampler_init_grammar(root="root") 强制输出。
// out/out_cap 同 mn_gen_text（同时也会写完整文本）。返回值 = 总字节数（<0 失败）。
int      mn_gen_text_stream(mn_ctx *ctx, const char *prompt,
                            mn_token_cb token_cb, void *user,
                            char *out, int out_cap,
                            int max_tokens, float temperature, int enable_thinking,
                            const char *grammar);
int      mn_gen_text_stream_cancellable(mn_ctx *ctx, const char *prompt,
                                        mn_token_cb token_cb, void *user,
                                        char *out, int out_cap,
                                        int max_tokens, float temperature, int enable_thinking,
                                        const char *grammar,
                                        mn_cancel_token *cancel);

// MARK: 配置驱动入口（模板族 / thinking / 采样 / BOS 策略）

int      mn_gen_text_ex(mn_ctx *ctx, const char *prompt, char *out, int out_cap,
                        int max_tokens, const mn_generation_config *config);
int      mn_gen_text_ex_cancellable(mn_ctx *ctx, const char *prompt, char *out, int out_cap,
                                    int max_tokens, const mn_generation_config *config,
                                    mn_cancel_token *cancel);
int      mn_gen_image_ex(mn_ctx *ctx, const char *prompt,
                         const uint8_t *rgb, int w, int h,
                         char *out, int out_cap, int max_tokens,
                         const mn_generation_config *config);
int      mn_gen_image_ex_cancellable(mn_ctx *ctx, const char *prompt,
                                     const uint8_t *rgb, int w, int h,
                                     char *out, int out_cap, int max_tokens,
                                     const mn_generation_config *config,
                                     mn_cancel_token *cancel);
int      mn_gen_text_stream_ex(mn_ctx *ctx, const char *prompt,
                               mn_token_cb token_cb, void *user,
                               char *out, int out_cap, int max_tokens,
                               const mn_generation_config *config,
                               const char *grammar);
int      mn_gen_text_stream_ex_cancellable(mn_ctx *ctx, const char *prompt,
                                           mn_token_cb token_cb, void *user,
                                           char *out, int out_cap, int max_tokens,
                                           const mn_generation_config *config,
                                           const char *grammar,
                                           mn_cancel_token *cancel);
int      mn_gen_text_stream_ex_cancellable_stats(
    mn_ctx *ctx, const char *prompt,
    mn_token_cb token_cb, void *user,
    char *out, int out_cap, int max_tokens,
    const mn_generation_config *config,
    const char *grammar,
    mn_cancel_token *cancel,
    mn_generation_stats *stats
);

#ifdef __cplusplus
}
#endif
#endif
