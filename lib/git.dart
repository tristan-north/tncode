import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'one_at_a_time.dart';

/// What git printed when it was run in [dir], without the space around it,
/// or null when git failed or could not be run.
Future<String?> _ask(String dir, List<String> arguments) async {
  try {
    final result = await Process.run('git', arguments, workingDirectory: dir);
    return result.exitCode == 0 ? '${result.stdout}'.trim() : null;
  } on ProcessException {
    return null;
  }
}

/// What is checked out in a directory: the branch, and how many of the
/// files are changed, which it follows as git and the files change, here or
/// anywhere else.
class Checkout extends ChangeNotifier {
  /// Follows the repository that [dir] is in. [name] is null until it has
  /// been read, and stays null when [dir] is in no repository.
  Checkout(this.dir) {
    _started = _start();
  }

  final String dir;
  late final Future<void> _started;
  StreamSubscription<FileSystemEvent>? _watch;
  TreeWatcher? _tree;
  Timer? _readTimer;
  Timer? _countTimer;
  late final _count = OneAtATime(_countNow, again: _countSoon);
  Duration _countTook = Duration.zero;
  bool _disposed = false;

  /// The name of the branch, or of the commit, in short, when no branch is
  /// checked out.
  String? get name => _name;
  String? _name;

  /// Whether a commit is checked out that is no branch's.
  bool get detached => _detached;
  bool _detached = false;

  /// How many files differ from what is committed, those that git does not
  /// know yet among them, or null when they have not been counted or cannot
  /// be.
  int? get changed => _changed;
  int? _changed;

  /// Whether a directory of the project could not be watched, as when the
  /// system has no more watches to give. [changed] can then be out of date.
  bool get unwatched => _tree?.unwatched ?? false;

  /// The watch on the files of the project, once there is one.
  @visibleForTesting
  TreeWatcher? get tree => _tree;

  /// Completes when all is read, watched and counted that was to be when
  /// it was asked for.
  @visibleForTesting
  Future<void> get settled async {
    await _started;
    await _tree?.settled;
    while (_countTimer != null || _count.running) {
      await (_count.running ? _count.done : _count());
    }
  }

  Future<void> _start() async {
    await _read();
    if (_disposed) return;
    _count();
    // In a worktree, this is a directory of the worktree's own.
    final gitDir = await _ask(dir, ['rev-parse', '--absolute-git-dir']);
    if (_disposed || gitDir == null) return;
    // HEAD says what is checked out, and the index is written by a commit
    // and by what is added to one. Git writes another file and gives it
    // that name, so it is the directory that is watched.
    try {
      _watch = Directory(gitDir).watch().listen((event) {
        final changed = event is FileSystemMoveEvent
            ? event.destination ?? event.path
            : event.path;
        final head = changed.endsWith('/HEAD');
        if (!head && !changed.endsWith('/index')) return;
        if (head) {
          _readTimer ??= Timer(const Duration(milliseconds: 100), () {
            _readTimer = null;
            _read();
          });
        }
        _countSoon();
      }, onError: (_) {});
    } on FileSystemException {
      // The branch is then read when it is changed from here only.
    }
    _tree = TreeWatcher(
      dir,
      onChange: _countSoon,
      onUnwatched: notifyListeners,
    );
  }

  /// Counts the files in a moment, once for all that changes until then. In
  /// a repository that is slow to look through, the moment is ten times as
  /// long as the last count took, so that counting is a small part of the
  /// work that is done.
  void _countSoon() {
    if (_disposed) return;
    const wait = Duration(milliseconds: 100);
    final took = _countTook * 10;
    _countTimer ??= Timer(took > wait ? took : wait, () {
      _countTimer = null;
      _count();
    });
  }

  Future<void> _read() async {
    var name = await _ask(dir, ['symbolic-ref', '--short', '-q', 'HEAD']);
    final detached = name == null;
    name ??= await _ask(dir, ['rev-parse', '--short', 'HEAD']);
    if (_disposed || (name == _name && detached == _detached)) return;
    _name = name;
    _detached = detached && name != null;
    notifyListeners();
  }

  /// Counts the files that are changed.
  Future<void> _countNow() async {
    _countTimer?.cancel();
    _countTimer = null;
    final watch = Stopwatch()..start();
    // Without the locks, git leaves the index as it is, so a count is never
    // in the way of a git that is run by someone else, and does not make
    // the change to the index that would have it counted again.
    final listed = await _ask(dir, [
      '--no-optional-locks',
      'status',
      '--porcelain',
    ]);
    _countTook = watch.elapsed;
    if (_disposed) return;
    final changed = listed == null
        ? null
        : listed.isEmpty
        ? 0
        : listed.split('\n').length;
    if (changed != _changed) {
      _changed = changed;
      notifyListeners();
    }
  }

