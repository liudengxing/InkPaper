# Android 虚拟机验证：赞助捐赠页

- 日期：2026-12-15
- AVD：`IntPaper_API34_AOSP_QB`（`emulator-5554`，1080×2400，420 dpi）
- 构建：`flutter build apk --debug` 成功，打包时间 21:54:22
- 按手册通过 `android-emulator.ps1 quick` 安装并启动，Impeller 关闭；没有调整快照。
- 结束时按手册 `stop`，恢复之前停在已解锁首页的状态。

## 实测结果

| 检查 | 结果 | 证据 |
|---|---|---|
| 启动 App，用手册里的 VM 测试 PIN 解锁 | 通过 | `01-launch.xml`（锁屏）；后续页面均可正常操作 |
| 设置 → Support → 赞助捐赠 → 捐赠页 | 通过 | `04-settings-support.xml`、`05-donate-wechat.xml` |
| 关于 → 赞助捐赠 → 捐赠页 | 通过 | `12-about-donate.xml`、`13-about-to-donation.xml` |
| 默认微信选中；显示微信二维码、完整致谢文案与「保存二维码」 | 通过 | `05-donate-wechat.xml`、`05-donate-wechat.png` |
| 点支付宝后切到支付宝二维码、按钮选中态切换；感谢文案仍在 | 通过 | `06-donate-alipay.xml`、`06-donate-alipay.png` |
| 点微信保存后，手机相册出现纯二维码图 | 通过 | 微信截图 `09-wechat-saved.png`；保存文件 `device-files/InkPaper_微信收款二维码.jpg` |
| 点支付宝保存后，手机相册出现纯二维码图 | 通过 | 支付宝保存途中 `07-alipay-save.png`；保存文件 `device-files/InkPaper_支付宝收款二维码.jpg` |
| 返回按钮回到设置/关于；回到首页 | 通过 | `10-settings-return.png`、`14-home-before-stop.xml` |

## 二维码结果

从虚拟机相册路径 `Pictures/` 拉出实际保存的两张图片，分别用 OpenCV 解码：

- 微信，624×624，解码到 `wxp://f2f0knCpba6-BWFzEOjIdeIas_HsoZ-W3DjobD6lZSLkvy4`，与原收款码相同。
- 支付宝，753×753，解码到 `https://qr.alipay.com/fkx15974gxnesu7s0px5mff`，与原收款码相同。

两张实际保存的图片均只有二维码（含中间头像）与白色静区，没有海报上的昵称、宣传文案、品牌色块或装饰。

## 验证范围和限制

- 实机 UI 中只渲染当前渠道的一张二维码；另一渠道通过切换查看。未在同一页并排展示两张。
- 未调用微信/支付宝真实付款，也未真机扫码，只检查了收款链接未改变。
- 实测保存在相册里的文件是 JPEG（Android 端 `saveImageBytes` 的既有行为，文件名会显示成 `.jpg`）。此次确认了像素内容与可解码性，尚未修改这个已有保存行为。
- 单次截图没有捕获到短暂的成功提示条；已通过实际拉取并解码相册文件确认保存成功。

## 关键截图

- 微信：`05-donate-wechat.png`
- 支付宝：`06-donate-alipay.png`
