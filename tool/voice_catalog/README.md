# 语音模型云端清单（catalog.json）

InkPaper 的语音模型「配置（描述符 + 识别参数）」不再编译期硬编码，改为从云端
`catalog.json` 动态加载。

- 云端地址（免登录直链）：
  `https://modelscope.cn/models/starstorm/inkpaper-asr-models/resolve/master/catalog.json`
- 本目录的 `catalog.json` 是当前云端文件的本地副本；改完后重新上传即可增删模型、
  调整参数（如 `numThreads` / `language` / `sampleRate` / `vad*`），**无需发版**。
- App 端读取逻辑见 `lib/services/voice_model_catalog_service.dart`：云端 → 本地缓存
  (`<support>/voice_models/catalog.json`) → 编译期兜底清单
  `VoiceModelCatalog.optional`（仅首启无网时展示可下载列表用）。

## 文件结构

```json
{
  "schemaVersion": 1,
  "updatedAt": "2026-12-20T00:00:00Z",
  "models": [ /* VoiceModelDescriptor.toJson() 的数组 */ ]
}
```

`models[]` 字段：

| 字段 | 说明 |
| --- | --- |
| `modelId` | 全局唯一稳定 ID；`xiaomi-zipformer-small-35m` 是默认模型（配置 `voiceModelId == null` 时使用） |
| `revision` | 权重版本，对应安装目录 `<modelId>/<revision>/` |
| `label` / `languages` / `streaming` / `sizeBytes` / `sha256` / `sources` | 展示、下载与校验 |
| `recognizerFamily` | `zipformer-transducer`（流式）或 `sense-voice`（多语言，分段） |
| `params` | 识别参数：`numThreads`、`language`（SenseVoice，空=自动）、`sampleRate`、`vadThreshold`、`vadMinSilenceDuration`、`vadMinSpeechDuration`、`vadMaxSpeechDuration` |

## 生成与上传

1. 修改 `lib/services/voice_model_store.dart` 里的兜底描述符（或直接改本目录 JSON）。
   需要从代码重新导出时，在 `flutter test` 里对 `VoiceModelCatalog.optional` 调
   `toJson()` 生成即可。
2. 上传（ModelScope 仓库 `starstorm/inkpaper-asr-models`）：

```python
from modelscope.hub.api import HubApi
api = HubApi()
api.login('<ModelScope token>')
api.upload_file(
    path_or_fileobj=r'tool/voice_catalog/catalog.json',
    path_in_repo='catalog.json',
    repo_id='starstorm/inkpaper-asr-models',
    repo_type='model',
)
```

3. 验证直链返回 200 且内容与本地一致：

```powershell
curl.exe -sSL 'https://modelscope.cn/models/starstorm/inkpaper-asr-models/resolve/master/catalog.json'
```