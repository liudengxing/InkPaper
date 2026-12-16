# 官网与发布页维护

## 当前 GitHub Pages 发布页

当前 [.github/workflows/pages.yml](../../.github/workflows/pages.yml) 发布的是仓库根目录 [github pages/](../../github%20pages/)。它不是 `docs/site/` 的自动发布流程。

- [首页](../../github%20pages/index.html)展示最新版，[独立更新日志](../../github%20pages/changelog.html)每次加载十个版本。两页共享 `assets/site.css`、`preferences.js` 和 `site.js`，交互示例在 `assets/demo.js`。
- 版本数据源包括 `pubspec.yaml`、`docs/releases/CHANGELOG.md` 和 `docs/releases/CHANGELOG.en.md`。英文版缺少翻译的历史条目保留中文并标注。
- 生成器：[scripts/build_landing_releases.py](../../scripts/build_landing_releases.py)。
- 版本历史写入 `github pages/assets/releases.js`。构建时可选刷新 `assets/project.js` 中的 GitHub Star 数、APK 地址及大小。

从仓库根目录执行生成器，只更新本地产物：

```bash
python scripts/build_landing_releases.py
```

加上 `--refresh-project` 可从 GitHub 公开接口获取对应版本的 APK 和仓库数据。页面只在版本匹配时显示 APK 直链和大小。未找到安装包时使用 GitHub 发布页。Gitee 使用发行版列表，避免 `/releases/latest` 跳转到源码 ZIP。桌面下载二维码指向 `https://liudengxing.github.io/InkPaper/#download`。

修改中文标题后运行 `python scripts/subset_landing_serif.py` 刷新字体子集。预览时从仓库根目录运行 `python -m http.server 8080 --bind 127.0.0.1 --directory "github pages"`。在窄屏和桌面检查中英文、主题、问答及七个演示。演示输入只保存在浏览器本地，重置按钮会清空试写内容。

Pages 工作流在 main 的站点、日志或版本相关文件变更时构建。Release 标签流水线成功后再从 main 刷新一次，便于获取刚发布的 APK。

检查版本、更新条目与下载链接后，再按已授权的发布流程提交。不要手工修改生成的版本数据来绕过源日志。

## 旧官网源码

[docs/site/](../site/) 保留产品、帮助和法律页面的旧站源码与跳转页。这里与当前Pages发布页是不同发布目标；页面文件存在不证明远端已同步，也不应因整理文档就删除已被外链访问的跳转路径。

法律页面变更须与实际数据处理事实对应。普通宣传图、网站文案和内部隐私草稿不能代替正式政策发布验收。
