# InkPaper 可下载字体

完整字库在此目录，每个字体包独立存放两个字重及 OFL 许可。Flutter 安装包只包含 catalog.json、许可文件和首页 InkPaper 品牌名的思源宋体粗体字集。

客户端默认使用 Gitee 的 main 分支原始文件下载入口，可在「下载字体」切换至 GitHub。Gitee 未同步或返回网页时，客户端会提示重试或切换来源。

## 分发校验

在仓库根目录使用 Python 3 运行。默认离线核对 `catalog.json` 的三个字体包、六个字重、三份 SIL OFL 1.1 许可文本，以及字体的实际路径、文件头、字节数和 SHA-256。

```powershell
python scripts/verify_fonts.py
```

两个仓库的 `main` 同步后、发布 APK 前，使用 `--source both` 校验客户端实际使用的两个下载源。排查单个来源时可指定 `--source gitee` 或 `--source github`。

```powershell
python scripts/verify_fonts.py --source both
```

在线模式先完成离线校验，再通过 HTTPS 流式读取每个字体，核对文件头、字节数和 SHA-256。脚本不保存下载文件。单个字重上限为 32 MiB，响应体也不得超过目录声明的字节数。脚本拒绝网页响应和离开原 HTTPS 主机或 raw 文件路径的重定向，最多跟随三次重定向。所有选定检查通过时退出码为 `0`，任一项失败时为 `1`。

## 维护

1. 将字体文件和相应许可放在独立子目录。字体目录 ID 和 family 应保持稳定，便于保留旧版本偏好。
2. 更新 catalog.json 中的字重文件名、大小和 SHA-256。目录随应用发布，当前三个字体选项继续使用旧版本的固定编号。新增可选字体系列时还需接入客户端字体偏好，已有发布包不会动态出现新增选项。
3. 保持旧版应用仍会下载的文件内容不变。如需替换字库，使用不同的文件名，并同步更新 `catalog.json` 和校验脚本中对应的字重文件名。
4. 首页字形通过原思源宋体粗体裁剪。品牌文案变化时用同一命令重新生成。

```powershell
pyftsubset fonts/sourceHanSerif/SourceHanSerifCN-Bold.otf --text=InkPaper --output-file=assets/fonts/InkPaperBrand-Bold.otf '--layout-features=*'
```

Gitee 匿名下载使用同路径的压缩副本。超过 10,000,000 字节的字体还要提供同名追加 .gz 的文件，保持在 10 MiB 以下。可用 Python gzip.compress(data, compresslevel=6, mtime=0) 生成。更新原字体后重新生成，运行 python scripts/verify_fonts.py 验证解压内容。
