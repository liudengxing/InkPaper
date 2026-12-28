# InkPaper Android 标准构建

统一入口为 [build_android.py](build_android.py)。在项目根目录执行，Windows 使用 python，Linux 可用 python3。脚本调用 [Dart CLI](../tool/inkpaper.dart)，不自动安装、打标签、推送或发布。

## 版本展示与发版日期

「设置 → 关于」显示为 `1.1.158+10261 · 20261217`（示例）。默认在脚本启动时按北京时间取一次日期，同批 APK、AAB 与 manifest.json 的 release_date 一致。提前打包或跨日重打时加 `--release-date 20261217` 指定正式日期。GitHub 标签构建从 CHANGELOG.md 对应版本标题读取日期，重跑保留原日期。日期不进入 Android 版本号、更新判断或发布标签。绕过标准脚本且没有传入日期时只显示原版本号。

## 选择一次构建

| 场景 | 命令 | 结果 |
|---|---|---|
| 只查看执行计划 | `python scripts/build_android.py release --verify --plan` | 只读版本与计划，不下载依赖或生成包 |
| 模拟器调试 | `python scripts/build_android.py debug` | Debug APK |
| 小米等 ARM64 真机合批验收 | `python scripts/build_android.py device --verify` | 正式签名的 ARM64 APK |
| 正式候选包 | `python scripts/build_android.py release --verify` | ARM64 签名 APK（压缩 .so，约 29.5 MB）及双架构 AAB |
| 统计候选版 | `python scripts/build_android.py release --verify --analytics true` | 允许用户决定是否参与统计，使用项目配置的服务端 |

按需选一行。小改动先积累，不逐个构建。准备正式发布时可以直接构建 release 并用其中的 APK 做真机验收，避免先后跑两次全量。device 沿用正式包名和签名，安装会涉及正式应用。没有单独的测试沙盒或模拟服务端。

- 默认不跑测试。--verify 在构建前执行 store-check 和一次 verify --coverage，包含依赖、格式、分析及测试。任一步失败就停止。CI 与 Release 已有独立质量作业，构建作业只调用打包步骤。
- 默认关闭统计，忽略本地继承的同名变量。只有 --analytics true 才允许邀请，用户同意后才会发出统计请求。GitHub 的两个签名构建入口使用仓库变量 ANALYTICS_UPLOAD_ENABLED，缺省关闭。构建配置无法改变已安装的版本。
- 需要 Python 3.9+、Git、Flutter 与 Dart（当前 CI 为 Flutter 3.47.7）、JDK 17、Android SDK。确保 PATH 可找到 dart、flutter、jarsigner、keytool，SDK 含 aapt 和 apksigner。签名构建沿用 android/key.properties 及项目正式签名证书。不要写入脚本或提交签名材料。
- 同一检出目录只运行一次标准构建，期间不要另开 flutter build 或 flutter clean。旧 CLI 可用于排障。脚本不改 pubspec，不自动升版本。签名前核对版本名和构建号。

## 字库分发

每次正式执行脚本时先离线核对本地三套字库、许可和文件哈希。此步骤不请求镜像。同步两个仓库后，在发布前执行一次 `python scripts/verify_fonts.py --source both`，或从 Actions 手动运行 Font distribution。若某个源不可用，分别用 gitee 或 github 排查。在线校验每个源约 68 MB，避免在日常构建中重复下载。只有两个来源的文件均通过且真机验证可用，才能将双源分发标为已验收。

应用默认从 Gitee 下载。大于 10,000,000 字节的字体使用同目录的 .gz 压缩文件，解压后核对原始字体大小和哈希。Gitee 可跳转到 raw.giteeusercontent.com 的同一路径。选择 GitHub 后，每个字体文件先请求 GitHub raw，遇到超时或连接失败时才通过同仓库 `main` 的 Contents API 重试一次。应用和在线校验都沿用文件大小、字体签名与 SHA-256 校验。HTTP 状态异常或文件校验失败时直接报错，两个镜像之间不会互相回退。在线校验每条 `OK` 会标明实际提供文件的 Gitee、GitHub raw 或 GitHub Contents API。应用也会在校验通过并写入缓存后记录下载 URL。

