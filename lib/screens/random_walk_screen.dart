import 'dart:math';

import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/services/random_walk_index.dart';
import 'package:inkpaper/widgets/random_walk_canvas.dart';
import 'package:inkpaper/widgets/random_walk_recap.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

typedef _WalkStep = ({Note note, WalkConnection? via});

class RandomWalkScreen extends StatefulWidget {
  const RandomWalkScreen({super.key, this.embedded = false});

  /// 桌面内嵌工作区模式：不渲染移动端 AppBar，仅在内容顶部保留轻量工具行。
  final bool embedded;

  @override
  State<RandomWalkScreen> createState() => _RandomWalkScreenState();
}

class _RandomWalkScreenState extends State<RandomWalkScreen> {
  final _random = Random();
  final _invalid = <String>{};
  final _path = <_WalkStep>[];
  List<WalkConnection> _choices = const [];
  final Map<String, Note> _prefetchedChoiceNotes = <String, Note>{};
  List<WalkNote> _graphNotes = const [];
  List<WalkConnection> _graphEdges = const [];
  List<String> _graphPath = const [];
  RandomWalkIndex? _index;
  var _loading = true;
  var _starting = false;
  var _busy = false;
  var _failed = false;

  void _rebuildGraphSnapshot() {
    final index = _index;
    if (index == null) {
      _graphNotes = const [];
      _graphEdges = const [];
      _graphPath = const [];
      return;
    }
    _graphNotes = <WalkNote>[
      for (final step in _path)
        if (index.note(step.note.id) case final n?) n,
      for (final choice in _choices)
        if (index.note(choice.$2) case final n?) n,
    ];
    _graphEdges = <WalkConnection>[
      for (final step in _path)
        if (step.via case final edge?) edge,
      ..._choices,
    ];
    _graphPath = <String>[for (final step in _path) step.note.id];
  }

  AppProvider get _provider => context.read<AppProvider>();

  AppLocalizationsSimple get _l10n =>
      AppLocalizationsSimple.of(context) ??
      AppLocalizationsSimple(Localizations.localeOf(context));

