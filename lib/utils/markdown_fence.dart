/// Tracks fenced code while processing Markdown source one line at a time.
class MarkdownFence {
  static final _marker = RegExp(r'^[ \t]*(`{3,}|~{3,})(.*)$');

  String? _opening;

  /// 当前是否正处于未闭合围栏代码块内。
  bool get isOpen => _opening != null;

  bool consume(String line) {
    final opening = _opening;
    final match = _marker.firstMatch(line);
    if (opening != null) {
      final marker = match?[1];
      if (marker != null &&
          marker.startsWith(opening) &&
          match![2]!.trim().isEmpty) {
        _opening = null;
      }
      return true;
    }
    if (match == null) {
      return false;
    }
    _opening = match[1];
    return true;
  }
}
