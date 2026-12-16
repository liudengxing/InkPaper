# 版本、检查与发布

## 版本与文档来源

[pubspec.yaml](../../pubspec.yaml) 是版本唯一来源，格式为 `X.Y.Z+构建号`。升版本时同步 [中文项目介绍](../overview/README.zh-CN.md)、[English overview](../overview/README.en.md) 中的版本段，以及 [中文更新日志](../releases/CHANGELOG.md)、[English changelog](../releases/CHANGELOG.en.md)。双语历史覆盖并不完全一致，不能把英文日志当作全部历史版本索引。

更新日志只写使用者能感知的变化；写作规则在两份日志开头。技术记录、私有环境和验收过程不写进发布说明。

## 检查与构建

在仓库根目录运行：

```bash
flutter pub get
dart tool/inkpaper.dart analyze
dart tool/inkpaper.dart test
dart tool/inkpaper.dart verify
dart tool/inkpaper.dart store-check
dart tool/inkpaper.dart build android-debug
dart tool/inkpaper.dart build android-release
dart tool/inkpaper.dart build android-aab
```

`verify`执行项目规定的组合检查；`store-check`检查发布元数据和项目约束。具体定义见 [CLI](../../tool/inkpaper.dart)。本地签名通过被忽略的 `android/key.properties` 配置，不把口令、密钥库或个人工具路径写入公开文档。构建成功后，仍需独立核对包名、版本、签名、ABI和内置资源。

APK在 `build/app/outputs/flutter-apk/`，AAB在 `build/app/outputs/bundle/release/`。构建产物与日志不提交Git。

## CI与发布

- [CI](../../.github/workflows/ci.yml) 负责检查和构建；实际步骤以作业定义为准。
- [Release](../../.github/workflows/release.yml) 负责标签触发的签名构建与发布。
- 发布说明解析器从 `docs/releases/CHANGELOG.md` 读取版本段落。
- [Pages](../../.github/workflows/pages.yml) 监控更新日志、版本与发布页源码变化。

发布操作在确认目标版本、发布范围和验证结果后执行；普通本地构建不会自动授权推送或发布。CLI的 `release vX.Y.Z` 会创建并推送标签，不是只读检查。

GitHub提供完整APK/AAB；Gitee镜像与其他分发渠道的上传、下载校验需要分别确认。平台上传成功不代替下载文件和签名校验。历史版本清理按当次已确认的渠道范围处理，不把一份渠道授权扩展到其他渠道。

### Gitee attachment quota

单文件限制与仓库附件总配额不同。额度不足时先核对已有资产和已确认的保留策略；保留清单、待处理对象和下载验证记录放在本地内部交付记录。Git源码、标签与GitHub历史资产不因某个渠道附件清理而同步删除。

## 其他入口

[商店检查](../releases/STORE_COMPLIANCE.md) · [官网维护](WEBSITE.md) · [安全政策](../SECURITY.md) · [工程结构](PROJECT_STRUCTURE_AND_BUILD.md)