  /// The branches of the repository, by name.
  Future<List<String>> branches() async {
    final listed = await _ask(dir, ['branch', '--format=%(refname:short)']);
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
      final result = await Process.run('git', [
        'switch',
        branch,
      ], workingDirectory: dir);
      await _read();
      _countSoon();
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
    _tree?.dispose();
    _readTimer?.cancel();
    _countTimer?.cancel();
    super.dispose();
  }
}

/// A watch on every directory of a repository but those that git ignores.
/// Linux has no watch that covers what is under a directory, so each has
/// its own.
class TreeWatcher {
  /// Watches the repository that [dir] is in. [onChange] is called when
  /// something in a directory changed, or may have before the directory was
  /// watched, and [onUnwatched] when [unwatched] is another.
  TreeWatcher(this.dir, {required this.onChange, required this.onUnwatched}) {
    _scan();
  }

  final String dir;
  final void Function() onChange;
  final void Function() onUnwatched;

  /// The watch on each directory.
  final _dirs = <String, StreamSubscription<FileSystemEvent>>{};
  late final _scan = OneAtATime(_scanNow);
  bool _disposed = false;

  /// The directory that the repository is checked out in, once it is known.
  String? _top;

  /// Whether a directory could not be watched, as when the system has no
  /// more watches to give.
  bool get unwatched => _unwatched;
  bool _unwatched = false;

  /// The directories that are watched.
  @visibleForTesting
  Iterable<String> get watched => _dirs.keys;

  /// Completes when the directories have been gone through.
  @visibleForTesting
  Future<void> get settled async {
    while (_scan.running) {
      await _scan.done;
    }
  }

  /// Watches every directory that is to be watched, and no longer those
  /// that are gone or ignored now.
  Future<void> _scanNow() async {
    if (_disposed) return;
    // Each directory that could not be watched is tried again.
    final wasUnwatched = _unwatched;
    _unwatched = false;
    final seen = await _watchAll();
    if (_disposed) return;
    if (_unwatched != wasUnwatched) onUnwatched();
    for (final gone
        in _dirs.keys.where((dir) => !seen.contains(dir)).toList()) {
      _dirs.remove(gone)?.cancel();
    }
    // What was written before its directory was watched.
    onChange();
  }

  /// Watches each directory that is to be watched, and gives them.
  Future<Set<String>> _watchAll() async {
    final seen = <String>{};
    final top = _top ??= await _ask(dir, ['rev-parse', '--show-toplevel']);
    if (top == null) return seen;
    // The directories that a rule ignores, each named once and not looked
    // into. One that only has ignored files in it is not among them: a
    // file that is not ignored can come to it.
    final listed = await _ask(dir, [
      '--no-optional-locks',
      'status',
      '--porcelain',
      '-z',
      '--ignored=matching',
    ]);
    if (listed == null) return seen;
    final ignored = {
      for (final entry in listed.split('\x00'))
        if (entry.startsWith('!! ') && entry.endsWith('/'))
          '$top/${entry.substring(3, entry.length - 1)}',
    };
    // A directory is watched before it is looked into, so that one made
    // in it meanwhile is either found or told of.
    Future<void> walk(String dir) async {
      if (_disposed) return;
      seen.add(dir);
      _watchDir(dir);
      final under = <Future<void>>[];
      try {
        await for (final entry in Directory(dir).list(followLinks: false)) {
          if (entry is Directory &&
              !entry.path.endsWith('/.git') &&
              !ignored.contains(entry.path)) {
            under.add(walk(entry.path));
          }
        }
      } on FileSystemException {
        // It went while it was looked into.
      }
      await Future.wait(under);
    }

    await walk(top);
    return seen;
  }

  void _watchDir(String dir) {
    if (_dirs.containsKey(dir)) return;
    void stop() => _dirs.remove(dir)?.cancel();
    try {
      _dirs[dir] = Directory(dir).watch().listen(
        (event) {
          if (event is FileSystemDeleteEvent && event.path == dir) {
            stop();
          } else if ((event.isDirectory && event is! FileSystemDeleteEvent) ||
              event.path.endsWith('/.gitignore')) {
            // A directory came, or other ones are ignored.
            _scan();
          }
          onChange();
        },
        onError: (_) {
          stop();
          _failed();
        },
        onDone: stop,
      );
    } on FileSystemException {
      _failed();
    }
  }

  void _failed() {
    if (_unwatched) return;
    _unwatched = true;
    // While the directories are gone through, it is told at the end.
    if (!_scan.running) onUnwatched();
  }

  void dispose() {
    _disposed = true;
    for (final watch in _dirs.values) {
      watch.cancel();
    }
    _dirs.clear();
  }
}
