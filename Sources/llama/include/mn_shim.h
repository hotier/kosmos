// mn_shim.h — 纯 C 接口，供 Swift 通过 `import llama` 调用 llama.cpp + mtmd 推理
#ifndef MN_SHIM_H
#define MN_SHIM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct mn_ctx mn_ctx;

// 日志回调（可选，打印到 stdout 或转发）
typedef void (*mn_log_cb)(const char *msg);

// 加载模型。mmproj_path 为空(NULL) 表示纯文本模型。
// 返回句柄；失败返回 NULL。
mn_ctx * mn_load(const char *model_path, const char *mmproj_path, int n_threads);
void     mn_free(mn_ctx *ctx);

// 是否为视觉模型（已加载 mmproj 且支持 vision）
int      mn_support_vision(const mn_ctx *ctx);

// 纯文本推理。prompt 输入，out 输出缓冲，out_cap 容量。返回写入字节数，<0 失败。
int      mn_gen_text(mn_ctx *ctx, const char *prompt, char *out, int out_cap,
                     int max_tokens, float temperature);

// 图文推理（需视觉模型）。rgb 为 RGB888 像素，w*h*3 字节。
int      mn_gen_image(mn_ctx *ctx, const char *prompt,
                      const uint8_t *rgb, int w, int h,
                      char *out, int out_cap,
                      int max_tokens, float temperature);

#ifdef __cplusplus
}
#endif
#endif