## 验收与归档

仅使用本次成功结束时显示的 build/packages/版本/时间-模式-提交 目录。缺少 manifest.json 表示未完成。清单记录版本、提交、开始时是否有未提交改动、统计开关、验证模式、每个包的大小、架构和 SHA-256。dirty 为 true 时，仅靠提交号无法重现包内改动。

脚本校验 APK 包名和版本、APK/AAB 签名、签名包架构、品牌字体、授权文本及大字库排除。AAB 的版本仍需在发布渠道复核。混淆符号按目标保存在本地归档的 symbols 下，排查崩溃时须与包匹配。flutter clean 会清理 build 目录，长期留存的产物和符号须先移到受控位置。CI 将清单作为独立附件，符号不上传到公开 Release。

真机验收时核对手机已安装 base.apk 与候选 APK 的 SHA-256，记录版本和启动结果。把 APK 复制到下载目录不能作为已安装证据。商店分包安装不适用单 APK 哈希比较。

## 发版后补齐各渠道（用本地包）

自 `v1.2.0` 起，GitHub Release（`.github/workflows/release.yml`）在打 tag 后会自动并行构建并上传 **Android**（`InkPaper-vX.Y.Z-android.apk` + `InkPaper-vX.Y.Z-android.aab`）与 **Windows**（`InkPaper-Setup-X.Y.Z.exe` + `InkPaper-Portable-X.Y.Z.zip` + `SHA256SUMS.txt`）。

CI 的 Gitee 镜像只同步代码、tag 和 Release 本体（`SKIP_ASSET_UPLOAD=1`），不带安装包附件。发版人在 CI 成功后要立刻补齐国内下载渠道，别等 GitHub 下载：

- **Android 本地包**：自 `v1.1.159` 起，直装 Release APK 默认构建为 **`arm64-v8a` 单架构 + `useLegacyPackaging = true` 压缩 `.so`**（下载体积约 31 MB）；AAB 仍保留双架构供 Google Play 使用，32 位老机型可按需另打 `armeabi-v7a` 放进夸克「特殊版本」。运行 `python scripts/build_android.py release --release-date <当天> --analytics true` 产出的 `build/packages/<版本>/<时间>-release-<短 sha>/` 里就是正式包（`manifest.json` 的 `dirty` 必须是 `false`）。跨零点的日期要显式传 `--release-date`。
- **Windows 本地包**：在本机执行 `pwsh -NoProfile -File scripts/windows/build_release.ps1` 构建 Release，再执行 `pwsh -NoProfile -File scripts/windows/package_installer.ps1 -Version X.Y.Z -OutputDir dist/windows` 生成 `InkPaper-Setup-X.Y.Z.exe`、`InkPaper-Portable-X.Y.Z.zip` 和 `SHA256SUMS.txt`（需本机安装 Inno Setup 6）。
- **夸克网盘（主渠道）**：将 **Android APK** 与 **Windows 安装包 / 便携包** 一并上传到「软件分享 / inkPaper 笔记」，再把上一版移进「历史版本」。
- **Gitee（只传 `arm64-v8a` 单架构 Android 包）**：Gitee Release 单文件上限 100 MB，`python scripts/gitee_release.py --tag vX.Y.Z --dist build/release-<号> --assets InkPaper-vX.Y.Z-android.apk`（复用 CI 已建的 Release；自 `v1.1.159` 起夸克与 Gitee 均使用同一份 `InkPaper-vX.Y.Z-android.apk`）。
- **验证**：匿名下载核对字节数和 SHA-256 与本地包一致；公开分享页能看到新文件名。
- Gitee 旧版按「保留最新五版」清理；只删 Gitee Release，不动 git tag。

