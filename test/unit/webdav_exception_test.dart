import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/webdav_service.dart';

class _FakeResponse {
  const _FakeResponse(this.statusCode);
  final int statusCode;
}

class _FakeHttpError {
  const _FakeHttpError(this.response);
  final _FakeResponse response;
}

void main() {
  group('WebDavException.statusCode', () {
    test('显式传入 statusCode 优先保留', () {
      final ex = WebDavException(
        '读取',
        '/InkPaper/manifest.json',
        'boom',
        statusCode: 404,
      );
      expect(ex.statusCode, 404);
    });

    test('从内层 response.statusCode 提取状态码', () {
      final ex = WebDavException(
        '创建目录',
        '/InkPaper/',
        const _FakeHttpError(_FakeResponse(503)),
      );
      expect(ex.statusCode, 503);
    });

    test('嵌套 WebDavException 自动透传 statusCode', () {
      final inner = WebDavException(
        '读取',
        '/InkPaper/a.json',
        'timeout',
        statusCode: 409,
      );
      final outer = WebDavException('创建目录', '/InkPaper/', inner);
      expect(outer.statusCode, 409);
    });

    test('普通异常无 response 字段时 statusCode 为 null', () {
      final ex = WebDavException('上传', '/InkPaper/a.json', StateError('fail'));
      expect(ex.statusCode, isNull);
    });
  });
}
