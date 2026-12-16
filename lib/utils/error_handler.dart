import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/services/observability_service.dart';

/// 统一错误处理器（本地）。
///
/// 2026-12 起项目不再向任何外部服务上报错误：Sentry 需要构建期注入 DSN，
/// 而正式包从来没有注入过，等于一直是关的；云验证后端（api.didichou.site）
/// 也一并退役。这里只保留两件事：
///
/// 1. 把异常写进 Dart 侧结构化日志（`StructuredLogger`，只落内存缓冲）；
/// 2. 在 debug 包把堆栈打到控制台。
///
/// 原来基于 Sentry 的 `setUser` / `clearUser` / `addBreadcrumb` / `captureMessage`
/// 等接口一并删除——全仓库只有本文件自己调用它们，没有任何业务代码依赖。
class ErrorHandler {
  ErrorHandler._internal();

  /// 严重程度。原来直接复用 Sentry 的枚举，去掉 SDK 后保留一份同名的，
  /// 这样调用点不需要跟着改。
  static const String levelInfo = 'info';
  static const String levelWarning = 'warning';
  static const String levelError = 'error';
  static const String levelFatal = 'fatal';

  /// 捕获异常
  ///
  /// [exception] 异常对象
  /// [stackTrace] 堆栈信息
  /// [context] 额外的上下文信息
  /// [level] 严重程度，见本类的 `levelXxx` 常量
  static Future<void> captureException(
    Object exception, {
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
    String level = levelError,
  }) async {
    try {
      if (kDebugMode) {
        debugPrint('❌ [Error] $exception');
        if (stackTrace != null) {
          debugPrint('Stack trace:\n$stackTrace');
        }
      }

      StructuredLogger().error(
        'Unhandled ${exception.runtimeType}',
        category: 'error_handler',
        error: exception,
        stackTrace: stackTrace,
        context: {
          'level': level,
          ...?context,
        },
      );
    } on Object catch (e) {
      // 错误处理本身不能再抛，否则会盖掉原始异常。
      if (kDebugMode) {
        debugPrint('⚠️  [Error] Failed to record exception: $e');
      }
    }
  }

  /// 包装异步操作，自动捕获异常
  static Future<T?> wrapAsync<T>(
    Future<T> Function() operation, {
    String? operationName,
    T? fallbackValue,
    bool shouldRethrow = false,
  }) async {
    try {
      return await operation();
    } on Object catch (exception, stackTrace) {
      await captureException(
        exception,
        stackTrace: stackTrace,
        context: {
          'operation': operationName ?? 'unknown',
          'timestamp': DateTime.now().toIso8601String(),
        },
      );

      if (shouldRethrow) {
        rethrow;
      }

      return fallbackValue;
    }
  }

  /// 包装同步操作，自动捕获异常
  static T? wrapSync<T>(
    T Function() operation, {
    String? operationName,
    T? fallbackValue,
    bool shouldRethrow = false,
  }) {
    try {
      return operation();
    } on Object catch (exception, stackTrace) {
      unawaited(
        captureException(
          exception,
          stackTrace: stackTrace,
          context: {
            'operation': operationName ?? 'unknown',
            'timestamp': DateTime.now().toIso8601String(),
          },
        ),
      );

      if (shouldRethrow) {
        rethrow;
      }

      return fallbackValue;
    }
  }
}

/// 全局错误捕获器
/// 捕获所有未处理的异常
class GlobalErrorCatcher {
  /// 初始化全局错误捕获
  static void initialize() {
    // 捕获 Flutter 框架错误
    FlutterError.onError = (FlutterErrorDetails details) {
      FlutterError.presentError(details);

      unawaited(
        ErrorHandler.captureException(
          details.exception,
          stackTrace: details.stack,
          context: {
            'error_type': 'flutter_error',
            'library': details.library ?? 'unknown',
            'context': details.context?.toString() ?? 'unknown',
          },
        ),
      );
    };

    // 捕获 Dart 异步错误
    PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(
        ErrorHandler.captureException(
          error,
          stackTrace: stack,
          context: {
            'error_type': 'async_error',
          },
          level: ErrorHandler.levelFatal,
        ),
      );

      return true; // 表示已处理
    };
  }
}

/// API错误分类
class ApiError implements Exception {
  ApiError({
    required this.message,
    this.statusCode,
    this.endpoint,
    this.data,
  });
  final int? statusCode;
  final String message;
  final String? endpoint;
  final Map<String, dynamic>? data;

  @override
  String toString() =>
      'ApiError(statusCode: $statusCode, message: $message, endpoint: $endpoint)';
}

class NetworkError implements Exception {
  NetworkError(this.message);
  final String message;

  @override
  String toString() => 'NetworkError: $message';
}

class DatabaseError implements Exception {
  DatabaseError(this.message, {this.operation});
  final String message;
  final String? operation;

  @override
  String toString() => 'DatabaseError: $message (operation: $operation)';
}
