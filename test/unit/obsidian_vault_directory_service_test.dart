// ============================================================
// OBS-03 · Obsidian vault 目录会话的 Dart 端
//
// 用假 MethodChannel 验证：返回值解析、取消、错误分类（授权失效/超限/磁盘/
// 忙碌/会话失效）、刷新参数与释放的幂等。原生真实分类由 Kotlin 单测覆盖，
// 真机系统授权由 Codex 验收。
// ============================================================

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/obsidian_vault_directory_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(ObsidianVaultDirectoryService.channelName);

  late List<MethodCall> calls;

  void install(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return handler(call);
    });
  }

  Map<Object?, Object?> argumentsOf(MethodCall call) =>
      (call.arguments as Map<Object?, Object?>?) ?? <Object?, Object?>{};

  setUp(() {
    calls = <MethodCall>[];
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('OS-01 pickVault 解析会话、快照根与计数', () async {
    install(
      (call) async => <String, Object?>{
        'sessionId': 'vault-1',
        'localRootPath': r'C:\files\obsidian_vault\vault-1\snap',
        'persisted': true,
        'scannedNotes': 12,
        'scannedImages': 3,
        'skippedFiles': 4,
        'copiedBytes': 8192,
      },
    );

    final snapshot = await ObsidianVaultDirectoryService().pickVault();

    expect(snapshot, isNotNull);
    expect(snapshot!.sessionId, 'vault-1');
    expect(snapshot.localRootPath, r'C:\files\obsidian_vault\vault-1\snap');
    expect(snapshot.persisted, isTrue);
    expect(snapshot.scannedNotes, 12);
    expect(snapshot.scannedImages, 3);
    expect(snapshot.skippedFiles, 4);
    expect(snapshot.copiedBytes, 8192);
    expect(calls.single.method, 'pickVault');
  });

  test('OS-02 用户取消返回 null，不抛异常', () async {
    install((call) async => null);

    final snapshot = await ObsidianVaultDirectoryService().pickVault();

    expect(snapshot, isNull);
  });

  test('OS-03 授权失效映射成 permission', () async {
    install((call) async {
      throw PlatformException(
        code: ObsidianVaultDirectoryService.codePermission,
        message: '授权已被回收',
      );
    });

    await expectLater(
      ObsidianVaultDirectoryService().pickVault(),
      throwsA(
        isA<ObsidianVaultException>().having(
          (e) => e.failure,
          'failure',
          ObsidianVaultFailure.permission,
        ),
      ),
    );
  });

  test('OS-03b refreshVault 授权失效映射成 permission 并携带会话', () async {
    install((call) async {
      throw PlatformException(
        code: ObsidianVaultDirectoryService.codePermission,
        message: '授权已被回收',
      );
    });

    await expectLater(
      ObsidianVaultDirectoryService().refreshVault('vault-1'),
      throwsA(
        isA<ObsidianVaultException>()
            .having(
              (e) => e.failure,
              'failure',
              ObsidianVaultFailure.permission,
            )
            .having(
              (e) => e.code,
              'code',
              ObsidianVaultDirectoryService.codePermission,
            ),
      ),
    );

    expect(calls.single.method, 'refreshVault');
    expect(argumentsOf(calls.single)['sessionId'], 'vault-1');
  });

  test('OS-04 超出扫描或复制上限映射成 limit 且保留原因', () async {
    install((call) async {
      throw PlatformException(
        code: ObsidianVaultDirectoryService.codeLimit,
        message: '来源目录层级超过上限（32 层）',
      );
    });

    await expectLater(
      ObsidianVaultDirectoryService().pickVault(),
      throwsA(
        isA<ObsidianVaultException>()
            .having((e) => e.failure, 'failure', ObsidianVaultFailure.limit)
            .having((e) => e.message, 'message', contains('32')),
      ),
    );
  });

  test('OS-05 磁盘不足映射成 disk', () async {
    install((call) async {
      throw PlatformException(
        code: ObsidianVaultDirectoryService.codeDisk,
        message: '设备存储空间不足',
      );
    });

    await expectLater(
      ObsidianVaultDirectoryService().pickVault(),
      throwsA(
        isA<ObsidianVaultException>()
            .having((e) => e.failure, 'failure', ObsidianVaultFailure.disk),
      ),
    );
  });

  test('OS-06 上一次选择未结束映射成 busy', () async {
    install((call) async {
      throw PlatformException(
        code: ObsidianVaultDirectoryService.codeBusy,
        message: '目录选择尚未结束',
      );
    });

    await expectLater(
      ObsidianVaultDirectoryService().pickVault(),
      throwsA(
        isA<ObsidianVaultException>()
            .having((e) => e.failure, 'failure', ObsidianVaultFailure.busy),
      ),
    );
  });

  test('OS-07 会话已释放映射成 session', () async {
    install((call) async {
      throw PlatformException(
        code: ObsidianVaultDirectoryService.codeSession,
        message: '来源会话已释放',
      );
    });

    await expectLater(
      ObsidianVaultDirectoryService().refreshVault('vault-1'),
      throwsA(
        isA<ObsidianVaultException>()
            .having((e) => e.failure, 'failure', ObsidianVaultFailure.session),
      ),
    );
  });

  test('OS-08 没有原生通道时映射成 unavailable', () async {
    await expectLater(
      ObsidianVaultDirectoryService().pickVault(),
      throwsA(
        isA<ObsidianVaultException>().having(
          (e) => e.failure,
          'failure',
          ObsidianVaultFailure.unavailable,
        ),
      ),
    );
  });

  test('OS-09 原生返回缺字段时判为读取失败', () async {
    install((call) async => <String, Object?>{'sessionId': 'vault-1'});

    await expectLater(
      ObsidianVaultDirectoryService().pickVault(),
      throwsA(
        isA<ObsidianVaultException>()
            .having((e) => e.failure, 'failure', ObsidianVaultFailure.read),
      ),
    );
  });

  test('OS-10 refreshVault 带 sessionId 并返回新根目录', () async {
    install(
      (call) async => <String, Object?>{
        'sessionId': 'vault-1',
        'localRootPath': '/data/obsidian_vault/vault-1/snap-2',
        'persisted': false,
        'scannedNotes': 2,
        'scannedImages': 1,
      },
    );

    final snapshot =
        await ObsidianVaultDirectoryService().refreshVault('vault-1');

    expect(snapshot.localRootPath, '/data/obsidian_vault/vault-1/snap-2');
    expect(snapshot.persisted, isFalse);
    expect(calls.single.method, 'refreshVault');
    expect(argumentsOf(calls.single)['sessionId'], 'vault-1');
  });

  test('OS-11 releaseVault 幂等：会话已不存在也算成功', () async {
    install((call) async {
      throw PlatformException(
        code: ObsidianVaultDirectoryService.codeSession,
        message: '来源会话已释放',
      );
    });

    await ObsidianVaultDirectoryService().releaseVault('vault-1');

    expect(calls.single.method, 'releaseVault');
    expect(argumentsOf(calls.single)['sessionId'], 'vault-1');
  });

  test('OS-12 其它释放失败要抛出来，便于诊断', () async {
    install((call) async {
      throw PlatformException(
        code: ObsidianVaultDirectoryService.codeRead,
        message: '删除暂存目录失败',
      );
    });

    await expectLater(
      ObsidianVaultDirectoryService().releaseVault('vault-1'),
      throwsA(
        isA<ObsidianVaultException>()
            .having((e) => e.failure, 'failure', ObsidianVaultFailure.read),
      ),
    );
  });

  test('OS-13 计数兼容 num 与字符串，缺省按 0', () async {
    install(
      (call) async => <String, Object?>{
        'sessionId': 'vault-1',
        'localRootPath': '/tmp/snap',
        'scannedNotes': 5.0,
        'scannedImages': '7',
      },
    );

    final snapshot = await ObsidianVaultDirectoryService().pickVault();

    expect(snapshot!.scannedNotes, 5);
    expect(snapshot.scannedImages, 7);
    expect(snapshot.skippedFiles, 0);
    expect(snapshot.copiedBytes, 0);
  });
}
