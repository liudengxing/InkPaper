import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/reminder_notification_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/reminder_notification_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen>
    with TickerProviderStateMixin {
  bool _isLoading = false;
  final ReminderNotificationService _reminderService =
      ReminderNotificationService();

  // 🔥 通知列表
  List<UnifiedNotification> _unifiedNotifications = [];

  // 动画控制器
  late AnimationController _fadeController;
  late Animation<double> _fadeAnimation;

  @override
  void initState() {
    super.initState();

    // 初始化动画
    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _fadeAnimation = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _fadeController, curve: Curves.easeOut),
    );

    // 页面加载后立即刷新通知
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        Provider.of<AppProvider>(context, listen: false)
            .refreshUnreadAnnouncementsCount();
        _loadAllNotifications();
      }
    });
  }

  @override
  void dispose() {
    _fadeController.dispose();
    super.dispose();
  }

  /// 🔥 加载所有通知（提醒通知）
  Future<void> _loadAllNotifications() async {
    try {
      // 获取提醒通知
      final reminderNotifications =
          await _reminderService.getAllReminderNotifications();
      final reminders =
          reminderNotifications.map(UnifiedNotification.fromReminder).toList();

      // 🔥 市场主流做法：未读优先，然后按时间倒序
      reminders.sort((a, b) {
        if (!a.isRead && b.isRead) {
          return -1;
        }
        if (a.isRead && !b.isRead) {
          return 1;
        }
        return b.publishDate.compareTo(a.publishDate);
      });

      if (mounted) {
        setState(() {
          _unifiedNotifications = reminders;
        });
        unawaited(_fadeController.forward(from: 0));
      }
    } on Object catch (e) {
      debugPrint('❌ [NotificationsScreen] 加载通知失败: $e');
    }
  }

  /// 🎨 获取时间分组标签
  String _getTimeGroupLabel(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final notificationDay = DateTime(date.year, date.month, date.day);

    if (notificationDay == today) {
      return AppLocalizationsSimple.of(context)?.today ?? '今天';
    } else if (notificationDay == yesterday) {
      return AppLocalizationsSimple.of(context)?.yesterday ?? '昨天';
    } else if (now.difference(date).inDays < 7) {
      return AppLocalizationsSimple.of(context)?.thisWeek ?? '本周';
    } else if (now.difference(date).inDays < 30) {
      return AppLocalizationsSimple.of(context)?.thisMonth ?? '本月';
    } else {
      return AppLocalizationsSimple.of(context)?.earlier ?? '更早';
    }
  }

  /// 🎨 构建分组通知列表
  Map<String, List<UnifiedNotification>> _groupNotificationsByTime() {
    final grouped = <String, List<UnifiedNotification>>{};

    for (final notification in _unifiedNotifications) {
      final group = _getTimeGroupLabel(notification.publishDate);
      if (!grouped.containsKey(group)) {
        grouped[group] = [];
      }
      grouped[group]!.add(notification);
    }

    return grouped;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    final accent = SettingsPalette.accent(context);

    return SettingsScaffold(
      title: l10n?.notificationCenter ?? '通知中心',
      actions: [
        if (!_isLoading) ...[
          TextButton(
            onPressed: () => _clearReadNotifications(context),
            style: TextButton.styleFrom(
              foregroundColor: accent,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              l10n?.clear ?? '清除',
              style:
                  const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500),
            ),
          ),
          TextButton(
            onPressed: () => _markAllAsRead(context),
            style: TextButton.styleFrom(
              foregroundColor: accent,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              l10n?.markAllRead ?? '全部已读',
              style:
                  const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ],
      scrollable: false,
      padding: EdgeInsets.zero,
      children: [
        Expanded(child: _buildNotificationsList(context)),
      ],
    );
  }

  Widget _buildNotificationsList(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_unifiedNotifications.isEmpty) {
      final l10n = AppLocalizationsSimple.of(context);
      return Center(
        child: FadeTransition(
          opacity: _fadeAnimation,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SettingsIcon(
                SettingsGlyph.bell,
                size: 44,
                color: SettingsPalette.chevron(context),
              ),
              const SizedBox(height: 16),
              Text(
                l10n?.noNotifications ?? '暂无通知',
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w500,
                  color: SettingsPalette.subtitle(context),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '您目前没有新的通知消息',
                style: TextStyle(
                  fontSize: 12.5,
                  color: SettingsPalette.chevron(context),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 分组通知
    final groupedNotifications = _groupNotificationsByTime();
    final groups = [
      AppLocalizationsSimple.of(context)?.today ?? '今天',
      AppLocalizationsSimple.of(context)?.yesterday ?? '昨天',
      AppLocalizationsSimple.of(context)?.thisWeek ?? '本周',
      AppLocalizationsSimple.of(context)?.thisMonth ?? '本月',
      AppLocalizationsSimple.of(context)?.earlier ?? '更早',
    ];

    return RefreshIndicator(
      onRefresh: () => _refreshAllNotifications(context),
      child: FadeTransition(
        opacity: _fadeAnimation,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(
            SettingsMetrics.pageHorizontalPadding,
            0,
            SettingsMetrics.pageHorizontalPadding,
            32,
          ),
          children: [
            for (final group in groups.where(groupedNotifications.containsKey))
              SettingsSection(
                title: group,
                children: [
                  for (final entry
                      in groupedNotifications[group]!.asMap().entries)
                    _buildUnifiedNotificationCard(
                      context,
                      entry.value,
                      index: entry.key,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  /// 🎨 应用风格通知行（带滑动操作）
  Widget _buildUnifiedNotificationCard(
    BuildContext context,
    UnifiedNotification notification, {
    int index = 0,
  }) {
    final theme = Theme.of(context);
    final accent = SettingsPalette.accent(context);
    final isRead = notification.isRead;

    return Dismissible(
      key: Key(notification.id),
      direction: DismissDirection.endToStart,
      background: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        decoration: BoxDecoration(
          color: Colors.red.shade400,
          borderRadius: BorderRadius.circular(SettingsMetrics.rowRadius),
        ),
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: const Icon(
          Icons.delete_outline_rounded,
          color: Colors.white,
          size: 22,
        ),
      ),
      confirmDismiss: (direction) async {
        if (notification.isReminder) {
          // 触觉反馈
          unawaited(HapticFeedback.mediumImpact());
          return true;
        }
        return false; // 非提醒通知不允许滑动删除
      },
      onDismissed: (direction) async {
        if (notification.isReminder) {
          final appProvider = Provider.of<AppProvider>(context, listen: false);
          await _reminderService.deleteReminderNotification(notification.id);
          await appProvider.refreshUnreadAnnouncementsCount();
          unawaited(_loadAllNotifications());
          if (mounted && context.mounted) {
            SnackBarUtils.showSuccess(
              context,
              AppLocalizationsSimple.of(context)?.notificationDeleted ??
                  '已删除通知',
            );
          }
        }
      },
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: Duration(milliseconds: 300 + index * 50),
        curve: Curves.easeOut,
        builder: (context, value, child) => Transform.translate(
          offset: Offset(0, 12 * (1 - value)),
          child: Opacity(
            opacity: value,
            child: child,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              HapticFeedback.selectionClick();
              _handleNotificationTap(context, notification);
            },
            borderRadius: BorderRadius.circular(SettingsMetrics.rowRadius),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SettingsMetrics.rowHorizontalPadding,
                vertical: 11,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: SettingsIcon(
                      notification.isReminder
                          ? SettingsGlyph.bell
                          : SettingsGlyph.info,
                      color: isRead ? SettingsPalette.icon(context) : accent,
                    ),
                  ),
                  const SizedBox(width: SettingsMetrics.iconGap),
                  // 内容区域
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                notification.title,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w500,
                                  color: isRead
                                      ? SettingsPalette.subtitle(context)
                                      : theme.colorScheme.onSurface,
                                  height: 1.3,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _formatTimeAgo(notification.publishDate),
                              style: TextStyle(
                                fontSize: 12.5,
                                color: SettingsPalette.value(context),
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        // 内容
                        Text(
                          notification.content,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: SettingsPalette.subtitle(context),
                            height: 1.4,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  // 未读指示器
                  if (!isRead) ...[
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 🎨 格式化相对时间（iOS风格）
  String _formatTimeAgo(DateTime dateTime) {
    final now = DateTime.now();
    final difference = now.difference(dateTime);

    if (difference.inMinutes < 1) {
      return '刚刚';
    } else if (difference.inMinutes < 60) {
      return '${difference.inMinutes}分钟前';
    } else if (difference.inHours < 24) {
      return '${difference.inHours}小时前';
    } else if (difference.inDays < 7) {
      return '${difference.inDays}天前';
    } else {
      return _formatDate(dateTime);
    }
  }

  /// 🔥 处理通知点击（大厂逻辑：点击后标记已读 + 清除提醒）
  Future<void> _handleNotificationTap(
    BuildContext context,
    UnifiedNotification notification,
  ) async {
    if (notification.isReminder) {
      await _reminderService.markAsClicked(notification.id);

      if (notification.noteId != null) {
        if (!mounted || !context.mounted) {
          return;
        }
        final appProvider = Provider.of<AppProvider>(context, listen: false);
        try {
          await appProvider.cancelNoteReminder(notification.noteId!);
          if (!mounted || !context.mounted) {
            return;
          }
          debugPrint('✅ [NotificationsScreen] 已清除笔记提醒: ${notification.noteId}');
        } on Object catch (e) {
          debugPrint('⚠️ [NotificationsScreen] 清除提醒失败: $e');
        }
      }

      if (!mounted || !context.mounted) {
        return;
      }
      final appProvider = Provider.of<AppProvider>(context, listen: false);
      if (mounted && context.mounted) {
        await appProvider.refreshUnreadAnnouncementsCount();
        await _loadAllNotifications();
      }

      if (mounted && context.mounted && notification.noteId != null) {
        unawaited(context.push('/note/${notification.noteId}'));
      }
    }
  }

  /// 🔥 刷新所有通知
  Future<void> _refreshAllNotifications(BuildContext context) async {
    if (_isLoading) {
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      await _loadAllNotifications();
    } on Object {
      if (mounted && context.mounted) {
        SnackBarUtils.showError(
          context,
          AppLocalizationsSimple.of(context)?.refreshNotificationsFailed ??
              '刷新通知失败，请检查网络连接',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  String _formatDate(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  /// 🔥 标记所有通知为已读
  Future<void> _markAllAsRead(BuildContext context) async {
    if (_isLoading) {
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      final appProvider = Provider.of<AppProvider>(context, listen: false);
      await _reminderService.markAllAsRead();
      await appProvider.refreshUnreadAnnouncementsCount();
      await _loadAllNotifications();

      if (mounted && context.mounted) {
        SnackBarUtils.showSuccess(context, '已全部标记为已读');
      }
    } on Object {
      if (mounted && context.mounted) {
        SnackBarUtils.showError(context, '操作失败');
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  /// 🔥 清除已读通知（大厂逻辑：只清除已读，保留未读）
  Future<void> _clearReadNotifications(BuildContext context) async {
    if (_isLoading) {
      return;
    }

    final readCount = _unifiedNotifications.where((n) => n.isRead).length;

    if (readCount == 0) {
      SnackBarUtils.showInfo(
        context,
        AppLocalizationsSimple.of(context)?.noReadNotificationsToDelete ??
            '没有已读通知可清除',
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final isDarkMode = Theme.of(context).brightness == Brightness.dark;
        return AlertDialog(
          backgroundColor: isDarkMode ? AppTheme.darkCardColor : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: Text(
            AppLocalizationsSimple.of(context)?.clearReadNotifications ??
                '清除已读通知',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: isDarkMode
                  ? AppTheme.darkTextPrimaryColor
                  : AppTheme.textPrimaryColor,
            ),
          ),
          content: Text(
            AppLocalizationsSimple.of(context)
                    ?.confirmClearReadNotifications(readCount) ??
                '确定要清除 $readCount 条已读通知吗？此操作不可恢复。',
            style: TextStyle(
              fontSize: 14,
              color: isDarkMode
                  ? AppTheme.darkTextSecondaryColor
                  : AppTheme.textSecondaryColor,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                HapticFeedback.selectionClick();
                Navigator.pop(context, false);
              },
              child: Text(
                '取消',
                style: TextStyle(
                  fontSize: 16,
                  color: isDarkMode
                      ? AppTheme.primaryLightColor
                      : AppTheme.primaryColor,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            TextButton(
              onPressed: () {
                HapticFeedback.mediumImpact();
                Navigator.pop(context, true);
              },
              child: Text(
                '确定',
                style: TextStyle(
                  fontSize: 16,
                  color: Colors.red.shade400,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );

    if (confirmed != true) {
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      final readReminders =
          _unifiedNotifications.where((n) => n.isReminder && n.isRead).toList();

      for (final notification in readReminders) {
        await _reminderService.deleteReminderNotification(notification.id);
      }

      if (!mounted || !context.mounted) {
        return;
      }
      final appProvider = Provider.of<AppProvider>(context, listen: false);
      await appProvider.refreshUnreadAnnouncementsCount();
      await _loadAllNotifications();
      if (!mounted || !context.mounted) {
        return;
      }

      if (mounted && context.mounted) {
        SnackBarUtils.showSuccess(
          context,
          AppLocalizationsSimple.of(context)?.notificationsCleared(readCount) ??
              '已清除 $readCount 条通知',
        );
      }
    } on Object {
      if (mounted && context.mounted) {
        SnackBarUtils.showError(
          context,
          AppLocalizationsSimple.of(context)?.clearFailed ?? '清除失败',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }
}
