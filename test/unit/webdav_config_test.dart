import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/models/webdav_config.dart';

void main() {
  group('WebDavConfig.syncV2Enabled', () {
    test('新配置与未带开关的旧配置默认关闭', () {
      expect(const WebDavConfig().syncV2Enabled, isFalse);
      expect(WebDavConfig.fromJson({}).syncV2Enabled, isFalse);
    });

    test('JSON 和 copyWith 保留并可更新 V2 开关', () {
      final config = const WebDavConfig().copyWith(syncV2Enabled: true);
      final restored = WebDavConfig.fromJson(config.toJson());

      expect(restored.syncV2Enabled, isTrue);
      expect(restored.copyWith(password: '').syncV2Enabled, isTrue);
      expect(restored.copyWith(syncV2Enabled: false).syncV2Enabled, isFalse);
    });
  });

  group('WebDavConfig.backupImages', () {
    test('默认开启图片附件备份', () {
      const config = WebDavConfig();

      expect(config.backupImages, isTrue);
      expect(config.syncPath, AppConfig.defaultWebDavPath);
    });

    test('JSON 序列化保留 backupImages 开关', () {
      const config = WebDavConfig(
        serverUrl: 'https://dav.example.com',
        username: 'alice',
        password: 'secret',
        backupImages: false,
      );

      final restored = WebDavConfig.fromJson(config.toJson());

      expect(restored.backupImages, isFalse);
      expect(restored.serverUrl, 'https://dav.example.com');
    });

    test('旧配置缺少 backupImages 时按默认开启处理', () {
      final restored = WebDavConfig.fromJson({
        'serverUrl': 'https://dav.example.com',
        'username': 'alice',
        'password': 'secret',
      });

      expect(restored.backupImages, isTrue);
    });

    test('copyWith 可以关闭图片附件备份', () {
      final config = const WebDavConfig().copyWith(backupImages: false);

      expect(config.backupImages, isFalse);
    });

    test('默认要求 HTTPS 或本机/内网 HTTP', () {
      expect(
        const WebDavConfig(serverUrl: 'https://dav.example.com')
            .usesSecureTransport,
        isTrue,
      );
      expect(
        const WebDavConfig(serverUrl: 'http://127.0.0.1:8080')
            .usesSecureTransport,
        isTrue,
      );
      expect(
        const WebDavConfig(serverUrl: 'http://192.168.1.20:5005')
            .usesSecureTransport,
        isTrue,
      );
      for (final address in [
        'http://10.example.org',
        'http://192.168.1.2.example.org',
        'http://172.16.0.999',
        'https:///missing-host',
      ]) {
        expect(WebDavConfig(serverUrl: address).usesSecureTransport, isFalse);
      }
      expect(
        const WebDavConfig(serverUrl: 'http://dav.example.com')
            .usesSecureTransport,
        isFalse,
      );
    });
  });

  group('WebDavConfig.backupRecordings（方案 6.3「包含录音」）', () {
    test('首次默认关闭', () {
      const config = WebDavConfig();

      expect(config.backupRecordings, isFalse);
    });

    test('JSON 序列化保留 backupRecordings 开关', () {
      const config = WebDavConfig(
        serverUrl: 'https://dav.example.com',
        username: 'alice',
        password: 'secret',
        backupRecordings: true,
      );

      final restored = WebDavConfig.fromJson(config.toJson());

      expect(restored.backupRecordings, isTrue);
    });

    test('旧配置缺少 backupRecordings 时按默认关闭处理', () {
      final restored = WebDavConfig.fromJson({
        'serverUrl': 'https://dav.example.com',
        'username': 'alice',
        'password': 'secret',
      });

      expect(restored.backupRecordings, isFalse);
    });

    test('copyWith 可以保持/设置 backupRecordings', () {
      final on = const WebDavConfig().copyWith(backupRecordings: true);
      expect(on.backupRecordings, isTrue);
      expect(on.copyWith(username: 'x').backupRecordings, isTrue);
    });
  });
}