  Set<String> get _pathIds => {for (final step in _path) step.note.id};

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    if (_starting) {
      return;
    }
    _starting = true;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final index = await _provider.loadNoteDiscoveryIndex();
      if (!mounted) {
        return;
      }
      _index = index;
      final seed = await _randomNote();
      if (!mounted) {
        return;
      }
      final choices = seed == null
          ? <WalkConnection>[]
          : await _related(seed.id, {seed.id});
      if (!mounted) {
        return;
      }
      setState(() {
        if (seed != null) {
          _path.add((note: seed, via: null));
        }
        _choices = choices;
        _rebuildGraphSnapshot();
        _loading = false;
      });
    } on Object catch (error) {
      debugPrint('RandomWalk: $error');
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    } finally {
      _starting = false;
    }
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await action();
    } on Object catch (error) {
      debugPrint('RandomWalk: $error');
      if (mounted) {
        _message(_l10n.randomWalkError);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<List<WalkConnection>> _related(String id, Set<String> path) async {
    final choices =
        _index!.related(id, shown: path, excluded: {...path, ..._invalid});
    final provider = _provider;
    final notes = await Future.wait(
      choices.map((edge) => provider.loadRandomWalkNote(edge.$2)),
    );
    final available = <WalkConnection>[];
    _prefetchedChoiceNotes.clear();
    for (var i = 0; i < choices.length; i++) {
      final note = notes[i];
      if (note == null) {
        _invalid.add(choices[i].$2);
      } else {
        _prefetchedChoiceNotes[choices[i].$2] = note;
        available.add(choices[i]);
      }
    }
    return available;
  }

  Future<Note?> _randomNote() async {
    final excluded = {..._pathIds, ..._invalid};
    final ids = _index!.ids.where((id) => !excluded.contains(id)).toList()
      ..shuffle(_random);
    final provider = _provider;
    for (final id in ids) {
      final note = await provider.loadRandomWalkNote(id);
      if (note != null || !mounted) {
        return note;
      }
      _invalid.add(id);
    }
    return null;
  }

  Future<void> _advance(Note note, WalkConnection? via) async {
    final choices = await _related(note.id, {..._pathIds, note.id});
    if (mounted) {
      setState(() {
        _path.add((note: note, via: via));
        _choices = choices;
        _rebuildGraphSnapshot();
      });
    }
  }

  void _select(String id) {
    if (_path.length > 1 && id == _path[_path.length - 2].note.id) {
      _back();
      return;
    }
    final edge = _choices.where((edge) => edge.$2 == id).firstOrNull;
    if (edge == null) {
      return;
    }
    _perform(() async {
      final note =
          _prefetchedChoiceNotes[id] ?? await _provider.loadRandomWalkNote(id);
      if (!mounted) {
        return;
      }
      if (note == null) {
        _invalid.add(id);
        setState(() {
          _choices = _choices.where((edge) => edge.$2 != id).toList();
          _rebuildGraphSnapshot();
        });
        _message(_l10n.randomWalkMissing);
        return;
      }
      await _advance(note, edge);
    });
  }

  void _back() {
    _perform(() async {
      for (var i = _path.length - 2; i >= 0; i--) {
        final step = _path[i];
        final note = await _provider.loadRandomWalkNote(step.note.id);
        if (!mounted) {
          return;
        }
        if (note == null) {
          _invalid.add(step.note.id);
          continue;
        }
        final ancestors = _path.take(i + 1).map((step) => step.note.id).toSet();
        final choices = await _related(note.id, ancestors);
        if (mounted) {
          setState(() {
            _path
              ..removeRange(i, _path.length)
              ..add((note: note, via: step.via));
            _choices = choices;
            _rebuildGraphSnapshot();
          });
        }
        return;
      }
      if (mounted) {
        setState(() {
          final current = _path.last.note;
          _path
            ..clear()
            ..add((note: current, via: null));
          _rebuildGraphSnapshot();
        });
        _message(_l10n.randomWalkMissing);
      }
    });
  }

  void _jump() {
    _perform(() async {
      final note = await _randomNote();
      if (note == null || !mounted) {
        return;
      }
      final previous = _path.lastOrNull?.note.id;
      await _advance(
        note,
        previous == null ? null : (previous, note.id, WalkRelation.jump, ''),
      );
    });
  }

  Future<void> _showRecap({bool closing = false}) async {
    if (_path.isEmpty || (closing && _path.length == 1)) {
      if (!widget.embedded) {
        await Navigator.of(context).maybePop();
      }
      return;
    }
    final notes = _path.map((step) => step.note).toList();
    final exit = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => RandomWalkRecapSheet(notes: notes),
    );
    if (mounted && (exit ?? false) && !widget.embedded) {
      Navigator.of(context).pop();
    }
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = _l10n;
    final theme = Theme.of(context);
    final pathIds = _pathIds;
    final canJump = _index?.ids
            .any((id) => !pathIds.contains(id) && !_invalid.contains(id)) ??
        false;
    final focus = _path.lastOrNull?.note;
    final paper = widget.embedded
        ? (DesktopTokens.isLiquidGlass(context)
            ? Colors.transparent
            : DesktopTokens.paperSurface(context))
        : RandomWalkCanvas.paperColor(theme);
    final walkBody = SafeArea(
      child: switch ((focus, _loading, _failed)) {
        (_, true, _) => Center(
            child: CircularProgressIndicator(
              color: widget.embedded ? DesktopTokens.accent(context) : null,
            ),
          ),
        (_, _, true) => Center(
            child: TextButton.icon(
              onPressed: _start,
              icon: widget.embedded
                  ? SettingsIcon(
                      SettingsGlyph.refresh,
                      size: 16,
                      color: DesktopTokens.accent(context),
                    )
                  : const Icon(Icons.refresh),
              label: Text(
                l10n.randomWalkError,
                style: widget.embedded
                    ? DesktopText.body(context).copyWith(
                        color: DesktopTokens.inkSecondary(context),
                      )
                    : null,
              ),
            ),
          ),
        (final note?, _, _) => RandomWalkCanvas(
            notes: _graphNotes,
            edges: _graphEdges,
            path: _graphPath,
            current: note,
            onSelect: _select,
            action: TextButton.icon(
              onPressed: _busy ? null : _showRecap,
              icon: widget.embedded
                  ? SettingsIcon(
                      SettingsGlyph.book,
                      size: 16,
                      color: DesktopTokens.accent(context),
                    )
                  : const Icon(Icons.summarize_outlined, size: 19),
              label: Text(
                l10n.randomWalkRecap,
                style: widget.embedded
                    ? DesktopText.body(context).copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: DesktopTokens.accent(context),
                      )
                    : null,
              ),
            ),
            status: _busy
                ? SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: widget.embedded
                          ? DesktopTokens.accent(context)
                          : null,
                    ),
                  )
                : _choices.isEmpty
                    ? Text(
                        l10n.randomWalkEnd,
                        style: widget.embedded
                            ? DesktopText.meta(context).copyWith(
                                color: DesktopTokens.inkTertiary(context),
                              )
                            : null,
                      )
                    : null,
          ),
        _ => Center(
            child: Text(
              l10n.randomWalkEmpty,
              style: widget.embedded
                  ? DesktopText.meta(context).copyWith(
                      color: DesktopTokens.inkSecondary(context),
                    )
                  : null,
            ),
          ),
      },
    );
    return Scaffold(
      backgroundColor: paper,
      appBar: widget.embedded
          ? null
          : AppBar(
              backgroundColor: paper,
              scrolledUnderElevation: 0,
              centerTitle: true,
              title: Text(
                l10n.randomWalk,
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              leading: AppBarNavButton.close(
                context,
                tooltip: l10n.close,
                onPressed: () => _showRecap(closing: true),
              ),
              actions: [
                IconButton(
                  tooltip: l10n.randomWalkBack,
                  onPressed: _busy || _path.length < 2 ? null : _back,
                  icon: const Icon(Icons.undo_rounded),
                ),
                IconButton(
                  tooltip: l10n.randomWalkJump,
                  onPressed:
                      _busy || _loading || _failed || !canJump ? null : _jump,
                  icon: const Icon(Icons.shuffle_rounded),
                ),
              ],
            ),
      body: widget.embedded
          ? Builder(
              builder: (context) {
                final isGlass = DesktopTokens.isLiquidGlass(context);
                final toolbarActions = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DesktopPaperIconButton(
                      tooltip: l10n.randomWalkBack,
                      glyph: SettingsGlyph.chevronLeft,
                      size: 30,
                      iconSize: 16,
                      onTap: _busy || _path.length < 2 ? null : _back,
                    ),
                    const SizedBox(width: 4),
                    DesktopPaperIconButton(
                      tooltip: l10n.randomWalkJump,
                      glyph: SettingsGlyph.shuffle,
                      size: 30,
                      iconSize: 16,
                      onTap: _busy || _loading || _failed || !canJump
                          ? null
                          : _jump,
                    ),
                  ],
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: isGlass
                            ? Colors.transparent
                            : DesktopTokens.paperSurface(context),
                        border: Border(
                          bottom: BorderSide(
                            color: DesktopTokens.hairline(context),
                          ),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (isGlass)
                            LiquidGlassRefractionPill(
                              borderRadius: 999,
                              enableStretch: false,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 2,
                                ),
                                child: toolbarActions,
                              ),
                            )
                          else
                            toolbarActions,
                        ],
                      ),
                    ),
                    Expanded(child: walkBody),
                  ],
                );
              },
            )
          : walkBody,
    );
  }
}
