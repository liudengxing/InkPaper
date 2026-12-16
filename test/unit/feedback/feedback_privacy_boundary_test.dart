import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/feedback/feedback_config.dart';

/// 隐私边界测试：验证「反馈模块在结构上无法触碰统计授权」。
///
/// 前面 `feedback_test.dart` 里的假 coordinator 用 `noSuchMethod` 兜底，只能
/// 证明「没调用到我关心的方法」，证明力有限。这里换一个角度：**直接检查源码**。
///
/// 三条规则：
/// 1. 反馈模块不 import `analytics_consent.dart`（授权状态模型）；
/// 2. 反馈模块不调用任何统计的写方法（grant / withdraw / decline）；
/// 3. 反馈模块不调用 `getOrCreateInstallId`（会生成 UUID 的那个）。
///
/// 这类测试比行为测试更狠：哪怕将来有人在 `FeedbackIdentityResolver` 里加一行
/// `coordinator.grantConsent()`，这里立刻红。
void main() {
  const feedbackSources = <String>[
    'lib/services/feedback/feedback_config.dart',
    'lib/services/feedback/feedback_api_client.dart',
    'lib/services/feedback/feedback_identity.dart',
    'lib/services/feedback/feedback_submitter.dart',
  ];

  /// 读取源码。`flutter test` 的工作目录是包根目录。
  ///
  /// 去掉注释行再检查——否则「不得调用 grantConsent」会被注释里的说明文字误伤。
  String readCode(String path) {
    final file = File(path);
    expect(file.existsSync(), isTrue, reason: '$path 不存在');
    return file.readAsLinesSync().where((line) {
      final trimmed = line.trimLeft();
      return !trimmed.startsWith('//') && !trimmed.startsWith('///');
    }).join('\n');
  }

  group('反馈模块源码不得越界触碰统计授权', () {
    test('不 import analytics_consent.dart（授权状态模型）', () {
      for (final path in feedbackSources) {
        expect(
          readCode(path).contains('analytics_consent.dart'),
          isFalse,
          reason: '$path 不应直接依赖授权状态模型',
        );
      }
    });

    test('不调用任何会修改授权状态的方法', () {
      const forbidden = <String>[
        'grantConsent',
        'withdrawConsent',
        'dismissConsentPrompt',
      ];
      for (final path in feedbackSources) {
        final code = readCode(path);
        for (final method in forbidden) {
          expect(
            code.contains(method),
            isFalse,
            reason: '$path 出现了 $method，反馈不得修改统计授权',
          );
        }
      }
    });

    test('不调用 getOrCreateInstallId（会生成 UUID）', () {
      for (final path in feedbackSources) {
        expect(
          readCode(path).contains('getOrCreateInstallId'),
          isFalse,
          reason: '$path 不得生成安装标识',
        );
      }
    });

    test('不启动统计协调器', () {
      for (final path in feedbackSources) {
        expect(
          readCode(path).contains('.start('),
          isFalse,
          reason: '$path 不得启动统计',
        );
      }
    });

    test('不引用 analytics.db 或统计仓储', () {
      for (final path in feedbackSources) {
        final code = readCode(path);
        expect(code.contains('analytics.db'), isFalse);
        expect(code.contains('AnalyticsEventRepository'), isFalse);
      }
    });
  });

  group('匿名请求的字段约束（源码级）', () {
    test('install_id 只在 participant 分支出现', () {
      final code = readCode('lib/services/feedback/feedback_identity.dart');
      final lines = code.split('\n');

      // 找到写入 install_id 的那一行。
      final writeIndex = lines.indexWhere(
        (line) => line.contains("payload['install_id']"),
      );
      expect(writeIndex, greaterThan(0), reason: '应当只有一处写入 install_id');

      // 向上回溯找守卫条件。
      final start = writeIndex - 5 < 0 ? 0 : writeIndex - 5;
      final window = lines.sublist(start, writeIndex + 1).join('\n');
      expect(
        window.contains('isParticipant'),
        isTrue,
        reason: 'install_id 的写入必须被 isParticipant 守卫',
      );
    });

    test('匿名请求构造里没有 install_id 字样', () {
      // `FeedbackIdentity.anonymous()` 的构造函数体必须完全不含 install_id。
      final code = readCode('lib/services/feedback/feedback_identity.dart');
      final anonymousBlock = RegExp(
        r'const FeedbackIdentity\.anonymous\(\)\s*:\s*this\._\([^;]*?\);',
        dotAll: true,
      ).firstMatch(code);
      expect(anonymousBlock, isNotNull, reason: '找不到 anonymous 构造');
      expect(
        anonymousBlock!.group(0)!.contains('installId:'),
        isFalse,
        reason: 'anonymous 构造不得传 installId',
      );
    });
  });

  group('配置常量与服务端契约一致', () {
    test('端点指向 /api/feedback 而不是 /api/stat', () {
      expect(FeedbackConfig.endpoint, endsWith('/api/feedback'));
      expect(FeedbackConfig.endpoint.contains('/api/stat'), isFalse);
      expect(FeedbackConfig.endpoint, startsWith('https://'));
    });

    test('platform 为 android（服务端必填）', () {
      expect(FeedbackConfig.platform, 'android');
    });

    test('正文上限 2000，联系方式上限 128', () {
      expect(FeedbackConfig.maxContentLength, 2000);
      expect(FeedbackConfig.maxContactLength, 128);
    });

    test('身份模式与反馈类型的 wireName 与服务端一致', () {
      expect(FeedbackIdentityMode.participant.wireName, 'participant');
      expect(FeedbackIdentityMode.anonymous.wireName, 'anonymous');
      expect(
        FeedbackCategory.values.map((c) => c.wireName).toList(),
        ['bug', 'suggestion', 'question', 'other'],
      );
    });

    test('反馈端点与统计端点是不同的路径', () {
      // 两套服务共用同一个网关域，但路径必须不同——防止有人改错常量。
      const analyticsEndpoint =
          'https://central-barracuda-d5daen37f78d46-1300216280.ap-shanghai.app.tcloudbase.com/api/stat';
      expect(FeedbackConfig.endpoint, isNot(analyticsEndpoint));
      expect(
        Uri.parse(FeedbackConfig.endpoint).host,
        Uri.parse(analyticsEndpoint).host,
        reason: '同域不同路径',
      );
    });
  });
}
