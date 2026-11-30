import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// The branch that is checked out in a directory, which it follows as git
/// changes it, here or anywhere else.
class GitBranch extends ChangeNotifier {
  /// Follows the branch of the repository that [dir] is in. [name] is null
  /// until it has been read, and stays null when [dir] is in no repository.
  GitBranch(this.dir) {
    _start();
  }

  final String dir;
  StreamSubscription<FileSystemEvent>? _watch;
  Timer? _readTimer;
  bool _disposed = false;

  /// The name of the branch, or of the commit, in short, when no branch is
  /// checked out.
  String? get name => _name;
  String? _name;

  /// Whether a commit is checked out that is no branch's.
  bool get detached => _detached;
  bool _detached = false;

  Future<ProcessResult> _git(List<String> arguments) =>
      Process.run('git', arguments, workingDirectory: dir);

  /// What git printed, without the space around it, or null when git failed
  /// or could not be run.
  Future<String?> _ask(List<String> arguments) async {
    try {
      final result = await _git(arguments);
      return result.exitCode == 0 ? '${result.stdout}'.trim() : null;
    } on ProcessException {
      return null;
    }
  }

  Future<void> _start() async {
    await _read();
    // In a worktree, this is a directory of the worktree's own.
    final gitDir = await _ask(['rev-parse', '--absolute-git-dir']);
    if (_disposed || gitDir == null) return;
    // HEAD says what is checked out. Git writes another file and gives it
    // that name, so it is the directory that is watched.
    try {
      _watch = Directory(gitDir).watch().listen((event) {
        final changed = event is FileSystemMoveEvent
            ? event.destination ?? event.path
            : event.path;
        if (!changed.endsWith('/HEAD')) return;
        _readTimer ??= Timer(const Duration(milliseconds: 100), () {
          _readTimer = null;
          _read();
        });
      }, onError: (_) {});
    } on FileSystemException {
      // The branch is then read when it is changed from here only.
    }
  }

  Future<void> _read() async {
    var name = await _ask(['symbolic-ref', '--short', '-q', 'HEAD']);
    final detached = name == null;
    name ??= await _ask(['rev-parse', '--short', 'HEAD']);
    if (_disposed || (name == _name && detached == _detached)) return;
    _name = name;
    _detached = detached && name != null;
    notifyListeners();
  }

  /// The branches of the repository, by name.
  Future<List<String>> branches() async {
    final listed = await _ask(['branch', '--format=%(refname:short)']);
    return [
      for (final line in (listed ?? '').split('\n'))
        // A commit that is checked out by itself is listed in brackets.
        if (line.isNotEmpty && !line.startsWith('(')) line,
    ];
  }

  /// Checks out [branch]. Returns what git said when it would not, as when
  /// files that are changed would be written over, and null when it did.
  Future<String?> switchTo(String branch) async {
    try {
      final result = await _git(['switch', branch]);
      await _read();
      if (result.exitCode == 0) return null;
      final said = '${result.stderr}'.trim();
      return said.isEmpty ? 'git switch failed' : said;
    } on ProcessException catch (error) {
      return 'git could not be run: ${error.message}';
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _watch?.cancel();
    _readTimer?.cancel();
    super.dispose();
  }
}
