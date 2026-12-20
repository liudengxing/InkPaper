# 第三方组件与模型许可声明（THIRD_PARTY_NOTICES）

> 本文件汇总 InkPaper 内置/可选语音模型与原生库的来源、许可与校验信息，供发布合规复核。
> 生成日期：2026-12-20 · 对应版本：1.1.158
> 说明：Flutter 构建会自动把 pub 依赖的许可打进 APK 的 `NOTICES.Z`；本文件补充**模型权重**与**原生推理库**的许可与来源（这些不会自动进 NOTICES.Z）。

---

## 一、内置语音模型（随包资产）

| 项 | 内容 |
|---|---|
| 模型 | Xiaomi Zipformer-Small-35M（`xiaomi-zipformer-small-35m`），revision `chunk-32-left-128`，fp16 |
| 语言 | 中文 / 英文 / 粤语 |
| 许可 | **Apache-2.0** |
| 来源 | https://huggingface.co/pkufool/zipformer-small-streaming |
| 校验 | 每文件 SHA-256 见 `assets/models/voice-chunk-32-left-128/manifest.json` |
| 版权 | 模型权重版权归原作者（pkufool / Xiaomi 相关团队）所有，按 Apache-2.0 再分发 |
| 可下载版 | 同一份权重也打包为 `xiaomi-zipformer-small-35m-chunk-32-left-128.tar.bz2`（73,486,726 B，SHA-256 `a3bddb20…4a209`）上传 ModelScope `starstorm/inkpaper-asr-models`，供精简安装包后按需下载或内置损坏重装 |

## 二、可选下载模型（按需获取）

### 2.1 标准中文（streaming zipformer）

| 项 | 内容 |
|---|---|
| 模型 | `zipformer-zh-int8-2025-06-30`（sherpa-onnx streaming zipformer，int8） |
| 语言 | 中文 |
| 许可 | **Apache-2.0** |
| 来源 | https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30 |
| 下载 | GitHub Releases：`k2-fsa/sherpa-onnx` tag `asr-models` |
| 校验 | SHA-256 `5a2832047ea1f97dd0dc595b816c230c4bafad65cfc0341fa57517cadc50afd0`（132,634,597 B） |

### 2.2 多语言（SenseVoice）

| 项 | 内容 |
|---|---|
| 模型 | `sense-voice-zh-en-ja-ko-yue-int8-2024-07-17`（SenseVoiceSmall ONNX，int8） |
| 语言 | 中 / 英 / 日 / 韩 / 粤 |
| 许可 | **FunASR Model Open Source License v1.1**（阿里巴巴，自定义许可） |
| 许可要点 | 允许自由使用、复制、修改、分享；**再分发须注明出处与作者信息，并保留模型名称**；违反则许可自动终止 |
| 许可全文 | https://github.com/modelscope/FunASR/blob/main/MODEL_LICENSE |
| 上游 | https://huggingface.co/FunAudioLLM/SenseVoiceSmall （ModelScope: `iic/SenseVoiceSmall`） |
| 下载 | GitHub Releases：`k2-fsa/sherpa-onnx` tag `asr-models` |
| 校验 | SHA-256 `7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e`（163,002,883 B） |

> ⚠️ SenseVoice 为 FunASR 自定义许可（非 Apache/MIT）。再分发（含镜像到自有 ModelScope 仓库）**必须**：
> 1. 注明出处（FunAudioLLM / 阿里巴巴 FunASR）与作者信息；
> 2. 保留模型名称 `SenseVoiceSmall` / `sense-voice-zh-en-ja-ko-yue-int8-2024-07-17`；
> 3. 随包附带本许可全文（或链接）。

## 三、原生推理库

| 库 | 版本 | 许可 | 来源 |
|---|---|---|---|
| sherpa-onnx（Flutter 插件 `sherpa_onnx`） | 2.0.4 | **Apache-2.0** | https://github.com/k2-fsa/sherpa-onnx |
| sherpa-onnx C/C++ 运行时（`libsherpa-onnx-c-api.so` / `cxx-api.so`） | 随插件 | **Apache-2.0** | 同上 |
| ONNX Runtime（`libonnxruntime.so`） | 随 sherpa-onnx | **MIT** | https://github.com/microsoft/onnxruntime |
| Flutter engine（`libflutter.so`） | 随 Flutter SDK | **BSD-3-Clause** | https://github.com/flutter/flutter |

> 以上原生库的完整许可文本已由 Flutter 构建自动打包进 APK 的 `assets/flutter_assets/NOTICES.Z`（zlib 压缩的合并许可清单）。

## 四、发布前核对清单

- [x] 内置模型来源与 SHA-256 记录在 `manifest.json`
- [x] 可选模型来源、许可、SHA-256 记录在 `lib/services/voice_model_store.dart`
- [x] 原生库许可由 Flutter 自动打包（NOTICES.Z）
- [ ] 若将模型镜像到自有 ModelScope 仓库：随仓库附 `MODEL_LICENSE`（SenseVoice）与 Apache-2.0 文本，并注明出处
- [ ] 仓库不包含个人录音、凭证、签名密钥（已在 `.gitignore` 排除）

## 五、备注

- 本文件为发布合规用途的汇总，不替代各上游 LICENSE 原文；如有冲突以上游原文为准。
- 模型权重版权归各原作者，InkPaper 仅按上述许可再分发/引用。
