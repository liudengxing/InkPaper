// ============================================================================
// WP-11 · 远端回收站解析模型单测
// 覆盖：完整归档 JSON 解析、缺字段降级（id / tags / deletedAt / 空正文）、
// 文件名解析、标题剥离 Markdown 前缀。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/views/desktop_remote_trash_view.dart';

void main() {
  test('完整归档 JSON：字段映射到条目模型', () {
    final entry = RemoteTrashEntry.fromArchive(
      fileName: 'note-1.json',
      sizeBytes: 2048,
      json: <String, dynamic>{
        'id': 'note-1',
        'content': '# 购物清单\n牛奶\n面包',
        'tags': <String>['生活', '采购'],
        'deletedAt': '2026-01-02T08:30:00.000Z',
        'updatedAt': '2026-01-02T08:00:00.000Z',
        'deviceId': 'dev-android',
      },
    );

    expect(entry.noteId, 'note-1');
    expect(entry.archiveFileName, 'note-1.json');
    expect(entry.title, '购物清单');
    expect(entry.tags, <String>['生活', '采购']);
    expect(entry.deletedAt, DateTime.utc(2026, 1, 2, 8, 30));
    expect(entry.updatedAt, DateTime.utc(2026, 1, 2, 8));
    expect(entry.deviceId, 'dev-android');
    expect(entry.sizeBytes, 2048);
    expect(entry.content, contains('牛奶'));
  });

  test('缺字段降级：id 回退文件名、tags 从正文提取、deletedAt 回退 updatedAt', () {
    final entry = RemoteTrashEntry.fromArchive(
      fileName: 'note-2.json',
      json: <String, dynamic>{
        'content': '读书笔记 #工作 #随笔\n第二段',
        'updatedAt': '2026-01-03T10:00:00.000Z',
      },
    );

    expect(entry.noteId, 'note-2');
    expect(entry.title, '读书笔记 #工作 #随笔');
    expect(entry.tags, <String>['工作', '随笔']);
    expect(entry.deletedAt, DateTime.utc(2026, 1, 3, 10));
    expect(entry.sizeBytes, isNull);
  });

  test('空正文：标题兜底「未命名笔记」', () {
    final entry = RemoteTrashEntry.fromArchive(
      fileName: 'note-3.json',
      json: <String, dynamic>{'content': ''},
    );
    expect(entry.title, '未命名笔记');
    expect(entry.content, isNull);
  });

  test('文件名解析：`<id>.json` 提取 ID，含点号保留，不匹配返回 null', () {
    expect(remoteTrashNoteIdFromFileName('abc.json'), 'abc');
    expect(remoteTrashNoteIdFromFileName('a.b.c.json'), 'a.b.c');
    expect(remoteTrashNoteIdFromFileName('notes.md'), isNull);
  });

  test('标题剥离：标题 / 列表 / 引用前缀与图片嵌入', () {
    expect(remoteTrashTitleFromContent('#  项目会议'), '项目会议');
    expect(remoteTrashTitleFromContent('- 待办事项'), '待办事项');
    expect(remoteTrashTitleFromContent('> 引用的一句话'), '引用的一句话');
    expect(
      remoteTrashTitleFromContent('![图](img.png)\n正文标题'),
      '正文标题',
    );
    expect(remoteTrashTitleFromContent('\n\n   '), '未命名笔记');
  });
}
