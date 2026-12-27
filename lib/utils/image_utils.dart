import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as fcm;
import 'package:http/http.dart' as http;
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';
import 'package:inkpaper/config/asset_config.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/utils/image_cache_manager.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';

class ImageUtils {
  // 默认缓存管理器
  static final fcm.DefaultCacheManager _cacheManager =
      fcm.DefaultCacheManager();

  // 加载网络图片（带缓存）
  static Widget loadNetworkImage(
    String url, {
    double? width,
    double? height,
    BoxFit fit = BoxFit.cover,
    Widget? placeholder,
    Widget? errorWidget,
  }) =>
      CachedNetworkImage(
        imageUrl: url,
        width: width,
        height: height,
        fit: fit,
        placeholder: (context, url) =>
            placeholder ?? const Center(child: CircularProgressIndicator()),
        errorWidget: (context, url, error) =>
            errorWidget ?? const Icon(Icons.error),
        cacheManager: _cacheManager,
      );

  // 加载主题相关图片
  static Widget loadThemeImage(
    BuildContext context, {
    bool isDarkMode = false,
    bool useLocal = false,
    double? width,
    double? height,
    BoxFit fit = BoxFit.cover,
  }) {
    final imageUrl =
        AssetConfig.getThemeImageUrl(isDarkMode, useLocal: useLocal);

    if (useLocal) {
      return Image.asset(
        imageUrl,
        width: width,
        height: height,
        // A-14：有明确显示宽度时按像素密度解码，未指定宽度则保持原图
        cacheWidth: width == null
            ? null
            : (width * MediaQuery.devicePixelRatioOf(context)).round(),
        fit: fit,
      );
    }

    return loadNetworkImage(
      imageUrl,
      width: width,
      height: height,
      fit: fit,
    );
  }

  // 清除图片缓存
  static Future<void> clearImageCache() async {
    await _cacheManager.emptyCache();
    // 清除Flutter默认图片缓存
    imageCache.clear();
    imageCache.clearLiveImages();
  }

  // 预加载图片
  static Future<void> preloadImage(String url) async {
    await _cacheManager.downloadFile(url);
  }

  static String _defaultImageFileName([String? source]) {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final extension = _imageExtensionFromSource(source);
    return 'inkpaper_$timestamp.$extension';
  }

  static String _imageExtensionFromSource(String? source) {
    final path = Uri.tryParse(source ?? '')?.path.toLowerCase() ?? '';
    for (final extension in [
      'jpg',
      'jpeg',
      'png',
      'webp',
      'gif',
      'heic',
      'heif',
    ]) {
      if (path.endsWith('.$extension')) {
        return extension;
      }
    }
    return 'png';
  }

  static Future<Uint8List> _loadImageBytes(
    String imageUrl, {
    Map<String, String>? headers,
    String? downloadImageFailed,
  }) async {
    if (imageUrl.startsWith('file://')) {
      final file = File(localPathFromFileUri(imageUrl));
      if (await file.exists()) {
        return file.readAsBytes();
      }
    }

    final localFile = File(imageUrl);
    if (await localFile.exists()) {
      return localFile.readAsBytes();
    }

    final cachedFile = await ImageCacheManager.authImageCache
        .getFileFromCache(imageUrl)
        .then((info) => info?.file);

    if (cachedFile != null && await cachedFile.exists()) {
      if (kDebugMode) {
        debugPrint('📷 从缓存加载图片: ${cachedFile.path}');
      }
      return cachedFile.readAsBytes();
    }

    if (kDebugMode) {
      debugPrint('📷 从网络下载图片: $imageUrl');
    }
    final response = await http.get(
      Uri.parse(imageUrl),
      headers: headers,
    );

    if (response.statusCode == 200) {
      return response.bodyBytes;
    }

    throw Exception(
      '${downloadImageFailed ?? '下载图片失败'}: ${response.statusCode}',
    );
  }

