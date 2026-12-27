// ============================================================================
// WP-16 · DesktopDiagnosticsService 脱敏纯函数单测
// 覆盖：Windows / POSIX 路径用户段、非 ASCII 用户名、USERNAME 环境变量、
// JSON / 键值对 / URL query / Bearer 头中的凭证字段。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_diagnostics_service.dart';

void main() {
  group('sanitizePath 路径用户段', () {
    test('Windows 反斜杠路径（含中文用户名）被替换为 <user>', () {
      const input = r'C:\Users\张三\Documents\inkpaper\notes.md';
      expect(
        DesktopDiagnosticsService.sanitizePath(input),
        r'C:\Users\<user>\Documents\inkpaper\notes.md',
      );
    });

    test('Windows 正斜杠路径被替换为 <user>', () {
      const input = 'C:/Users/starstorm/AppData/Roaming/InkPaper';
      expect(
        DesktopDiagnosticsService.sanitizePath(input),
        'C:/Users/<user>/AppData/Roaming/InkPaper',
      );
    });

    test('Linux /home/<user> 被替换为 <user>', () {
      const input = '/home/starstorm/.config/inkpaper';
      expect(
        DesktopDiagnosticsService.sanitizePath(input),
        '/home/<user>/.config/inkpaper',
      );
    });

    test('macOS /Users/<user> 被替换为 <user>', () {
      const input = '/Users/starstorm/Library/Application Support/InkPaper';
      expect(
        DesktopDiagnosticsService.sanitizePath(input),
        '/Users/<user>/Library/Application Support/InkPaper',
      );
    });
  });

  group('redactSensitiveText 凭证脱敏', () {
    test('USERNAME 环境变量值被抹掉', () {
      const input = 'USERNAME=johndoe';
      expect(
        DesktopDiagnosticsService.redactSensitiveText(input),
        'USERNAME=<redacted>',
      );
    });

    test('USER 环境变量值被抹掉', () {
      const input = 'USER=starstorm';
      expect(
        DesktopDiagnosticsService.redactSensitiveText(input),
        'USER=<redacted>',
      );
    });

    test('JSON 中的 apiKey 值被抹掉', () {
      const input = '{"apiKey": "sk-1234567890", "note": "keep-me"}';
      final output = DesktopDiagnosticsService.redactSensitiveText(input);
      expect(output, contains('"apiKey": "<redacted>"'));
      expect(output, contains('"note": "keep-me"'));
      expect(output, isNot(contains('sk-1234567890')));
    });

    test('URL query 中的 token 被抹掉，普通参数保留', () {
      const input =
          'https://api.example.test/v1/notes?token=abc123secret&limit=20';
      final output = DesktopDiagnosticsService.redactSensitiveText(input);
      expect(output, contains('token=<redacted>'));
      expect(output, contains('limit=20'));
      expect(output, isNot(contains('abc123secret')));
    });

    test('password 键值对被抹掉', () {
      const input = 'password=hunter2';
      expect(
        DesktopDiagnosticsService.redactSensitiveText(input),
        'password=<redacted>',
      );
    });

    test('Authorization: Bearer 头只抹凭证，保留方案名', () {
      const input =
          'Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9';
      final output = DesktopDiagnosticsService.redactSensitiveText(input);
      expect(output, startsWith('Authorization: Bearer <redacted>'));
      expect(output, isNot(contains('eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9')));
    });

    test('cookie 字段被抹掉', () {
      const input = 'Cookie: session=xyz987654; theme=dark';
      final output = DesktopDiagnosticsService.redactSensitiveText(input);
      expect(output, isNot(contains('xyz987654')));
      expect(output, contains('theme=dark'));
    });

    test('路径与凭证同时出现时分别脱敏', () {
      const input = r'C:\Users\张三\AppData\inkpaper.log token=abc password=123';
      final output = DesktopDiagnosticsService.redactSensitiveText(input);
      expect(output, contains(r'C:\Users\<user>\AppData\inkpaper.log'));
      expect(output, contains('token=<redacted>'));
      expect(output, contains('password=<redacted>'));
      expect(output, isNot(contains('张三')));
      expect(output, isNot(contains('abc')));
    });

    test('多种 Authorization 方案与 URL userinfo 均脱敏', () {
      const basic = 'Authorization: Basic dXNlcjpwYXNz';
      expect(
        DesktopDiagnosticsService.redactSensitiveText(basic),
        'Authorization: Basic <redacted>',
      );
      const raw = 'Authorization: rawsecretvalue';
      expect(
        DesktopDiagnosticsService.redactSensitiveText(raw),
        'Authorization: <redacted>',
      );
      const url = 'https://alice:s3cr3t@dav.example.com/inkpaper/';
      expect(
        DesktopDiagnosticsService.redactSensitiveText(url),
        'https://<redacted>@dav.example.com/inkpaper/',
      );
    });

    test('前后缀敏感键名与花括号/圆括号分隔符均脱敏且不误伤 author', () {
      const json = '{"aiApiKey": "k1", "iflytekApiKey": "k2", '
          '"webdavPassword": "p1", "notionToken": "t1", '
          '"wereadCookie": "c1", "author": "alice"}';
      final out = DesktopDiagnosticsService.redactSensitiveText(json);
      expect(out, contains('"aiApiKey": "<redacted>"'));
      expect(out, contains('"iflytekApiKey": "<redacted>"'));
      expect(out, contains('"webdavPassword": "<redacted>"'));
      expect(out, contains('"notionToken": "<redacted>"'));
      expect(out, contains('"wereadCookie": "<redacted>"'));
      expect(out, contains('"author": "alice"'));

      const kv = '{token: abc123} (password: hunter2)';
      expect(
        DesktopDiagnosticsService.redactSensitiveText(kv),
        '{token: <redacted>} (password: <redacted>)',
      );
    });

    test('裸令牌格式兜底脱敏', () {
      const input = 'sk-1234567890abcdef1234 ntn_abc123def secret_xyz789';
      final out = DesktopDiagnosticsService.redactSensitiveText(input);
      expect(out, '<redacted> <redacted> <redacted>');
    });
  });
}
