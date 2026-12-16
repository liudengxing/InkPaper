import 'package:flutter/material.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> openSupportEmail(
  BuildContext context, {
  Future<bool> Function(Uri)? launch,
}) async {
  final uri = Uri(scheme: 'mailto', path: AppConfig.supportEmail);
  try {
    if (await (launch?.call(uri) ??
        launchUrl(uri, mode: LaunchMode.externalApplication))) {
      return;
    }
  } on Exception {
    // Android may have no app registered for mailto.
  }
  if (!context.mounted) {
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('无法打开邮件应用'),
      content: const SelectableText(AppConfig.supportEmail),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}
