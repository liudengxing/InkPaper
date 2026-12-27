/// 最近一次 WebDAV 备份/恢复的结果。
///
/// 供设置页常驻展示：之前结果只通过 SnackBar 弹一下，用户既来不及看清，
/// 也看不出「图片到底备份了多少」。这里把结果落盘，页面随时可回看。
class WebDavTransferResult {
  const WebDavTransferResult({
    required this.isBackup,
    required this.success,
    required this.finishedAt,
    String? operation,
    this.notes = 0,
    this.downloaded = 0,
    this.deleted = 0,
    this.conflicts = 0,
    this.resources = 0,
    this.resourcesSkipped = 0,
    this.resourcesUnavailable = 0,
    this.errors = 0,
    this.errorSamples = const [],
    this.message = '',
    this.videos = 0,
    this.videosDeferred = 0,
    this.rateLimited = false,
  }) : operation = operation ?? (isBackup ? 'backup' : 'restore');

  factory WebDavTransferResult.fromJson(Map<String, dynamic> json) {
    final isBackup = json['isBackup'] as bool? ?? true;
    final rawOp = json['operation']?.toString();
    final time = json['finishedAt']?.toString();
    return WebDavTransferResult(
      isBackup: isBackup,
      operation: (rawOp == null || rawOp.isEmpty)
          ? (isBackup ? 'backup' : 'restore')
          : rawOp,
      success: json['success'] as bool? ?? false,
      finishedAt: time == null
          ? DateTime.now()
          : DateTime.tryParse(time) ?? DateTime.now(),
      notes: (json['notes'] as num?)?.toInt() ?? 0,
      downloaded: (json['downloaded'] as num?)?.toInt() ?? 0,
      deleted: (json['deleted'] as num?)?.toInt() ?? 0,
      conflicts: (json['conflicts'] as num?)?.toInt() ?? 0,
      resources: (json['resources'] as num?)?.toInt() ?? 0,
      resourcesSkipped: (json['resourcesSkipped'] as num?)?.toInt() ?? 0,
      resourcesUnavailable:
          (json['resourcesUnavailable'] as num?)?.toInt() ?? 0,
      errors: (json['errors'] as num?)?.toInt() ?? 0,
      errorSamples: (json['errorSamples'] as List?)
              ?.map((item) => item.toString())
              .toList() ??
          const [],
      message: json['message']?.toString() ?? '',
      videos: (json['videos'] as num?)?.toInt() ?? 0,
      videosDeferred: (json['videosDeferred'] as num?)?.toInt() ?? 0,
      rateLimited: json['rateLimited'] as bool? ?? false,
    );
  }

  /// true 表示备份，false 表示恢复。
  final bool isBackup;

  /// 操作类型：`'backup'`、`'restore'` 或 `'sync'`。
  final String operation;

  /// 是否为双向同步结果。
  bool get isSync => operation == 'sync';

  /// 本次操作是否成功。
  final bool success;

  /// 完成时间。
  final DateTime finishedAt;

  /// 涉及笔记数（备份=上传，恢复=已恢复，同步=上传）。
  final int notes;

  /// 同步下载的笔记数。
  final int downloaded;

  /// 同步删除的笔记数。
  final int deleted;

  /// 同步冲突的笔记数。
  final int conflicts;

  /// 涉及图片资源数（备份=本次新上传，恢复=落地的图片）。
  final int resources;

  /// 远端已存在、本次跳过的图片数（增量生效的直接体现）。
  final int resourcesSkipped;

  /// 本地没有副本、又没有可用服务器来源，本次没能备份的附件数。
  ///
  /// 与 [errors] 分开：这是「本来就没缓存过」，不是备份失败。
  final int resourcesUnavailable;

  /// 错误数；大于 0 时说明有部分内容没处理成功。
  final int errors;

  /// 前几条失败明细（资源路径 + 原因），用于直接定位问题。
  final List<String> errorSamples;

  /// 失败原因（成功时为空）。
  final String message;

  /// 视频数量（备份=本次新上传，恢复=本次落地）。
  final int videos;

  /// 恢复时用户选择跳过、本次未恢复的视频数。
  final int videosDeferred;

  /// 是否因 WebDAV 服务限流（HTTP 503/429）而安全暂停。
  final bool rateLimited;

  Map<String, dynamic> toJson() => {
        'isBackup': isBackup,
        'operation': operation,
        'success': success,
        'finishedAt': finishedAt.toIso8601String(),
        'notes': notes,
        'downloaded': downloaded,
        'deleted': deleted,
        'conflicts': conflicts,
        'resources': resources,
        'resourcesSkipped': resourcesSkipped,
        'resourcesUnavailable': resourcesUnavailable,
        'errors': errors,
        'errorSamples': errorSamples,
        'message': message,
        'videos': videos,
        'videosDeferred': videosDeferred,
        'rateLimited': rateLimited,
      };
}
