import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';

/// OBS-01 共享契约的回归测试。
///
/// 这些用例是 B/C 依赖的**行为**，不只是字段存在性：
/// - 路径规范化决定记录身份，错一个字符就是「重导变成新笔记」；
/// - 身份必须与正文、时间、导入选项、快照根目录全部无关；
/// - 换根后身份、指纹、重试范围都不能漂移；
/// - 失败范围只能来自 `failedSourceKeys`。
void main() {
  group('ObsidianRelativePath 规范化', () {
    test('OC-01 分隔符、点段与重复斜杠统一', () {
      expect(
        ObsidianRelativePath(r'笔记\子目录\a.md').value,
        '笔记/子目录/a.md',
      );
      expect(ObsidianRelativePath('./笔记//a.md').value, '笔记/a.md');
      expect(ObsidianRelativePath('笔记/./子/../a.md').value, '笔记/a.md');
    });

    test('OC-02 越根、绝对路径、盘符与协议前缀一律非法', () {
      expect(ObsidianRelativePath.tryParse('../外面.md'), isNull);
      expect(ObsidianRelativePath.tryParse('笔记/../../外面.md'), isNull);
      expect(ObsidianRelativePath.tryParse('/绝对.md'), isNull);
      expect(ObsidianRelativePath.tryParse('C:/笔记/a.md'), isNull);
      expect(ObsidianRelativePath.tryParse('file:///a.md'), isNull);
      expect(ObsidianRelativePath.tryParse('   '), isNull);
    });

    test('OC-03 链接目标解码一次，扫描路径一个字都不解码', () {
      // 扫描入口：磁盘上叫什么就是什么。`a%20b.md` 与 `a b.md` 是两条记录，
      // 谁也不能被解码成对方，否则两个文件会撞成同一个身份。
      expect(ObsidianRelativePath('100%完成.md').value, '100%完成.md');
      expect(ObsidianRelativePath('a%20b.md').value, 'a%20b.md');
      expect(ObsidianRelativePath('a%2520b.md').value, 'a%2520b.md');
      expect(ObsidianRelativePath('空 格.md').value, '空 格.md');
      expect(ObsidianRelativePath('a%2.md').value, 'a%2.md');
      expect(
        ObsidianRelativePath('a%20b.md'),
        isNot(ObsidianRelativePath('a b.md')),
      );

      // 链接入口：按链接语义解码一次，`%2520` 解出 `%20` 但不会再解第二轮。
      expect(ObsidianRelativePath.fromLinkTarget('a%20b.md').value, 'a b.md');
      expect(
        ObsidianRelativePath.fromLinkTarget('a%2520b.md').value,
        'a%20b.md',
      );
      expect(
        ObsidianRelativePath.fromLinkTarget('100%完成.md').value,
        '100%完成.md',
      );
      // `%2F` 解码后是分隔符，会被当成目录边界，必须拒绝而不是静默改写。
      // 只对链接入口成立：磁盘上确实可以有名字里带 `%2F` 四个字符的文件。
      expect(ObsidianRelativePath.tryParseLinkTarget('a%2Fb.md'), isNull);
      expect(ObsidianRelativePath('a%2Fb.md').value, 'a%2Fb.md');
      // 不完整转义按原样保留，不抛异常（裸百分号不能拖垮整批扫描）。
      expect(ObsidianRelativePath.fromLinkTarget('a%2.md').value, 'a%2.md');
    });

    test('OC-04 大小写不折叠', () {
      final upper = ObsidianRelativePath('Note.md');
      final lower = ObsidianRelativePath('note.md');
      expect(upper == lower, isFalse);
      expect(upper.value, 'Note.md');
    });

    test('OC-05 相对解析以笔记所在目录为基准', () {
      final base = ObsidianRelativePath('笔记/子/a.md');
      expect(
        ObsidianRelativePath.resolveRelative(base, '../assets/x.png')?.value,
        '笔记/assets/x.png',
      );
      expect(
        ObsidianRelativePath.resolveRelative(base, 'img/x.png')?.value,
        '笔记/子/img/x.png',
      );
      // `../../` 从「笔记/子」出发正好回到 vault 根，仍然合法。
      expect(
        ObsidianRelativePath.resolveRelative(base, '../../根目录.png')?.value,
        '根目录.png',
      );
      // 再多一级就越根，必须拒绝。
      expect(
        ObsidianRelativePath.resolveRelative(base, '../../../越根.png'),
        isNull,
      );
    });

    test('OC-06 Wikilink 前导斜杠表示 vault 根', () {
      expect(
        ObsidianRelativePath.fromVaultLink('/图片/a.png')?.value,
        '图片/a.png',
      );
      expect(ObsidianRelativePath.fromVaultLink('图片/a.png')?.value, '图片/a.png');
      expect(ObsidianRelativePath.fromVaultLink('/'), isNull);
    });

    test('OC-07 文件名、目录、扩展名与主干', () {
      final path = ObsidianRelativePath('笔记/子目录/My Note.MD');
      expect(path.fileName, 'My Note.MD');
      expect(path.directory, '笔记/子目录');
      expect(path.extension, 'md');
      expect(path.stem, 'My Note');
      expect(path.isMarkdown, isTrue);
      expect(ObsidianRelativePath('根.md').directory, '');
    });
  });

  group('来源身份与记录身份', () {
    test('OC-08 来源 ID 不能为空或含分隔符', () {
      expect(
        () => ObsidianImportSource(sourceId: '  '),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => ObsidianImportSource(sourceId: 'a|b'),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => ObsidianImportSource(sourceId: 'a\nb'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('OC-09 显示名不参与身份，label 有兜底', () {
      final a = ObsidianImportSource(sourceId: 'vault-1', displayName: '我的库');
      final b = a.copyWith(displayName: '改了名');
      expect(a.sourceId, b.sourceId);
      expect(a == b, isFalse, reason: '显示名变化应体现为不同实例值');
      expect(b.label, '改了名');
      expect(ObsidianImportSource(sourceId: 'abcdef123456').label, 'abcdef12');
    });

    test('OC-10 记录身份键只由来源与路径决定', () {
      final identity = ObsidianNoteIdentity(
        sourceId: 'vault-1',
        relativePath: ObsidianRelativePath('笔记/a.md'),
      );
      expect(identity.sourceKey, 'vault-1|笔记/a.md');

      // 同一来源同一路径，换选项/换时间/换根目录都还是同一个身份。
      final sameIdentity = ObsidianNoteIdentity(
        sourceId: 'vault-1',
        relativePath: ObsidianRelativePath('笔记/a.md'),
      );
      expect(sameIdentity, identity);
      expect(sameIdentity.hashCode, identity.hashCode);

      // 换来源或换路径就是另一条记录。
      expect(
        ObsidianNoteIdentity(
          sourceId: 'vault-2',
          relativePath: ObsidianRelativePath('笔记/a.md'),
        ).sourceKey,
        isNot(identity.sourceKey),
      );
    });
  });

  group('快照与索引', () {
    ObsidianVaultSnapshot buildSnapshot({
      String sourceId = 'vault-1',
      String rootPath = 'C:/tmp/session-a',
      String fingerprint = 'fp-a',
    }) {
      return ObsidianVaultSnapshot(
        sourceId: sourceId,
        rootPath: rootPath,
        capturedAt: DateTime(2026, 12, 5, 10),
        files: [
          ObsidianVaultFile.infer(
            relativePath: ObsidianRelativePath('笔记/a.md'),
            fingerprint: fingerprint,
          ),
          ObsidianVaultFile.infer(
            relativePath: ObsidianRelativePath('笔记/子/b.md'),
            fingerprint: 'fp-b',
          ),
          ObsidianVaultFile.infer(
            relativePath: ObsidianRelativePath('图片/图 1.png'),
            fingerprint: 'fp-img',
          ),
          ObsidianVaultFile.infer(
            relativePath: ObsidianRelativePath('附件/文档.pdf'),
            fingerprint: 'fp-pdf',
          ),
        ],
      );
    }

    test('OC-11 按扩展名推断文件类型', () {
      expect(
        ObsidianVaultFile.kindForExtension('md'),
        ObsidianFileKind.markdown,
      );
      expect(
        ObsidianVaultFile.kindForExtension('markdown'),
        ObsidianFileKind.markdown,
      );
      expect(ObsidianVaultFile.kindForExtension('PNG'), ObsidianFileKind.image);
      expect(
        ObsidianVaultFile.kindForExtension('pdf'),
        ObsidianFileKind.attachment,
      );
      expect(
        ObsidianVaultFile.kindForExtension('canvas'),
        ObsidianFileKind.attachment,
      );
      expect(ObsidianVaultFile.kindForExtension('txt'), ObsidianFileKind.other);
    });

    test('OC-12 索引精确查找大小写敏感，主干查找可多候选', () {
      final snapshot = buildSnapshot();
      final index = ObsidianVaultIndex.fromSnapshot(snapshot);
      expect(index.exact('笔记/a.md')?.fingerprint, 'fp-a');
      expect(index.exact('笔记/A.md'), isNull);
      expect(index.byStem('a').length, 1);
      expect(index.byStem('A'), isEmpty);
      expect(index.byStemIgnoringCase('A').length, 1);
      expect(snapshot.markdownPaths, {'笔记/a.md', '笔记/子/b.md'});
    });

    test('OC-13 换根只换路径，文件与指纹不变', () {
      final snapshot = buildSnapshot();
      final rebound = snapshot.rebound(rootPath: 'C:/tmp/session-b');
      expect(rebound.rootPath, 'C:/tmp/session-b');
      expect(rebound.sourceId, snapshot.sourceId);
      expect(rebound.capturedAt, snapshot.capturedAt);
      expect(rebound.files, snapshot.files);
      expect(
        rebound.fileFor(ObsidianRelativePath('笔记/a.md'))?.fingerprint,
        'fp-a',
      );
    });
  });

  group('frontmatter 契约', () {
    test('OC-14 原始属性块一律原文保留', () {
      const absent = ObsidianFrontmatter.absent();
      expect(absent.present, isFalse);
      expect(absent.needsRawBlockInBody, isFalse);
      expect(absent.preservedBlock, isNull);

      // 已知属性也要保留原文：`aliases` 只是辅助信息，`created` 非法时更没有任何
      // 持久化出口，剥掉 YAML 就等于把这些信息丢了。
      final known = ObsidianFrontmatter(
        present: true,
        rawBlock: '---\ntags: [a]\n---',
        properties: const {
          'tags': ['a'],
        },
        tags: const ['a'],
      );
      expect(known.needsRawBlockInBody, isTrue);
      expect(known.preservedBlock, '---\ntags: [a]\n---');

      final unknown = ObsidianFrontmatter(
        present: true,
        rawBlock: '---\ncustom: 1\n---',
        properties: const {'custom': 1},
        unknownKeys: const ['custom'],
      );
      expect(unknown.needsRawBlockInBody, isTrue);
      expect(unknown.preservedBlock, '---\ncustom: 1\n---');

      final invalid = ObsidianFrontmatter(
        present: true,
        rawBlock: '---\n: : :\n---',
        isValid: false,
        error: 'bad yaml',
      );
      expect(invalid.needsRawBlockInBody, isTrue);
      expect(invalid.preservedBlock, isNotNull);
    });

    test('OC-15 时间字段名单顺序冻结且不含 mtime 冒充创建时间', () {
      expect(ObsidianFrontmatter.createdTimeKeys.first, 'created');
      expect(ObsidianFrontmatter.createdTimeKeys.contains('mtime'), isFalse);
      expect(ObsidianFrontmatter.updatedTimeKeys.contains('mtime'), isTrue);
      expect(ObsidianFrontmatter.tagKeys, containsAll(<String>['tags', 'tag']));
      expect(
        ObsidianFrontmatter.aliasKeys,
        containsAll(<String>['aliases', 'alias']),
      );
    });
  });

  group('草稿与计划', () {
    ObsidianNoteDraft buildDraft({
      String path = '笔记/a.md',
      String content = '正文',
      List<ObsidianLinkTarget> links = const [],
      String fingerprint = 'fp-a',
      DateTime? createdAt,
    }) {
      return ObsidianNoteDraft(
        identity: ObsidianNoteIdentity(
          sourceId: 'vault-1',
          relativePath: ObsidianRelativePath(path),
        ),
        title: 'a',
        content: content,
        rawMarkdown: content,
        frontmatter: const ObsidianFrontmatter.absent(),
        fileFingerprint: fingerprint,
        links: links,
        createdAt: createdAt,
      );
    }

    ObsidianLinkTarget media({
      ObsidianLinkResolution resolution = ObsidianLinkResolution.resolved,
      ObsidianLinkKind kind = ObsidianLinkKind.imageEmbed,
    }) {
      return ObsidianLinkTarget(
        kind: kind,
        span: const ObsidianSyntaxSpan(
          start: 0,
          end: 4,
          kind: ObsidianSpanKind.embed,
        ),
        rawText: '![[x]]',
        target: 'x.png',
        resolution: resolution,
        resolvedRelativePath: resolution == ObsidianLinkResolution.resolved
            ? ObsidianRelativePath('图片/x.png')
            : null,
      );
    }

    test('OC-16 纯图片记录也算可导入', () {
      final imageOnly = buildDraft(content: '', links: [media()]);
      expect(imageOnly.hasImportableContent, isTrue);
      expect(imageOnly.isImageOnly, isTrue);

      final unresolved = buildDraft(
        content: '',
        links: [media(resolution: ObsidianLinkResolution.missing)],
      );
      expect(unresolved.hasImportableContent, isFalse);
      expect(unresolved.unresolvedLinks.length, 1);
    });

    test('OC-17 文件名标题去重只看首个 H1 是否同名', () {
      final noHeading = ObsidianNoteDraft(
        identity: ObsidianNoteIdentity(
          sourceId: 'vault-1',
          relativePath: ObsidianRelativePath('a.md'),
        ),
        title: '会议记录',
        content: '正文',
        rawMarkdown: '正文',
        frontmatter: const ObsidianFrontmatter.absent(),
        fileFingerprint: 'fp',
      );
      expect(noHeading.needsTitleHeading, isTrue);

      final sameHeading = ObsidianNoteDraft(
        identity: noHeading.identity,
        title: '会议记录',
        content: '# 会议记录\n\n正文',
        rawMarkdown: '# 会议记录\n\n正文',
        frontmatter: const ObsidianFrontmatter.absent(),
        fileFingerprint: 'fp',
        leadingHeading: '会议记录',
      );
      expect(sameHeading.needsTitleHeading, isFalse);
    });

    test('OC-18 计划统计与只保留失败集合', () {
      final draftA = buildDraft(path: 'a.md');
      final draftB = buildDraft(path: 'b.md', content: '');
      final plan = ObsidianImportPlan(
        planId: 'plan-1',
        source: ObsidianImportSource(sourceId: 'vault-1', displayName: '库'),
        snapshotRoot: 'C:/tmp/session-a',
        drafts: [draftA, draftB],
        duplicates: [
          ObsidianDuplicateCandidate(
            sourceKey: draftB.sourceKey,
            existingNoteId: 'local_obs_1',
            kind: ObsidianDuplicateKind.exact,
          ),
        ],
      );
      expect(plan.noteCount, 2);
      expect(plan.pendingNoteCount, 1);
      expect(plan.pendingDrafts.single.sourceKey, draftA.sourceKey);
      expect(plan.draftFor(draftA.sourceKey), draftA);
      expect(plan.draftFor('nope'), isNull);

      final restricted = plan.restrictTo({draftB.sourceKey});
      expect(restricted.drafts.single.sourceKey, draftB.sourceKey);
      expect(restricted.duplicates.single.sourceKey, draftB.sourceKey);
      expect(restricted.planId, plan.planId);
      expect(restricted.source, plan.source);

      expect(plan.restrictTo(null), same(plan));
    });

    test('OC-19 换根后身份、指纹与诊断全部保持', () {
      final draft = buildDraft();
      final plan = ObsidianImportPlan(
        planId: 'plan-1',
        source: ObsidianImportSource(sourceId: 'vault-1'),
        snapshotRoot: 'C:/tmp/session-a',
        drafts: [draft],
        diagnostics: [
          ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.timeMissing,
            message: '没有时间',
            sourceKey: draft.sourceKey,
          ),
        ],
      );
      final rebound = plan.rebound(snapshotRoot: 'C:/tmp/session-b');
      expect(rebound.snapshotRoot, 'C:/tmp/session-b');
      expect(rebound.drafts.single.sourceKey, draft.sourceKey);
      expect(rebound.drafts.single.fileFingerprint, draft.fileFingerprint);
      expect(rebound.diagnostics.length, 1);
      expect(rebound.planId, plan.planId);
    });
  });

  group('rebindPlan 换根与重试范围', () {
    ObsidianVaultSnapshot snapshot({
      String sourceId = 'vault-1',
      String rootPath = 'C:/tmp/session-b',
      Map<String, String> fingerprints = const {'a.md': 'fp-a', 'b.md': 'fp-b'},
    }) {
      return ObsidianVaultSnapshot(
        sourceId: sourceId,
        rootPath: rootPath,
        capturedAt: DateTime(2026, 12, 5, 11),
        files: [
          for (final entry in fingerprints.entries)
            ObsidianVaultFile.infer(
              relativePath: ObsidianRelativePath(entry.key),
              fingerprint: entry.value,
            ),
        ],
      );
    }

    ObsidianImportPlan planWith(
      List<String> paths, {
      String sourceId = 'vault-1',
    }) {
      return ObsidianImportPlan(
        planId: 'plan-1',
        source: ObsidianImportSource(sourceId: sourceId),
        snapshotRoot: 'C:/tmp/session-a',
        drafts: [
          for (final path in paths)
            ObsidianNoteDraft(
              identity: ObsidianNoteIdentity(
                sourceId: sourceId,
                relativePath: ObsidianRelativePath(path),
              ),
              title: path,
              content: '正文 $path',
              rawMarkdown: '正文 $path',
              frontmatter: const ObsidianFrontmatter.absent(),
              fileFingerprint: 'fp-${path.split('.').first}',
            ),
        ],
      );
    }

    test('OC-20 指纹一致时换根成功，身份不变', () {
      final plan = planWith(['a.md', 'b.md']);
      final result = rebindPlan(plan: plan, snapshot: snapshot());
      expect(result.requiresPreview, isEmpty);
      expect(result.plan.snapshotRoot, 'C:/tmp/session-b');
      expect(
        result.plan.drafts.map((draft) => draft.sourceKey),
        plan.drafts.map((draft) => draft.sourceKey),
      );
      expect(
        result.plan.drafts.map((draft) => draft.relativePath.value),
        ['a.md', 'b.md'],
      );
    });

    test('OC-21 指纹变了或文件消失的记录进入重新预览，不进入重试', () {
      final plan = planWith(['a.md', 'b.md']);
      final result = rebindPlan(
        plan: plan,
        snapshot: snapshot(fingerprints: {'a.md': 'fp-changed'}),
      );
      expect(result.requiresPreview, ['vault-1|a.md', 'vault-1|b.md']);
      expect(result.plan.drafts, isEmpty);
    });

    test('OC-22 换来源必须重新 prepare', () {
      final plan = planWith(['a.md']);
      expect(
        () => rebindPlan(plan: plan, snapshot: snapshot(sourceId: 'vault-2')),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('OC-23 重试范围按 key 传递，不随顺序或数量漂移', () {
      final plan = planWith(['a.md', 'b.md']);
      final rebound = rebindPlan(plan: plan, snapshot: snapshot()).plan;
      final retry = rebound.restrictTo({'vault-1|b.md'});
      expect(retry.drafts.single.sourceKey, 'vault-1|b.md');
      expect(retry.snapshotRoot, 'C:/tmp/session-b');
    });
  });

  group('补图重试流程', () {
    ObsidianImportSource source() => ObsidianImportSource(sourceId: 'vault-1');

    ObsidianVaultSnapshot snap({
      String rootPath = 'C:/tmp/session-b',
      List<String> paths = const <String>['notes/source.md', 'a.md'],
    }) {
      return ObsidianVaultSnapshot(
        sourceId: 'vault-1',
        rootPath: rootPath,
        capturedAt: DateTime(2026, 12, 5, 12),
        files: [
          for (final path in paths)
            ObsidianVaultFile.infer(
              relativePath: ObsidianRelativePath(path),
              fingerprint: 'fp-$path',
            ),
        ],
      );
    }

    ObsidianImportPlan planWith(List<String> paths) {
      return ObsidianImportPlan(
        planId: 'plan-1',
        source: source(),
        snapshotRoot: 'C:/tmp/session-a',
        drafts: [
          for (final path in paths)
            ObsidianNoteDraft(
              identity: ObsidianNoteIdentity(
                sourceId: 'vault-1',
                relativePath: ObsidianRelativePath(path),
              ),
              title: path,
              content: '正文 $path',
              rawMarkdown: '正文 $path',
              frontmatter: const ObsidianFrontmatter.absent(),
              fileFingerprint: 'fp-$path',
            ),
        ],
      );
    }

    test('OC-30 指纹变了的 key 不进入重试集合', () {
      final plan = planWith(['a.md', 'b.md']);
      // b.md 的指纹在新快照里变了。
      final rebound = rebindPlan(
        plan: plan,
        snapshot: ObsidianVaultSnapshot(
          sourceId: 'vault-1',
          rootPath: 'C:/tmp/session-b',
          capturedAt: DateTime(2026, 12, 5, 12),
          files: [
            ObsidianVaultFile.infer(
              relativePath: ObsidianRelativePath('a.md'),
              fingerprint: 'fp-a.md',
            ),
            ObsidianVaultFile.infer(
              relativePath: ObsidianRelativePath('b.md'),
              fingerprint: 'fp-changed',
            ),
          ],
        ),
      );

      expect(rebound.requiresPreview, ['vault-1|b.md']);
      final retryKeys = retrySourceKeysAfterRebind(
        plan: plan,
        rebind: rebound,
        failedSourceKeys: ['vault-1|a.md', 'vault-1|b.md'],
      );
      // b.md 要先回预览，不能混进重试，否则会拿旧指纹提交。
      expect(retryKeys, {'vault-1|a.md'});
    });

    test('OC-32 重试范围不含已成功的记录', () {
      final plan = planWith(['a.md', 'b.md', 'c.md']);
      // 三份源文指纹都没变，换根后都能重试；只有 b 上次失败了。
      final unchanged = ObsidianVaultSnapshot(
        sourceId: 'vault-1',
        rootPath: 'C:/tmp/session-b',
        capturedAt: DateTime(2026, 12, 5, 12),
        files: [
          for (final name in const <String>['a', 'b', 'c'])
            ObsidianVaultFile.infer(
              relativePath: ObsidianRelativePath('$name.md'),
              fingerprint: 'fp-$name.md',
            ),
        ],
      );
      final rebound = rebindPlan(plan: plan, snapshot: unchanged).plan;
      final retryKeys = retrySourceKeysAfterRebind(
        plan: plan,
        rebind: ObsidianRebindResult(plan: rebound),
        failedSourceKeys: ['vault-1|b.md'],
      );
      expect(retryKeys, {'vault-1|b.md'});
      expect(retryKeys, isNot(contains('vault-1|a.md')));
      expect(retryKeys, isNot(contains('vault-1|c.md')));
    });

    test('OC-33 换根结果与计划不匹配时拒绝计算重试集合', () {
      final plan = planWith(['a.md']);
      final other = ObsidianImportPlan(
        planId: 'plan-2',
        source: source(),
        snapshotRoot: 'C:/tmp/session-b',
        drafts: plan.drafts,
      );
      expect(
        () => retrySourceKeysAfterRebind(
          plan: plan,
          rebind: ObsidianRebindResult(plan: other),
          failedSourceKeys: ['vault-1|a.md'],
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
    test('OC-34 onlySourceKeys 为 null 表示整份范围', () async {
      final service = _FakeService();
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: source(),
          snapshot: snap(),
        ),
      );

      expect(service.prepareRequests.single.onlySourceKeys, isNull);
      expect(
        plan.drafts.map((draft) => draft.sourceKey),
        ['vault-1|a.md', 'vault-1|b.md'],
      );
    });

    test('OC-35 onlySourceKeys 为空集合表示零范围，不得扩成全库', () async {
      final service = _FakeService();
      // 重试集合算出来是空的时候（例如失败记录全部指纹变了、只能回预览），
      // 必须一份都不解析。把它当成「没限制」会让下游重新提交已成功的记录。
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: source(),
          snapshot: snap(),
          onlySourceKeys: const <String>{},
        ),
      );

      expect(service.prepareRequests.single.onlySourceKeys, isEmpty);
      expect(plan.drafts, isEmpty);
    });

    test('OC-36 没有失败记录时重试集合为空，不得退化成整份范围', () async {
      final plan = planWith(['a.md', 'b.md']);
      final rebind = rebindPlan(plan: plan, snapshot: snap());

      // 上一次全部成功：失败集合为空，重试集合也必须是空。
      final retry = retrySourceKeysAfterRebind(
        plan: plan,
        rebind: rebind,
        failedSourceKeys: const <String>[],
      );
      expect(retry, isEmpty);

      // 空集合交给 prepare 就是零范围，计划里一条草稿都不该有。
      final service = _FakeService();
      final retried = await service.prepare(
        ObsidianPrepareRequest(
          source: source(),
          snapshot: snap(),
          onlySourceKeys: retry,
        ),
      );
      expect(service.prepareRequests.single.onlySourceKeys, isEmpty);
      expect(retried.drafts, isEmpty);
    });
  });

  group('提交摘要', () {
    test('OC-24 失败范围只来自 failedSourceKeys', () {
      final summary = ObsidianImportSummary(
        outcome: ObsidianImportOutcome.partial,
        importedNotes: 2,
        failedNotes: 1,
        failedSourceKeys: ['vault-1|缺图.md'],
        diagnostics: [
          const ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.imageMissing,
            message: '图片缺失',
            sourceKey: 'vault-1|缺图.md',
          ),
        ],
      );
      expect(summary.failedSourceKeys, ['vault-1|缺图.md']);
      expect(summary.failedSourceKeySet, {'vault-1|缺图.md'});
      expect(summary.hasFailures, isTrue);
      expect(summary.hasNoChanges, isFalse);

      // 只有诊断、没有失败 key 时不能算失败。
      final noFailure = ObsidianImportSummary(
        outcome: ObsidianImportOutcome.completed,
        importedNotes: 1,
        diagnostics: [
          const ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.timeMissing,
            message: '用了导入时间',
          ),
        ],
      );
      expect(noFailure.hasFailures, isFalse);
      expect(noFailure.failedSourceKeys, isEmpty);
    });

    test('OC-25 需要重新预览的集合与失败集合分开', () {
      final summary = ObsidianImportSummary(
        outcome: ObsidianImportOutcome.partial,
        importedNotes: 1,
        failedNotes: 1,
        failedSourceKeys: ['vault-1|a.md'],
        requiresPreviewSourceKeys: ['vault-1|b.md'],
      );
      expect(summary.failedSourceKeySet, {'vault-1|a.md'});
      expect(summary.requiresPreviewSourceKeySet, {'vault-1|b.md'});
      expect(
        summary.failedSourceKeySet
            .intersection(summary.requiresPreviewSourceKeySet),
        isEmpty,
      );
    });

    test('OC-26 全部失败与零新增的口径', () {
      final failed = ObsidianImportSummary.failed(
        failedSourceKeys: ['vault-1|a.md', 'vault-1|b.md'],
      );
      expect(failed.outcome, ObsidianImportOutcome.failed);
      expect(failed.failedNotes, 2);
      expect(failed.hasNoChanges, isFalse);

      final allDuplicates = ObsidianImportSummary(
        outcome: ObsidianImportOutcome.allDuplicates,
        skippedDuplicates: 3,
      );
      expect(allDuplicates.hasNoChanges, isTrue);
      expect(allDuplicates.hasFailures, isFalse);
    });

    test('OC-27 摘要相等性覆盖失败 key 与诊断', () {
      ObsidianImportSummary build(List<String> keys) => ObsidianImportSummary(
            outcome: ObsidianImportOutcome.partial,
            failedSourceKeys: keys,
          );
      expect(build(['a']), build(['a']));
      expect(build(['a']) == build(['b']), isFalse);
      expect(build(['a']).hashCode, build(['a']).hashCode);
    });
  });

  group('服务接口可假实现', () {
    test('OC-28 假解析器与假服务能独立编译运行', () async {
      final parser = _FakeParser();
      final index = ObsidianVaultIndex(const <ObsidianVaultFile>[]);
      final result = parser.parse(
        ObsidianParseRequest(
          markdown: '# 标题',
          identity: ObsidianNoteIdentity(
            sourceId: 'vault-1',
            relativePath: ObsidianRelativePath('a.md'),
          ),
          fileFingerprint: 'fp',
          index: index,
        ),
      );
      expect(result.isImportable, isTrue);
      expect(result.draft?.title, 'a');

      final service = _FakeService();
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: ObsidianImportSource(sourceId: 'vault-1'),
          snapshot: ObsidianVaultSnapshot(
            sourceId: 'vault-1',
            rootPath: 'C:/tmp/session',
            files: const <ObsidianVaultFile>[],
            capturedAt: DateTime(2026, 12, 5),
          ),
        ),
      );
      expect(plan.planId, 'fake-plan');

      final summary = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(summary.failedSourceKeys, ['vault-1|a.md', 'vault-1|b.md']);
    });
  });
}

class _FakeParser implements ObsidianMarkdownParser {
  @override
  ObsidianParseResult parse(ObsidianParseRequest request) {
    return ObsidianParseResult(
      draft: ObsidianNoteDraft(
        identity: request.identity,
        title: request.identity.relativePath.stem,
        content: request.markdown,
        rawMarkdown: request.markdown,
        frontmatter: const ObsidianFrontmatter.absent(),
        fileFingerprint: request.fileFingerprint,
      ),
    );
  }
}

class _FakeService implements ObsidianImportService {
  /// 记录每次 prepare 的入参：重试流程是否真的重新解析，靠这里断言。
  final List<ObsidianPrepareRequest> prepareRequests =
      <ObsidianPrepareRequest>[];

  final List<ObsidianCommitRequest> commitRequests = <ObsidianCommitRequest>[];

  @override
  Future<ObsidianImportPlan> prepare(ObsidianPrepareRequest request) async {
    prepareRequests.add(request);
    final only = request.onlySourceKeys;
    // 范围契约：null 是整份范围，空集合是零范围。
    // 下游照抄这里时不能把空集合当成「没限制」，否则重试会把已经提交成功的
    // 记录再提交一遍。
    final paths = only == null
        ? const <String>['a.md', 'b.md']
        : [
            for (final key in only)
              if (key.contains('|'))
                key.substring(key.indexOf('|') + 1)
              else
                key,
          ];
    return ObsidianImportPlan(
      planId: 'fake-plan',
      source: request.source,
      snapshotRoot: request.snapshot.rootPath,
      drafts: [
        for (final path in paths)
          ObsidianNoteDraft(
            identity: ObsidianNoteIdentity(
              sourceId: request.source.sourceId,
              relativePath: ObsidianRelativePath(path),
            ),
            title: path,
            content: '正文',
            rawMarkdown: '正文',
            frontmatter: const ObsidianFrontmatter.absent(),
            fileFingerprint: 'fp-$path',
          ),
      ],
    );
  }

  @override
  Future<ObsidianImportSummary> commit(ObsidianCommitRequest request) async {
    commitRequests.add(request);
    return ObsidianImportSummary.failed(
      failedSourceKeys: [
        for (final draft in request.plan.drafts) draft.sourceKey,
      ],
    );
  }
}
