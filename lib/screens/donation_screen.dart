import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:inkpaper/utils/image_utils.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 赞助捐赠页。
///
/// 版式沿用设置页的纸本目录：页标题、分组、留白，不再使用整页深色背景和
/// 胶囊卡片。两张资源图在入库前已裁掉原收款海报的所有文字、品牌色块与
/// 装饰，只保留二维码本身（含头像）；二维码仍放在独立的方形浅底容器里，
/// 保证白底黑码与完整静区，不叠加色彩滤镜或裁切。
class DonationScreen extends StatefulWidget {
  const DonationScreen({super.key});

  static const String thanksText =
      '感谢您对开源社区的支持与贡献，我们承诺，您的每一笔捐赠都会被兑换为软件所开发的 token，让InkPaper笔记变得更好';

  static const String wechatQrAsset = 'assets/images/donation/wechat_qr.png';
  static const String alipayQrAsset = 'assets/images/donation/alipay_qr.png';
  static const Color wechatColor = Color(0xFF07C160);
  static const Color alipayColor = Color(0xFF1677FF);

  @override
  State<DonationScreen> createState() => _DonationScreenState();
}

class _DonationScreenState extends State<DonationScreen> {
  static const Color _inactiveTextColor = Color(0xFFA0A0A0);
  static const Color _inactiveTabColor = Color(0xFF262626);
  static const Color _qrCardColor = Color(0xFFF7F7F7);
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
    return SettingsScaffold(
      title: '捐赠',
      children: [
        SettingsSection(
          title: '扫码捐赠',
          divided: false,
          children: [
            _buildChannelTabs(),
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 28, 0, 8),
              child: _buildQrColumn(activeAsset),
            ),
          ],
        ),
        const SettingsInfo(DonationScreen.thanksText),
      ],
    );
  }

  Widget _buildChannelTabs() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tabWidth = ((constraints.maxWidth - 12) / 2).clamp(0.0, 210.0);
        return Row(
          children: [
            _ChannelTab(
              key: const ValueKey('donation-tab-wechat'),
              label: '微信',
              width: tabWidth,
              selected: _wechatSelected,
              accent: DonationScreen.wechatColor,
              onTap: () => _selectChannel(true),
            ),
            const SizedBox(width: 12),
            _ChannelTab(
              key: const ValueKey('donation-tab-alipay'),
              label: '支付宝',
              width: tabWidth,
              selected: !_wechatSelected,
              accent: DonationScreen.alipayColor,
              onTap: () => _selectChannel(false),
            ),
          ],
        );
      },
    );
  }

  void _selectChannel(bool wechat) {
    if (_wechatSelected == wechat || _saving) {
      return;
    }
    setState(() => _wechatSelected = wechat);
  }

  Widget _buildQrColumn(String asset) {
    final colors = Theme.of(context).colorScheme;
    const size = 252.0;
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
          style: TextStyle(
            color: colors.onSurface.withValues(alpha: 0.55),
            fontSize: 13,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 18),
        _buildSaveButton(asset),
      ],
    );
  }

  Widget _buildSaveButton(String asset) {
    final busy = _saving;
    return SettingsPrimaryButton(
      label: busy ? '正在保存…' : '保存二维码',
      glyph: SettingsGlyph.download,
      busy: busy,
      color: _wechatSelected
          ? DonationScreen.wechatColor
          : DonationScreen.alipayColor,
      onPressed: busy ? null : () => _saveQr(asset),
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
    required this.accent,
    required this.onTap,
    super.key,
  });

  final String label;
  final double width;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? accent : _DonationScreenState._inactiveTabColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SettingsMetrics.rowRadius),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: width,
            height: 44,
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  color: selected
                      ? Colors.white
                      : _DonationScreenState._inactiveTextColor,
                  fontSize: 15,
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
