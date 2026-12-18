import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/screens/feedback_screen.dart';
import 'package:inkpaper/services/feedback/feedback_api_client.dart';
import 'package:inkpaper/services/feedback/feedback_config.dart';
import 'package:inkpaper/services/feedback/feedback_identity.dart';
import 'package:inkpaper/services/feedback/feedback_submitter.dart';
import 'package:inkpaper/utils/support_email.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 反馈页面的界面级测试。
///
/// 重点验证任务书 §5 的界面行为：
/// - 成功 → 清空表单；
/// - 失败 → 保留表单内容；
/// - 请求进行中 → 按钮禁用（防连点）；
/// - 429 → 按钮进入倒计时；
/// - 空白正文 → 不提交。
///
/// 全部走 Mock HTTP，不触达生产接口。
void main() {
  /// 构造一个被测试页面使用的提交器，底层用可编程的 MockClient。
  FeedbackSubmitter buildSubmitter({
    required int statusCode,
    required String body,
    Duration delay = Duration.zero,
    void Function(Map<String, Object?> payload)? onRequest,
  }) {
    final client = FeedbackApiClient(
      client: MockClient((request) async {
        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
        }
        // 把请求体交给回调，便于断言「实际发出去的字节」。
        final decoded = jsonDecodeSafe(request.body);
        if (decoded != null) {
          onRequest?.call(decoded);
        }
        return http.Response(body, statusCode);
      }),
    );
    return FeedbackSubmitter(
      apiClient: client,
      identityResolver: _StubResolver(),
    );
  }

  Future<void> pumpScreen(
    WidgetTester tester, {
    required FeedbackSubmitter submitter,
    FeedbackIdentity identity = const FeedbackIdentity.anonymous(),
  }) async {
    // 默认测试画布是 800×600，反馈页内容（身份卡 + 类型 + 8 行输入框 + 联系方式
    // + 说明 + 按钮）会超出可视区，导致按钮「在屏幕外点不到」。
    // 这里把画布调高到 800×1400，让整页可见——测的是行为，不是滚动。
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: FeedbackScreen(
          submitterOverride: submitter,
          identityOverride: () async => identity,
        ),
      ),
    );
    // 等身份解析完成。
    await tester.pump();
    await tester.pump();
  }

  testWidgets('邮件入口使用独立地址，无邮件应用时地址可复制', (tester) async {
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
    final context = tester.element(find.byType(Scaffold));
    Uri? opened;
    final dialog = openSupportEmail(
      context,
      launch: (uri) async {
        opened = uri;
        return false;
      },
    );
    await tester.pumpAndSettle();
    expect(opened, Uri(scheme: 'mailto', path: AppConfig.supportEmail));
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      AppConfig.supportEmail,
    );
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await dialog;
  });

  testWidgets('提交前退出统计时刷新身份，用户再次确认才匿名提交', (tester) async {
    final requests = <Map<String, Object?>>[];
    await pumpScreen(
      tester,
      submitter: buildSubmitter(
        statusCode: 200,
        body: '{"ok":true,"feedback_id":"abc"}',
        onRequest: requests.add,
      ),
      identity: const FeedbackIdentity.participant(
        '01234567-1234-1234-1234-123456789abc',
      ),
    );
    await tester.enterText(find.byType(TextField).first, '保留这条反馈');
    await tester.tap(find.text('提交反馈'));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(find.text('保留这条反馈'), findsOneWidget);
    expect(find.textContaining('当前为匿名身份'), findsOneWidget);
    await tester.tap(find.text('提交反馈'));
    await tester.pumpAndSettle();
    expect(requests.single.containsKey('install_id'), isFalse);
    expect(requests.single['platform'], 'android');
  });

  testWidgets('不明确的成功回执不清空正文和联系方式', (tester) async {
    await pumpScreen(
      tester,
      submitter: buildSubmitter(
        statusCode: 200,
        body: '{"ok":false,"feedback_id":"abc"}',
      ),
    );
    await tester.enterText(find.byType(TextField).first, '保留正文');
    await tester.enterText(find.byType(TextField).last, 'test@example.org');
    await tester.tap(find.text('提交反馈'));
    await tester.pumpAndSettle();
    expect(find.text('保留正文'), findsOneWidget);
    expect(find.text('test@example.org'), findsOneWidget);
    expect(find.text('反馈已收到'), findsNothing);
  });

  testWidgets('小屏深色模式下弹出键盘后仍可滚动至提交按钮', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: FeedbackScreen(
          submitterOverride: buildSubmitter(statusCode: 503, body: '{}'),
          identityOverride: () async => const FeedbackIdentity.anonymous(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '小屏输入');
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('提交反馈'),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('提交反馈').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('横屏键盘展开时仍能编辑正文并滚动到提交按钮', (tester) async {
    await pumpScreen(
      tester,
      submitter: buildSubmitter(statusCode: 503, body: '{}'),
    );
    final body = find.byWidgetPredicate(
      (widget) => widget is TextField && widget.maxLines == 8,
    );
    await tester.showKeyboard(body);

    tester.view.physicalSize = const Size(640, 320);
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      body,
      48,
      scrollable: find.byType(Scrollable).first,
    );
    expect(body.hitTestable(at: const Alignment(0, -0.85)), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    tester.testTextInput.enterText('横屏输入');
    await tester.pump();
    expect(tester.widget<TextField>(body).controller!.text, '横屏输入');

    final submit = find.text('提交反馈');
    await tester.scrollUntilVisible(
      submit,
      48,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.ancestor(of: submit, matching: find.byType(ListView)),
      findsOneWidget,
    );
    await Scrollable.ensureVisible(tester.element(submit), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(submit.hitTestable(), findsOneWidget);
    expect(
      tester
          .widget<SettingsPrimaryButton>(find.byType(SettingsPrimaryButton))
          .onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('页面渲染：四种类型、正文框、联系方式、身份提示都在', (tester) async {
    final submitter = buildSubmitter(
      statusCode: 200,
      body: '{"ok":true,"feedback_id":"abc"}',
    );
    await pumpScreen(tester, submitter: submitter);

    expect(find.text('意见反馈'), findsOneWidget);
    for (final category in FeedbackCategory.values) {
      expect(find.text(category.label), findsOneWidget);
    }
    expect(find.text('反馈内容'), findsOneWidget);
    expect(find.text('联系方式（选填）'), findsOneWidget);
    expect(find.text('匿名身份'), findsOneWidget);
    expect(find.text('提交反馈'), findsOneWidget);
    // 字数计数初始为 0/2000。
    expect(find.text('0/2000'), findsOneWidget);
  });

  testWidgets('参与者身份会显示「参与者身份」', (tester) async {
    final submitter = buildSubmitter(
      statusCode: 200,
      body: '{"ok":true,"feedback_id":"abc"}',
    );
    await pumpScreen(
      tester,
      submitter: submitter,
      identity: const FeedbackIdentity.participant(
        '11111111-2222-3333-4444-555555555555',
      ),
    );

    expect(find.text('参与者身份'), findsOneWidget);
    expect(find.text('匿名身份'), findsNothing);
  });

  testWidgets('空白正文点击提交 → 不发出请求，表单不变', (tester) async {
    var requestCount = 0;
    final submitter = buildSubmitter(
      statusCode: 200,
      body: '{"ok":true,"feedback_id":"abc"}',
      onRequest: (_) => requestCount++,
    );
    await pumpScreen(tester, submitter: submitter);

    await tester.tap(find.text('提交反馈'));
    await tester.pump();

    expect(requestCount, 0, reason: '空白正文不应发请求');
    expect(find.text('请填写反馈内容'), findsOneWidget);
  });

  testWidgets('提交成功 → 清空表单并弹出成功提示', (tester) async {
    var requestCount = 0;
    final submitter = buildSubmitter(
      statusCode: 200,
      body: '{"ok":true,"feedback_id":"9c1f0f0e-6b7a"}',
      onRequest: (_) => requestCount++,
    );
    await pumpScreen(tester, submitter: submitter);

    await tester.enterText(find.byType(TextField).first, '同步偶发 502');
    await tester.enterText(find.byType(TextField).last, 'a@b.com');
    await tester.pump();

    await tester.tap(find.text('提交反馈'));
    await tester.pumpAndSettle();

    expect(requestCount, 1);
    expect(find.text('反馈已收到'), findsOneWidget);

    // 关掉弹窗后检查输入框已清空。
    await tester.tap(find.text('好的'));
    await tester.pumpAndSettle();

    final fields =
        tester.widgetList<TextField>(find.byType(TextField)).toList();
    for (final field in fields) {
      expect(field.controller!.text, isEmpty, reason: '成功后表单必须清空');
    }
  });

  testWidgets('提交失败（503）→ 保留表单内容', (tester) async {
    final submitter = buildSubmitter(
      statusCode: 503,
      body: '{"ok":false,"error":"TEMPORARILY_UNAVAILABLE"}',
    );
    await pumpScreen(tester, submitter: submitter);

    await tester.enterText(find.byType(TextField).first, '我写的内容');
    await tester.enterText(find.byType(TextField).last, 'user@example.com');
    await tester.pump();

    await tester.tap(find.text('提交反馈'));
    await tester.pumpAndSettle();

    final fields =
        tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields.first.controller!.text, '我写的内容', reason: '失败必须保留正文');
    expect(
      fields.last.controller!.text,
      'user@example.com',
      reason: '失败必须保留联系方式',
    );
    expect(find.text('服务暂时不可用，请稍后再试'), findsOneWidget);
  });

  testWidgets('超时 → 保留表单，提示内容已保留', (tester) async {
    // 用很短的超时制造超时。
    final timedOutSubmitter = FeedbackSubmitter(
      apiClient: FeedbackApiClient(
        client: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return http.Response('{"ok":true,"feedback_id":"abc"}', 200);
        }),
        timeout: const Duration(milliseconds: 10),
      ),
      identityResolver: _StubResolver(),
    );
    await pumpScreen(tester, submitter: timedOutSubmitter);

    await tester.enterText(find.byType(TextField).first, '超时测试内容');
    await tester.pump();

    await tester.tap(find.text('提交反馈'));
    await tester.pumpAndSettle();

    final field = tester.widgetList<TextField>(find.byType(TextField)).first;
    expect(field.controller!.text, '超时测试内容');
    expect(find.textContaining('超时'), findsWidgets);
  });

  testWidgets('429 限流 → 按钮进入倒计时并禁用', (tester) async {
    final submitter = buildSubmitter(
      statusCode: 429,
      body: '{"ok":false,"error":"RATE_LIMITED","retry_after_seconds":90}',
    );
    await pumpScreen(tester, submitter: submitter);

    await tester.enterText(find.byType(TextField).first, '内容');
    await tester.pump();

    await tester.tap(find.text('提交反馈'));
    await tester.pumpAndSettle();

    // 按钮文案变成倒计时，且不可点。
    expect(find.textContaining('请等待'), findsOneWidget);
    final button = tester
        .widget<SettingsPrimaryButton>(find.byType(SettingsPrimaryButton));
    expect(button.onPressed, isNull, reason: '限流期间按钮必须禁用');

    // 内容仍然保留。
    final field = tester.widgetList<TextField>(find.byType(TextField)).first;
    expect(field.controller!.text, '内容');
  });

  testWidgets('请求进行中按钮禁用，连点只发一次', (tester) async {
    var requestCount = 0;
    final submitter = buildSubmitter(
      statusCode: 200,
      body: '{"ok":true,"feedback_id":"abc"}',
      delay: const Duration(milliseconds: 200),
      onRequest: (_) => requestCount++,
    );
    await pumpScreen(tester, submitter: submitter);

    await tester.enterText(find.byType(TextField).first, '内容');
    await tester.pump();

    await tester.tap(find.text('提交反馈'));
    await tester.pump(); // 进入提交中状态

    // 此时按钮应禁用。
    final button = tester
        .widget<SettingsPrimaryButton>(find.byType(SettingsPrimaryButton));
    expect(button.onPressed, isNull, reason: '提交中按钮必须禁用');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // 再点一次（虽然禁用，也验证不会触发）。
    await tester.tap(find.byType(SettingsPrimaryButton), warnIfMissed: false);
    await tester.pump();

    await tester.pumpAndSettle();
    expect(requestCount, 1, reason: '连点只能发一次请求');
  });

  testWidgets('超过 2000 字 → 按钮禁用且计数变红', (tester) async {
    final submitter = buildSubmitter(
      statusCode: 200,
      body: '{"ok":true,"feedback_id":"abc"}',
    );
    await pumpScreen(tester, submitter: submitter);

    await tester.enterText(find.byType(TextField).first, 'a' * 2001);
    await tester.pump();

    final button = tester
        .widget<SettingsPrimaryButton>(find.byType(SettingsPrimaryButton));
    expect(button.onPressed, isNull, reason: '超长时按钮应禁用');
    expect(find.text('2001/2000'), findsOneWidget);
  });

  testWidgets('联系方式里的换行被过滤成空格', (tester) async {
    final submitter = buildSubmitter(
      statusCode: 200,
      body: '{"ok":true,"feedback_id":"abc"}',
    );
    await pumpScreen(tester, submitter: submitter);

    await tester.enterText(find.byType(TextField).last, 'a@b.com\n第二行');
    await tester.pump();

    final field = tester.widgetList<TextField>(find.byType(TextField)).last;
    expect(field.controller!.text.contains('\n'), isFalse);
  });

  testWidgets('匿名身份提交时请求体不含 install_id', (tester) async {
    Map<String, Object?>? sent;
    final submitter = buildSubmitter(
      statusCode: 200,
      body: '{"ok":true,"feedback_id":"abc"}',
      onRequest: (payload) => sent = payload,
    );
    await pumpScreen(tester, submitter: submitter);

    await tester.enterText(find.byType(TextField).first, '匿名测试');
    await tester.pump();
    await tester.tap(find.text('提交反馈'));
    await tester.pumpAndSettle();

    expect(sent, isNotNull);
    expect(sent!['identity_mode'], 'anonymous');
    expect(sent!.containsKey('install_id'), isFalse);
    expect(sent!['platform'], 'android');
  });
}

Map<String, Object?>? jsonDecodeSafe(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) {
      return decoded;
    }
    if (decoded is Map) {
      return decoded.map((k, v) => MapEntry(k.toString(), v));
    }
    return null;
  } on Object {
    return null;
  }
}

/// 固定返回匿名身份的解析器替身。
class _StubResolver implements FeedbackIdentityResolver {
  @override
  Future<FeedbackIdentity> resolve() async =>
      const FeedbackIdentity.anonymous();
}