  static Future<bool> saveImageBytes(
    BuildContext context,
    Uint8List imageBytes, {
    String? fileName,
  }) async {
    final l10n = AppLocalizationsSimple.of(context);
    final storagePermissionRequiredForImage =
        l10n?.storagePermissionRequiredForImage ?? '需要存储权限才能保存图片';
    final imageDataEmpty = l10n?.imageDataEmpty ?? '图片数据为空';
    final imageSavedToGallery = l10n?.imageSavedToGallery ?? '图片已保存到相册';
    final savingFailed = l10n?.savingFailed ?? '保存失败';
    final saveImageFailed = l10n?.saveImageFailed ?? '保存图片失败';

    try {
      if (imageBytes.isEmpty) {
        throw Exception(imageDataEmpty);
      }

      // Android 10 以下需要申请存储权限；10 及以上走 MediaStore 无需额外授权。
      final androidInfo = await DeviceInfoPlugin().androidInfo;
      if (androidInfo.version.sdkInt <= 28) {
        final status = await Permission.storage.request();
        if (!status.isGranted) {
          if (context.mounted) {
            SnackBarUtils.showError(
              context,
              storagePermissionRequiredForImage,
            );
          }
          return false;
        }
      }

      final result = await ImageGallerySaverPlus.saveImage(
        imageBytes,
        quality: 100,
        name: (fileName ?? _defaultImageFileName()).replaceAll(
          RegExp(r'\.[^.]+$'),
          '',
        ),
      );

      if (kDebugMode) {
        debugPrint('📷 保存结果: $result');
      }

      final success = result is Map
          ? (result['isSuccess'] == true || result['filePath'] != null)
          : result != null;

      if (!success) {
        throw Exception(savingFailed);
      }

      if (context.mounted) {
        SnackBarUtils.showSuccess(context, imageSavedToGallery);
      }
      return true;
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('❌ 保存图片失败: $e');
      }
      if (context.mounted) {
        SnackBarUtils.showError(context, '$saveImageFailed: $e');
      }
      return false;
    }
  }

  // 移动端保存到相册，桌面端弹出文件保存位置。
  static Future<bool> saveImageToGallery(
    BuildContext context,
    String imageUrl, {
    Map<String, String>? headers,
  }) async {
    final l10n = AppLocalizationsSimple.of(context);
    final savingImage = l10n?.savingImage ?? '正在保存图片...';
    final downloadImageFailed = l10n?.downloadImageFailed ?? '下载图片失败';
    final saveImageFailed = l10n?.saveImageFailed ?? '保存图片失败';
    try {
      if (context.mounted) {
        SnackBarUtils.showInfo(
          context,
          savingImage,
        );
      }

      final imageBytes = await _loadImageBytes(
        imageUrl,
        headers: headers,
        downloadImageFailed: downloadImageFailed,
      );
      if (!context.mounted) {
        return false;
      }
      return await saveImageBytes(
        context,
        imageBytes,
        fileName: _defaultImageFileName(imageUrl),
      );
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('❌ 保存图片失败: $e');
      }
      if (context.mounted) {
        SnackBarUtils.showError(
          context,
          '$saveImageFailed: $e',
        );
      }
      return false;
    }
  }

  // 显示图片保存对话框（现代化设计）
  static void showImageSaveDialog(
    BuildContext context,
    String imageUrl, {
    Map<String, String>? headers,
  }) {
    final l10n = AppLocalizationsSimple.of(context);
    // Android 风格 - 现代化设计
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        final isDarkMode = Theme.of(context).brightness == Brightness.dark;
        final cardColor = isDarkMode ? const Color(0xFF2C2C2E) : Colors.white;
        final textColor = isDarkMode ? Colors.white : Colors.black87;
        final iconColor = Theme.of(context).primaryColor;

        return DecoratedBox(
          decoration: BoxDecoration(
            color: cardColor,
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(24),
              topRight: Radius.circular(24),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.1),
                blurRadius: 10,
                offset: const Offset(0, -2),
              ),
            ],
          ),
          child: SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 拖动条
                Container(
                  margin: const EdgeInsets.only(top: 12, bottom: 4),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                // 标题
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    l10n?.imageActionsTitle ?? '图片操作',
                    style: TextStyle(
                      fontSize: 14,
                      color: textColor.withValues(alpha: 0.6),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                // 操作按钮网格
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 16,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      // 保存按钮
                      _buildActionButton(
                        icon: Icons.download_rounded,
                        label: l10n?.saveAction ?? '保存',
                        color: iconColor,
                        onTap: () async {
                          Navigator.pop(context);
                          await saveImageToGallery(
                            context,
                            imageUrl,
                            headers: headers,
                          );
                        },
                      ),
                      // 分享按钮
                      _buildActionButton(
                        icon: Icons.share_rounded,
                        label: l10n?.share ?? '分享',
                        color: iconColor,
                        onTap: () async {
                          Navigator.pop(context);
                          await shareImage(
                            context,
                            imageUrl,
                            headers: headers,
                          );
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                // 取消按钮
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: TextButton(
                      onPressed: () => Navigator.pop(context),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        l10n?.cancel ?? '取消',
                        style: TextStyle(
                          fontSize: 16,
                          color: textColor.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 构建操作按钮（用于Android风格）
  static Widget _buildActionButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) =>
      InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          width: 120,
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: color.withValues(alpha: 0.2),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 32, color: color),
              const SizedBox(height: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      );

  /// 分享图片。
  ///
  /// [imageUrl] 既可以是远端地址，也可以是本地路径（`file://` 或绝对路径）。
  /// 大图查看器传进来的是附件缓存里的原图，本地有就直接分享，省掉一次
  /// http 缓存查询，离线状态下也能用。
  static Future<void> shareImage(
    BuildContext context,
    String imageUrl, {
    Map<String, String>? headers,
  }) async {
    final l10n = AppLocalizationsSimple.of(context);
    final preparingShareImage = l10n?.preparingShareImage ?? '准备分享图片...';
    final imageShareText = l10n?.imageShareText ?? '来自 InkPaper 的图片分享';
    final cannotGetImageFile = l10n?.cannotGetImageFile ?? '无法获取图片文件';
    final shareImageFailed = l10n?.shareImageFailed ?? '分享图片失败';
    try {
      if (context.mounted) {
        SnackBarUtils.showInfo(
          context,
          preparingShareImage,
        );
      }

      // 本地已有的文件直接分享，省一次读写；只有远端地址才落临时文件。
      var imageFile = _existingLocalFile(imageUrl);
      if (imageFile == null) {
        final imageBytes = await _loadImageBytes(
          imageUrl,
          headers: headers,
          downloadImageFailed: cannotGetImageFile,
        );
        if (imageBytes.isEmpty) {
          throw Exception(cannotGetImageFile);
        }
        // 临时文件必须带真实扩展名，微信和相册都按后缀判断文件类型。
        imageFile = File(
          '${Directory.systemTemp.path}/${_defaultImageFileName(imageUrl)}',
        );
        await imageFile.writeAsBytes(imageBytes, flush: true);
      }

      // 使用 share_plus 直接分享
      await Share.shareXFiles(
        [XFile(imageFile.path)],
        text: imageShareText,
      );
    } on Object catch (e) {
      if (context.mounted) {
        SnackBarUtils.showError(
          context,
          '$shareImageFailed: $e',
        );
      }
      if (kDebugMode) {
        debugPrint('❌ 分享图片失败: $e');
      }
    }
  }

  /// 把 [source] 当本地路径解析，文件存在则返回。
  static File? _existingLocalFile(String source) {
    try {
      final candidates = <String>[
        if (source.startsWith('file://')) localPathFromFileUri(source),
        source,
      ];
      for (final path in candidates) {
        final file = File(path);
        if (file.existsSync()) {
          return file;
        }
      }
    } on Object catch (_) {
      // 解析不了就当远端地址处理
    }
    return null;
  }
}
