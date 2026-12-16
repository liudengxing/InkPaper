import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:go_router/go_router.dart';
import 'package:inkpaper/utils/image_utils.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';

/// 赞助捐赠页。
///
/// 布局参考 docs/picture/赞助/捐赠截图.jpg：深色页面、左上返回、左对齐标题、
/// 两颗胶囊形渠道切换按钮、白底圆角二维码卡片。两张资源图在入库前已裁掉
/// 原收款海报的所有文字、品牌色块与装饰，只保留二维码本身（含头像）。
class DonationScreen extends StatefulWidget {
  const DonationScreen({super.key});

  static const String thanksText =
      '感谢您对开源社区的支持与贡献，我们承诺，您的每一笔捐赠都会被兑换为软件所开发的 token，让InkPaper笔记变得更好';

  static const String wechatQrAsset = 'assets/images/donation/wechat_qr.png';
  static const String alipayQrAsset = 'assets/images/donation/alipay_qr.png';

  @override
  State<DonationScreen> createState() => _DonationScreenState();
}

class _DonationScreenState extends State<DonationScreen> {
  static const Color _wechatGreen = Color(0xFF07C160);
  static const Color _pageBackground = Color(0xFF000000);
  static const Color _titleColor = Color(0xFFF2F2F2);
  static const Color _inactiveTextColor = Color(0xFFA0A0A0);
  static const Color _inactiveTabColor = Color(0xFF262626);
  static const Color _qrCardColor = Color(0xFFF7F7F7);
  static const Color _footerColor = Color(0xFF9A9A9A);
  static Widget _placeholder(
    BuildContext context,
    Object error,
    StackTrace? stackTrace,
  ) =>
      const Center(
        child: Text('二维码暂时无法显示'),
      );

  bool _wechatSelected = true;
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final activeAsset = _wechatSelected
        ? DonationScreen.wechatQrAsset
        : DonationScreen.alipayQrAsset;
    return Scaffold(
      backgroundColor: _pageBackground,
      appBar: AppBar(
        backgroundColor: _pageBackground,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        leading: IconButton(
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/settings');
            }
          },
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          padding: const EdgeInsets.only(left: 16),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: const Icon(
            Icons.chevron_left_rounded,
            color: Color(0xFFE8E8E8),
            size: 38,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth >= 720;
            final horizontal = isWide ? 48.0 : 24.0;
            final contentWidth = constraints.maxWidth - horizontal * 2;
            // 宽屏把二维码与感谢语并排，避免在桌面端被拉得过大。
            return SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 32),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 960),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '捐赠',
                        style: Theme.of(context)
                            .textTheme
                            .headlineMedium
                            ?.copyWith(
                              color: _titleColor,
                              fontSize: 34,
                              fontWeight: FontWeight.w500,
                              letterSpacing: 1,
                            ),
                      ),
                      const SizedBox(height: 20),
                      _buildChannelTabs(contentWidth),
                      const SizedBox(height: 40),
                      if (isWide)
                        Row(
                          children: [
                            SizedBox(
                              width: 330,
                              child: _buildQrColumn(activeAsset, isWide: true),
                            ),
                            const SizedBox(width: 44),
                            Expanded(child: _buildThanks()),
                          ],
                        )
                      else ...[
                        Center(
                          child: _buildQrColumn(activeAsset, isWide: false),
                        ),
                        const SizedBox(height: 52),
                        _buildThanks(),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildChannelTabs(double availableWidth) {
    final tabWidth = ((availableWidth - 12) / 2).clamp(0.0, 210.0);
    return Row(
      children: [
        _ChannelTab(
          key: const ValueKey('donation-tab-wechat'),
          label: '微信',
          width: tabWidth,
          selected: _wechatSelected,
          onTap: () => _selectChannel(true),
        ),
        const SizedBox(width: 12),
        _ChannelTab(
          key: const ValueKey('donation-tab-alipay'),
          label: '支付宝',
          width: tabWidth,
          selected: !_wechatSelected,
          onTap: () => _selectChannel(false),
        ),
      ],
    );
  }

  void _selectChannel(bool wechat) {
    if (_wechatSelected == wechat || _saving) {
      return;
    }
    setState(() => _wechatSelected = wechat);
  }

  Widget _buildQrColumn(String asset, {required bool isWide}) {
    final size = isWide ? 272.0 : 252.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          label: _wechatSelected ? '微信收款二维码' : '支付宝收款二维码',
          image: true,
          child: Container(
            width: size,
            height: size,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _qrCardColor,
              borderRadius: BorderRadius.circular(18),
            ),
            // 二维码必须保持方形、白底黑码与完整静区，不叠加色彩滤镜或裁切。
            child: Image.asset(
              asset,
              key: ValueKey('donation-qr-$asset'),
              fit: BoxFit.contain,
              filterQuality: FilterQuality.none,
              gaplessPlayback: true,
              errorBuilder: _placeholder,
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          _wechatSelected ? '打开微信扫一扫' : '打开支付宝扫一扫',
          style: const TextStyle(
            color: _inactiveTextColor,
            fontSize: 13,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 14),
        _buildSaveButton(asset),
      ],
    );
  }

  Widget _buildSaveButton(String asset) {
    final busy = _saving;
    return Material(
      color: _wechatGreen,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: busy ? null : () => _saveQr(asset),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 160, minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (busy) ...[
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Text(
                  busy ? '正在保存…' : '保存二维码',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildThanks() {
    return const Padding(
      padding: EdgeInsets.symmetric(horizontal: 4),
      child: Text(
        DonationScreen.thanksText,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: _DonationScreenState._footerColor,
          fontSize: 15,
          height: 1.8,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Future<void> _saveQr(String asset) async {
    if (_saving) {
      return;
    }
    setState(() => _saving = true);
    try {
      final data = await rootBundle.load(asset);
      final bytes = Uint8List.sublistView(data);
      if (!mounted) {
        return;
      }
      final name = asset.contains('wechat')
          ? 'InkPaper_微信收款二维码.png'
          : 'InkPaper_支付宝收款二维码.png';
      // 保存的是裁好的纯二维码 PNG，而不是带文字的海报。
      await ImageUtils.saveImageBytes(context, bytes, fileName: name);
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(context, '保存二维码失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }
}

class _ChannelTab extends StatelessWidget {
  const _ChannelTab({
    required this.label,
    required this.width,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String label;
  final double width;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected
            ? _DonationScreenState._wechatGreen
            : _DonationScreenState._inactiveTabColor,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: width,
            height: 48,
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  color: selected
                      ? Colors.white
                      : _DonationScreenState._inactiveTextColor,
                  fontSize: 16,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
