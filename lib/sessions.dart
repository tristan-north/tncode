import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'conversation.dart';
import 'format.dart';
import 'paths.dart';

/// Reads Claude Code session transcripts from `~/.claude/projects`.
///
/// Each subdirectory there is one project (named after its working directory
/// with slashes replaced by dashes) and holds one `<session-id>.jsonl` file per
/// session.

class SessionInfo {
  SessionInfo({
    required this.id,
    required this.path,
    required this.title,
    required this.projectDir,
    required this.lastActivity,
  });

  final String id;
  final String path;
  final String title;

  /// The directory the session was started in, or the name of its folder
  /// under the projects directory when the transcript does not record one.
  final String projectDir;

  /// When the last message of the conversation was written.
  final DateTime lastActivity;
}

/// The size and modification time of a transcript, which tell whether it has
/// to be read again.
typedef _Stamp = ({int size, int modified});

/// The sessions of every project, and their latest exchanges. It remembers
/// what it has read, so that a [refresh] reads only the transcripts that
/// have changed since the one before, and of one that has grown only what
/// was added to it.
class SessionStore {
  /// Reads the transcripts under [root], which is [claudeProjectsDir] unless
  /// another directory is given.
  SessionStore({String? root}) : _root = root ?? claudeProjectsDir();

  final String? _root;
  final _scanned =
      <String, ({_Stamp stamp, _Scanned? scanned, SessionInfo? info})>{};

  /// The exchanges of the sessions that were last asked for, by path, the
  /// one asked for longest ago first, so that going back to a session that
  /// has not changed reads nothing.
  final _parsed = <String, _Parsed>{};
  static const _parsedCount = 6;
  bool _loaded = false;

  /// The rewind of each session that has been rewound here and not written
  /// to since, by path.
  final _rewinds = <String, _Rewind>{};

  /// The id of the line of its transcript that the next prompt of the
  /// session at [path] goes on from, when it has been rewound here and not
  /// written to since. Null when it goes on from its end.
  String? resumeAt(String? path) => _rewinds[path]?.head;

  /// Has the conversation of [session] end at the line of its transcript
  /// with the id [head]: what follows that line is left behind, as it is
  /// when Claude Code is next started there. The transcript holds it as
  /// before until then, so until then it is left out by reading.
  void rewind(SessionInfo session, String head) {
    _rewinds[session.path] = _Rewind(head);
    _overtaken.remove(session.path);
    _parsed.remove(session.path);
  }

  /// The paths of the sessions whose rewind was dropped because the
  /// conversation went on from its end and not from where it was rewound
  /// to, as when Claude Code is used there meanwhile, and of which
  /// [takeOvertaken] has not told yet.
  final _overtaken = <String>{};

  /// Whether the rewind of the session at [path] was dropped because the
  /// conversation went on from its end. Tells so once.
  bool takeOvertaken(String? path) => _overtaken.remove(path);

  /// Every session, most recently active first, as of the last [refresh].
  List<SessionInfo> sessions = const [];

  /// Looks for transcripts that are new, changed or gone and brings
  /// [sessions] up to date. Returns whether there were any.
  ///
  /// The first call reads every transcript in full, a few hundred megabytes
  /// of them, so the files are shared out between several isolates.
  Future<bool> refresh() async {
    final root = _root;
    final stamps = root == null ? <String, _Stamp>{} : await _runStamps(root);
    final changed = {
      for (final MapEntry(key: path, value: stamp) in stamps.entries)
        if (_scanned[path]?.stamp != stamp) path: stamp.size,
    };
    final removed = [
      for (final path in _scanned.keys)
        if (!stamps.containsKey(path)) path,
    ];
    if (_loaded && changed.isEmpty && removed.isEmpty) return false;

    // What is left to read of each: all of it, or what follows the part
    // that was read before.
    final unread = {
      for (final MapEntry(key: path, value: size) in changed.entries)
        path: max(0, size - (_scanned[path]?.scanned?.mark.offset ?? 0)),
    };
    final batches = _batches(unread, Platform.numberOfProcessors.clamp(1, 8));
    final results = await Future.wait([
      for (final batch in batches)
        _runScan([
          for (final path in batch)
            (path: path, before: _scanned[path]?.scanned),
        ]),
    ]);
    final scans = {
      for (final result in results.expand((results) => results))
        result.path: result,
    };
    removed.forEach(_scanned.remove);
    for (final path in changed.keys) {
      final scan = scans[path];
      _scanned[path] = (
        stamp: stamps[path]!,
        scanned: scan?.scanned,
        info: scan?.info,
      );
    }
    sessions = [for (final scanned in _scanned.values) ?scanned.info]
      ..sort((a, b) => b.lastActivity.compareTo(a.lastActivity));
    _loaded = true;
    return true;
  }

  /// The [count] latest exchanges of [session], which must be one of
  /// [sessions]. The oldest comes first.
  ///
  /// The exchanges of a session that has not changed since the last call are
  /// the same objects as then. So are those of a session that has grown,
  /// but for the ones that what was added is part of.
  Future<List<Exchange>> recentExchanges(SessionInfo session, int count) async {
    for (;;) {
      final rewind = _rewinds[session.path];
      final before = _parsed.remove(session.path);
      _Parsed? parsed;
      if (before != null && before.count == count) {
        // A session that has changed has another [SessionInfo]. Whether a
        // rewind still holds for one that has is told by reading it from
        // its end.
        parsed = identical(before.info, session)
            ? before
            : rewind == null
            ? await _grown(before, session)
            : null;
      }
      if (parsed == null) {
        final read = await _runRead(session, count, rewind?.sought);
        if (identical(rewind, _rewinds[session.path]) && rewind != null) {
          if (read.rewound) {
            rewind.tail = read.lastId;
          } else {
            // The transcript has been written to: it tells by itself now
            // what was left behind.
            _rewinds.remove(session.path);
            if (read.overtaken) _overtaken.add(session.path);
          }
        }
        parsed = _Parsed.read(session, count, read);
      }
      // The session was rewound while it was read: read it again.
      if (!identical(rewind, _rewinds[session.path]) &&
          _rewinds[session.path] != null) {
        continue;
      }
      _parsed[session.path] = parsed;
      if (_parsed.length > _parsedCount) _parsed.remove(_parsed.keys.first);
      return parsed.exchanges;
    }
  }

  /// What [before] becomes with what its transcript has been added to since
  /// it was read. Null when that cannot be told from what was added alone,
  /// and the transcript has to be read again.
  Future<_Parsed?> _grown(_Parsed before, SessionInfo session) async {
    final mark = before.mark;
    if (mark == null) return null;
    final added = await _runAdded(session.path, mark, before.lastId, [
      for (final exchange in before.all)
        for (final entry in exchange.replies)
          if (entry.kind == EntryKind.tool && entry.toolResult == null)
            entry.id,
    ]);
    return added == null ? null : before.grown(session, added);
  }

  /// The prompts of [session] that it can be rewound to, the oldest first.
  /// The whole transcript is read for them.
  Future<List<RewindPoint>> rewindPoints(SessionInfo session) =>
      _runRewindPoints(session.path, _rewinds[session.path]?.sought);
}

/// A rewind made here of a session that has not been written to since.
class _Rewind {
  _Rewind(this.head);

  /// The id of the line that the conversation ends at.
  final String head;

  /// The id of the last line of the transcript's chain when it was first
  /// read after the rewind. The rewind holds for as long as that is the
  /// last line. Null until that read.
  String? tail;

  /// What a read is to look for.
  _Sought get sought => (head: head, tail: tail);
}

/// What tells a read of a transcript of a rewind made here: the conversation
/// ends at the line with the id [head], if the last line of the transcript's
/// chain is still the one with the id [tail], or whichever it is when that
/// is null.
typedef _Sought = ({String head, String? tail});

// The work for other isolates is started from top-level functions, so that
// the closures sent to them cannot capture the store.

Future<Map<String, _Stamp>> _runStamps(String root) =>
    Isolate.run(() => _sessionFileStamps(root));

Future<List<_ScanResult>> _runScan(List<_ScanJob> jobs) =>
    Isolate.run(() => _scanSessions(jobs));

Future<_Read> _runRead(SessionInfo session, int count, _Sought? rewind) =>
    Isolate.run(() => _read(session, count, rewind));

Future<_Added?> _runAdded(
  String path,
  _Mark mark,
  String? lastId,
  List<String> pending,
) => Isolate.run(() => _added(path, mark, lastId, pending));

Future<List<RewindPoint>> _runRewindPoints(String path, _Sought? rewind) =>
    Isolate.run(() => _rewindPoints(path, rewind));

/// Tells when a transcript may have changed, by watching the projects
/// directory and each project's directory in it.
class SessionWatcher {
  /// Watches [root], which is [claudeProjectsDir] unless another directory
  /// is given.
  SessionWatcher(this.onChange, {String? root}) {
    root ??= claudeProjectsDir();
    if (root == null) return;
    _watch(root, isRoot: true);
    try {
      Directory(root)
          .listSync()
          .whereType<Directory>()
          .forEach((dir) => _watch(dir.path));
    } on FileSystemException {
      // No projects directory yet.
    }
  }

  /// Called for every change, which can be many times a second.
  final void Function() onChange;

  final _watches = <String, StreamSubscription<FileSystemEvent>>{};

  void _watch(String dir, {bool isRoot = false}) {
    if (_watches.containsKey(dir)) return;
    void stop([Object? _]) => _watches.remove(dir)?.cancel();
    _watches[dir] = Directory(dir).watch().listen(
      (event) {
        if (isRoot) {
          if (event.isDirectory && event is! FileSystemDeleteEvent) {
            _watch(event.path);
          }
        } else if (!event.path.endsWith('.jsonl')) {
          return;
        }
        onChange();
      },
      onError: stop,
      onDone: stop,
    );
  }

  void dispose() {
    for (final watch in _watches.values) {
      watch.cancel();
    }
    _watches.clear();
  }
}

/// A prompt and everything that followed it, up to the next prompt of its
/// session.
class Exchange {
  Exchange(this.session, this.prompt, {List<Entry>? replies})
    : replies = replies ?? [];

  final SessionInfo session;
  final Entry prompt;
  final List<Entry> replies;

  DateTime get time => prompt.time ?? session.lastActivity;

  /// A slash command or shell escape that nothing answered, such as
  /// `/clear`. One whose output is shown, such as `/model`, is answered.
  bool get isBareCommand =>
      _isCommandText(prompt.text) && !replies.any(_answers);
}

/// Whether [entry] answers a prompt, so that a command that it follows is
/// not bare: something Claude said, or the output of the command.
bool _answers(Entry entry) =>
    entry.kind == EntryKind.assistant || entry.kind == EntryKind.output;

/// Whether [text] is a slash command or a shell escape.
bool _isCommandText(String text) =>
    text.startsWith('/') || text.startsWith('! ');

/// How far a transcript has been read: the place in the file, and the bytes
/// just before it, at most [_markLength] of them. A transcript is nearly
/// always changed by adding lines to its end, and then those bytes are
/// still there, and only what follows them has to be read. Claude Code can
/// also write a transcript afresh, and then they are most likely not.
typedef _Mark = ({int offset, Uint8List before});

const _markLength = 64;

/// The mark at [offset] of the file that [bytes] are a part of, the part
/// that starts at [base] and goes on past [offset].
_Mark _markAt(Uint8List bytes, int base, int offset) => (
  offset: offset,
  before: Uint8List.fromList(
    Uint8List.sublistView(
      bytes,
      max(0, offset - _markLength - base),
      offset - base,
    ),
  ),
);

/// The file at [path] from the bytes before [mark] on, those bytes
/// included. Null when they are not in the file any more, which is then
/// not the file that was read with something added.
Uint8List? _readFrom(String path, _Mark mark) {
  final file = File(path).openSync();
  try {
    final start = mark.offset - mark.before.length;
    final length = file.lengthSync();
    if (length < mark.offset) return null;
    file.setPositionSync(start);
    final bytes = file.readSync(length - start);
    if (bytes.length < mark.before.length) return null;
    for (var i = 0; i < mark.before.length; i++) {
      if (bytes[i] != mark.before[i]) return null;
    }
    return bytes;
  } finally {
    file.closeSync();
  }
}

/// Where the whole lines of [bytes] end, looking from [from] on. A last
/// line without a newline counts if it can be decoded: if not, it is still
/// being written.
int _wholeEnd(Uint8List bytes, int from) {
  final start = max(from, bytes.lastIndexOf(0x0A) + 1);
  if (start == bytes.length) return start;
  final last = (start: start, end: bytes.length, kinds: 0);
  return _decodeLine(bytes, last) == null ? start : bytes.length;
}

/// Whether a line is a message that the conversation shows.
bool _isShown(Map<String, dynamic> json) {
  final type = json['type'];
  return (type == 'user' || type == 'assistant' || isCommandOutput(json)) &&
      !isNoteToClaude(json);
}

/// What reading the end of a transcript gave: the exchanges of the part
/// that was read, the oldest first and bare commands among them, how far
/// the file was read, and the id of the last line of the conversation's
/// chain, and whether the rewind that was looked for still held. Without a
/// mark when the file could not be read.
typedef _Read = ({
  List<Exchange> all,
  _Mark? mark,
  String? lastId,
  bool rewound,
  bool overtaken,
});

/// The latest exchanges of [session], enough of them to have [count] that
/// are not bare commands.
///
/// A transcript can be many megabytes, most of them pictures that tools
/// gave back, so it is read from its end and only as far back as it takes.
_Read _read(SessionInfo session, int count, [_Sought? rewind]) {
  // A file that cannot be read says nothing of its rewind, which stays.
  final unreadable = (
    all: <Exchange>[],
    mark: null,
    lastId: rewind?.tail,
    rewound: rewind != null,
    overtaken: false,
  );
  final RandomAccessFile file;
  try {
    file = File(session.path).openSync();
  } on FileSystemException {
    return unreadable; // Leave it out.
  }
  try {
    final lines = _LinesFromEnd(file);
    final end = lines.wholeEnd();
    final mark = lines.markAt(end);
    final reader = _TranscriptReader(lines, end, rewind);
    for (var wanted = count; ;) {
      reader.read(wanted);
      final conversation = ConversationBuilder();
      for (final json in reader.messages.reversed) {
        conversation.add(json);
      }
      final exchanges = <Exchange>[];
      for (final entry in conversation.entries) {
        if (entry.kind == EntryKind.user) {
          exchanges.add(Exchange(session, entry));
        } else if (exchanges.isNotEmpty) {
          exchanges.last.replies.add(entry);
        }
      }
      final shown = exchanges.where((e) => !e.isBareCommand).length;
      if (shown >= count || reader.atStart) {
        return (
          all: exchanges,
          mark: mark,
          lastId: reader.lastId,
          rewound: reader.rewound,
          overtaken: reader.overtaken,
        );
      }
      // Some of the prompts were bare commands: read further back for as
      // many more.
      wanted = reader.prompts + count - shown;
    }
  } on FileSystemException {
    return unreadable;
  } finally {
    file.closeSync();
  }
}

/// What was added to a transcript after it was read: the entries of the
/// new messages, in order, and for each call made before them whose result
/// has come, an entry with the id of the call that has the result.
typedef _Added = ({
  _Mark mark,
  String? lastId,
  List<Entry> entries,
  List<Entry> results,
});

/// What the transcript at [path] has been added to since it was read up to
/// [mark], when the last line of its chain had the id [lastId] and the
/// calls with the ids [pending] had no result.
///
/// Null when what was added does not simply go on from there: when the
/// file is another, or when a line does not follow the line before it, as
/// the prompt after a rewind does not. What was left behind can then only
/// be told by reading back from the end.
_Added? _added(String path, _Mark mark, String? lastId, List<String> pending) {
  final Uint8List? bytes;
  try {
    bytes = _readFrom(path, mark);
  } on FileSystemException {
    return null;
  }
  if (bytes == null) return null;
  final start = mark.before.length;
  final end = _wholeEnd(bytes, start);
  final builder = ConversationBuilder();
  final awaited = [for (final call in pending) builder.awaitResult(call)];
  final added = Uint8List.sublistView(bytes, start, end);
  for (final line in _markedLines(added)) {
    if (line.kinds & (_userLine | _assistantLine | _chainLine) == 0) continue;
    final json = _decodeLine(added, line);
    if (json == null || json['isSidechain'] == true) continue;
    final shown = _isShown(json);
    final id = json['uuid'];
    if (id is! String) {
      // Claude Code writes no message without an id. The entries of one
      // are named by where they come in what is read, which is not the
      // same here as when reading from the end.
      if (shown) return null;
      continue;
    }
    if (json['parentUuid'] != lastId) return null;
    lastId = id;
    if (!shown) continue;
    builder.add(json);
  }
  return (
    mark: _markAt(bytes, mark.offset - start, mark.offset - start + end),
    lastId: lastId,
    entries: builder.entries,
    results: [
      for (final entry in awaited)
        if (entry.toolResult != null) entry,
    ],
  );
}

/// The latest exchanges of a session as they were last read, kept to be
/// added to when the transcript grows.
class _Parsed {
  _Parsed._(this.info, this.count, this.all, this.mark, this.lastId) {
    // No more are kept than it takes to show [count].
    var shown = all.where((e) => !e.isBareCommand).length;
    while (shown > count) {
      if (!all.removeAt(0).isBareCommand) shown--;
    }
    exchanges = [
      for (final exchange in all)
        if (!exchange.isBareCommand) exchange,
    ];
  }

  _Parsed.read(SessionInfo info, int count, _Read read)
    : this._(info, count, read.all, read.mark, read.lastId);

  final SessionInfo info;
  final int count;

  /// The exchanges that were read, the oldest first. Bare commands are
  /// among them, because one stops being bare when Claude answers it.
  final List<Exchange> all;

  /// The [count] latest of [all] that are not bare commands.
  late final List<Exchange> exchanges;

  final _Mark? mark;
  final String? lastId;

  /// These exchanges with what was [added] to the transcript, which is now
  /// that of [session]. Null when the transcript has to be read again.
  _Parsed? grown(SessionInfo session, _Added added) {
    // The exchanges that nothing was added to stay the same objects, unless
    // the title has changed, which each carries with its session.
    final all = session.title == info.title
        ? List.of(this.all)
        : [
            for (final e in this.all)
              Exchange(session, e.prompt, replies: e.replies),
          ];

    // A call whose result has come is replaced, and the exchange with it:
    // the page tells what has changed by what is another object.
    if (added.results.isNotEmpty) {
      final results = {for (final entry in added.results) entry.id: entry};
      final last = all.last;
      final replies = <Entry>[];
      for (final entry in last.replies) {
        final result = results.remove(entry.id);
        replies.add(result == null ? entry : entry.withResultOf(result));
      }
      // A result for a call of an exchange before the last is rare.
      if (results.isNotEmpty) return null;
      all.last = Exchange(session, last.prompt, replies: replies);
    }

    // The exchange that entries are being added to, made for them.
    Exchange? open;
    for (final entry in added.entries) {
      if (entry.kind == EntryKind.user) {
        all.add(open = Exchange(session, entry));
      } else if (open != null) {
        open.replies.add(entry);
      } else if (all.isNotEmpty) {
        final last = all.last;
        open = Exchange(
          session,
          last.prompt,
          replies: [...last.replies, entry],
        );
        all.last = open;
      }
    }
    return _Parsed._(session, count, all, added.mark, added.lastId);
  }
}

/// Gives the lines of a file from its end, reading only as much of it as
/// the lines asked for take.
class _LinesFromEnd {
  _LinesFromEnd(this._file) : length = _file.lengthSync() {
    _base = length;
  }

  final RandomAccessFile _file;

  /// The size of the file when it was opened. What is written after is not
  /// read.
  final int length;

  /// The part of the file that is held, which starts at [_base] in it.
  Uint8List _bytes = Uint8List(0);
  late int _base;

  static const _chunk = 256 * 1024;

  /// The line that ends at [end], without its newline. It starts after the
  /// newline before it, or at the start of the file.
  Uint8List lineBefore(int end) {
    for (;;) {
      final at = end - _base;
      final newline = at > 0 ? _bytes.lastIndexOf(0x0A, at - 1) : -1;
      if (newline >= 0 || _base == 0) {
        return Uint8List.sublistView(_bytes, newline + 1, at);
      }
      // Read further back, twice as much each time for a line that is long,
      // and let go of what comes after [end].
      final more = min(_base, max(_chunk, at));
      final bytes = Uint8List(more + at);
      _file.setPositionSync(_base - more);
      _file.readIntoSync(bytes, 0, more);
      bytes.setRange(more, more + at, _bytes);
      _bytes = bytes;
      _base -= more;
    }
  }

  /// Where the whole lines of the file end: before a last line that has no
  /// newline and cannot be decoded, which is still being written.
  int wholeEnd() {
    if (length == 0) return 0;
    final last = lineBefore(length);
    if (last.isEmpty) return length;
    final line = (start: 0, end: last.length, kinds: 0);
    return _decodeLine(last, line) == null ? length - last.length : length;
  }

  /// The mark at [offset].
  _Mark markAt(int offset) {
    final count = min(offset, _markLength);
    _file.setPositionSync(offset - count);
    return (offset: offset, before: _file.readSync(count));
  }
}

/// Reads the messages of a transcript from its end, and leaves out those
/// that a rewind has left behind.
///
/// Each line of a conversation names the line that it follows, as its
/// `parentUuid`, which is nearly always the line before it. After a rewind
/// the next prompt follows an older line, and the prompts between the two,
/// with their replies, are no longer of the conversation, though they stay
/// in the file. A line can also follow an older one without any prompt
/// between them, as the results of tool calls made at once do, and then
/// nothing is left out.
///
/// A rewind made here is not in the file until the next prompt is sent. It
/// is given as [_rewind], and what follows the line that it names is left
/// out in the same way.
class _TranscriptReader {
  /// Reads the lines before [_end].
  _TranscriptReader(this._lines, this._end, [this._rewind]);

  final _LinesFromEnd _lines;
  final _Sought? _rewind;

  /// Whether the rewind that was given holds: the file has not been written
  /// to since it was made. Settled by the first line of the chain that is
  /// read.
  bool rewound = false;

  /// Whether what is being passed was left behind by that rewind, which is
  /// then so whatever is in it.
  bool _rewoundPast = false;

  /// Whether the rewind that was given does not hold because the
  /// conversation went on from its end, and not from where it was rewound
  /// to: the line that was the last one then is still of the conversation.
  bool overtaken = false;

  /// Whether that line is still to be found, to tell which of the two it
  /// was. It is not far back: only what was written since comes after it.
  late bool _seeksTail = _rewind?.tail != null;

  /// Where the part of the file that is not read yet ends.
  int _end;

  /// The id of the last line of the conversation's chain. Null when no line
  /// read so far is of it.
  String? lastId;

  /// The messages read so far that are of the conversation, the latest
  /// first.
  final messages = <Map<String, dynamic>>[];

  /// How many of [messages] are prompts.
  int prompts = 0;

  /// Whether the whole file has been read.
  bool get atStart => _end <= 0;

  /// The id of the line that the earliest line read so far follows. Null
  /// when it follows none, or says nothing of it.
  String? _follows;

  /// While the line with the id [_follows] has not been reached: the
  /// messages passed on the way to it, the latest first, and how many of
  /// them are prompts. Null when the line before was the one followed.
  List<Map<String, dynamic>>? _passed;
  int _passedPrompts = 0;

  /// Reads further back until [messages] has [wanted] prompts, or the file
  /// has been read.
  void read(int wanted) {
    while (_end > 0 &&
        (prompts < wanted || _passed != null || (_seeksTail && !rewound))) {
      final bytes = _lines.lineBefore(_end);
      _end -= bytes.length + 1;
      final line = _markedLine(bytes, 0, bytes.length);
      if (line.kinds & (_userLine | _assistantLine | _chainLine) == 0) continue;
      final json = _decodeLine(bytes, line);
      if (json != null && json['isSidechain'] != true) _add(json);
    }
    // The line that was followed is not in the file, so nothing shows that
    // what was passed was left behind.
    if (_end <= 0) _keepPassed();
  }

  void _add(Map<String, dynamic> json) {
    final shown = _isShown(json);
    final id = json['uuid'];
    if (id is String && lastId == null) {
      lastId = id;
      final rewind = _rewind;
      if (rewind != null && (rewind.tail == null || rewind.tail == id)) {
        rewound = true;
        if (id != rewind.head) {
          _follows = rewind.head;
          _passed = [];
          _rewoundPast = true;
        }
      }
    }
    final passed = _passed;
    // Found among what is passed, the line was left behind.
    if (id is String && id == _rewind?.tail) _seeksTail = false;
    if (id is! String) {
      // Not a line of the conversation's chain. Claude Code writes none
      // such that is a message.
      if (shown) _keep(json, passed ?? messages);
      return;
    }
    if (passed != null && id != _follows) {
      if (shown) _keep(json, passed);
      return;
    }
    if (passed != null) {
      // What was passed was left behind if a prompt is in it.
      if (_passedPrompts == 0 && !_rewoundPast) _keepPassed();
      _passed = null;
      _passedPrompts = 0;
      _rewoundPast = false;
    } else if (_follows != null && id != _follows) {
      _passed = [];
      if (shown) _keep(json, _passed!);
      return;
    }
    if (id == _rewind?.tail) {
      _seeksTail = false;
      overtaken = !rewound;
    }
    final parent = json['parentUuid'];
    _follows = parent is String ? parent : null;
    if (shown) _keep(json, messages);
  }

  void _keep(Map<String, dynamic> json, List<Map<String, dynamic>> among) {
    among.add(json);
    if (!_isPrompt(json)) return;
    if (identical(among, messages)) {
      prompts++;
    } else {
      _passedPrompts++;
    }
  }

  void _keepPassed() {
    messages.addAll(_passed ?? const []);
    prompts += _passedPrompts;
    _passed = null;
    _passedPrompts = 0;
  }
}

/// A prompt of a session that the session can be rewound to: the
/// conversation to what it was before the prompt was sent, and the files to
/// what they were then.
class RewindPoint {
  RewindPoint({
    required this.id,
    required this.parent,
    required this.text,
    required this.time,
    this.images = 0,
  });

  /// The id of the prompt's message.
  final String id;

  /// The id of the line of the transcript that the prompt follows, which is
  /// where the conversation ends when it is rewound. Null for a prompt that
  /// follows nothing, as the first of a session does.
  final String? parent;

  final String text;
  final DateTime? time;

  /// How many images came with the prompt.
  final int images;
}

/// The prompts of the transcript at [path], the oldest first, without those
/// that a rewind has left behind, [rewind] among them if it holds.
List<RewindPoint> _rewindPoints(String path, [_Sought? rewind]) {
  final _TranscriptReader reader;
  try {
    final file = File(path).openSync();
    try {
      final lines = _LinesFromEnd(file);
      // 1 << 62 prompts are more than a file has.
      reader = _TranscriptReader(lines, lines.wholeEnd(), rewind)
        ..read(1 << 62);
    } finally {
      file.closeSync();
    }
  } on FileSystemException {
    return [];
  }
  final points = <RewindPoint>[];
  // Whether Claude said anything to the last of the points.
  var answered = true;
  // A slash command or shell escape that nothing answered is not shown on
  // the page, and is not offered either.
  void dropBareCommand() {
    if (answered || points.isEmpty) return;
    if (_isCommandText(points.last.text)) points.removeLast();
  }

  for (final json in reader.messages.reversed) {
    final id = json['uuid'];
    final parent = json['parentUuid'];
    final prompt = json['type'] == 'user' ? promptOf(json) : null;
    if (prompt == null || id is! String) {
      if (!answered) {
        final message = ConversationBuilder()..add(json);
        answered = message.entries.any(_answers);
      }
      continue;
    }
    dropBareCommand();
    answered = false;
    points.add(
      RewindPoint(
        id: id,
        parent: parent is String ? parent : null,
        text: prompt.text,
        time: messageTime(json),
        images: prompt.images,
      ),
    );
  }
  dropBareCommand();
  return points;
}

/// Whether the message [json] starts an exchange.
bool _isPrompt(Map<String, dynamic> json) =>
    json['type'] == 'user' && promptOf(json) != null;

// ---------------------------------------------------------------------------
// Session list

/// The stamp of every transcript under [root], by path.
Map<String, _Stamp> _sessionFileStamps(String root) {
  final stamps = <String, _Stamp>{};
  final rootDir = Directory(root);
  if (!rootDir.existsSync()) return stamps;
  for (final dir in rootDir.listSync().whereType<Directory>()) {
    try {
      for (final file in dir.listSync().whereType<File>()) {
        if (!file.path.endsWith('.jsonl')) continue;
        final stat = file.statSync();
        stamps[file.path] = (
          size: stat.size,
          modified: stat.modified.microsecondsSinceEpoch,
        );
      }
    } on FileSystemException {
      // Unreadable directory or file: leave it out.
    }
  }
  return stamps;
}

/// Deals the paths of [sizes] into at most [count] batches of about the same
/// total size.
List<List<String>> _batches(Map<String, int> sizes, int count) {
  // Largest first, each to the batch that is smallest so far.
  final paths = sizes.keys.toList()
    ..sort((a, b) => sizes[b]!.compareTo(sizes[a]!));
  final batches = [for (var i = 0; i < count; i++) <String>[]];
  final totals = List.filled(count, 0);
  for (final path in paths) {
    var smallest = 0;
    for (var i = 1; i < count; i++) {
      if (totals[i] < totals[smallest]) smallest = i;
    }
    batches[smallest].add(path);
    totals[smallest] += sizes[path]!;
  }
  return [
    for (final batch in batches)
      if (batch.isNotEmpty) batch,
  ];
}

/// What the session list needs of a transcript, as far as [mark], to be
/// added to when the transcript grows.
typedef _Scanned = ({_Scan scan, _Mark mark});

/// A transcript to scan, with what was found in it before if it was scanned
/// before.
typedef _ScanJob = ({String path, _Scanned? before});

/// What a scan found. The session is null for a transcript in which nothing
/// was said.
typedef _ScanResult = ({String path, _Scanned scanned, SessionInfo? info});

List<_ScanResult> _scanSessions(List<_ScanJob> jobs) {
  final results = <_ScanResult>[];
  for (final job in jobs) {
    try {
      results.add(_scanSession(job));
    } on FileSystemException {
      // Unreadable file: leave it out.
    }
  }
  return results;
}

// The session list needs little from each transcript, which is mostly tool
// output and logged API requests, so only the lines that can matter are
// decoded. They are found by searching the raw bytes for these keys. A match
// can be a key of a nested object rather than of the line itself, which costs
// a wasted decode and nothing else; it cannot lie inside a string, where the
// quotes would be escaped. A transcript written with spaces after its colons
// would not match at all.
const _userLine = 1,
    _assistantLine = 2,
    _titleLine = 4,
    _cwdLine = 8,
    _chainLine = 16,
    _commandOutputLine = 32;
final _markers = {
  // Every line of a conversation's chain has this, whatever its type.
  ascii.encode('"parentUuid":'): _chainLine,
  ascii.encode('"type":"user"'): _userLine,
  ascii.encode('"type":"assistant"'): _assistantLine,
  ascii.encode('"type":"ai-title"'): _titleLine,
  ascii.encode('"type":"custom-title"'): _titleLine,
  ascii.encode('"cwd":"'): _cwdLine,
  ascii.encode('"subtype":"local_command"'): _commandOutputLine,
};

/// One line of a transcript that holds at least one of the [_markers].
typedef _MarkedLine = ({int start, int end, int kinds});

/// The line of [bytes] from [start] to [end], with the kinds of the
/// [_markers] that it holds.
_MarkedLine _markedLine(Uint8List bytes, int start, int end) {
  var kinds = 0;
  for (var i = start; i < end; i++) {
    if (bytes[i] == 0x22) kinds |= _markerAt(bytes, i);
  }
  return (start: start, end: end, kinds: kinds);
}

List<_MarkedLine> _markedLines(Uint8List bytes) {
  const newline = 0x0A, quote = 0x22;
  final lines = <_MarkedLine>[];
  var start = 0, kinds = 0;
  for (var i = 0; i < bytes.length; i++) {
    final byte = bytes[i];
    if (byte == quote) {
      kinds |= _markerAt(bytes, i);
    } else if (byte == newline) {
      if (kinds != 0) lines.add((start: start, end: i, kinds: kinds));
      start = i + 1;
      kinds = 0;
    }
  }
  if (kinds != 0) lines.add((start: start, end: bytes.length, kinds: kinds));
  return lines;
}

/// The kind of the marker that starts at [at], or 0 when none does.
int _markerAt(Uint8List bytes, int at) {
  // Nearly every quote in a transcript fails this first test.
  if (at + 1 >= bytes.length) return 0;
  final next = bytes[at + 1];
  if (next != 0x74 /* t */ &&
      next != 0x63 /* c */ &&
      next != 0x70 /* p */ &&
      next != 0x73 /* s */ ) {
    return 0;
  }
  marker:
  for (final MapEntry(key: marker, value: kind) in _markers.entries) {
    if (at + marker.length > bytes.length) continue;
    for (var i = 1; i < marker.length; i++) {
      if (bytes[at + i] != marker[i]) continue marker;
    }
    return kind;
  }
  return 0;
}

final _lineDecoder = const Utf8Decoder(allowMalformed: true)
    .fuse(const JsonDecoder());

Map<String, dynamic>? _decodeLine(Uint8List bytes, _MarkedLine line) {
  try {
    final value = _lineDecoder.convert(
      Uint8List.sublistView(bytes, line.start, line.end),
    );
    return value is Map<String, dynamic> ? value : null;
  } on FormatException {
    return null; // A partially written last line, for example.
  }
}

/// Whether a line is a message of the conversation itself, and so counts
/// towards when the session was last active.
bool _isOwnMessage(Map<String, dynamic> json) =>
    _isShown(json) && json['isSidechain'] != true;

/// Scans the transcript of [job]: only what was added to it, if it is the
/// file that was scanned before with more at its end.
_ScanResult _scanSession(_ScanJob job) {
  final file = File(job.path);
  final before = job.before;
  var bytes = before == null ? null : _readFrom(job.path, before.mark);
  final _Scan scan;
  // Where [bytes] start in the file, and where in them the part that is
  // not scanned yet does.
  final int base, start;
  if (before == null || bytes == null) {
    bytes = file.readAsBytesSync();
    scan = _Scan();
    base = start = 0;
  } else {
    scan = before.scan;
    start = before.mark.before.length;
    base = before.mark.offset - start;
  }

  // A last line without a newline may be whole, or may be about to be
  // written further. So it counts for the session now, and is scanned
  // again next time.
  final end = max(start, bytes.lastIndexOf(0x0A) + 1);
  scan.add(Uint8List.sublistView(bytes, start, end));
  final scanned = (scan: scan, mark: _markAt(bytes, base, base + end));
  final withLast = end == bytes.length
      ? scan
      : (scan.copy()..add(Uint8List.sublistView(bytes, end)));
  return (path: job.path, scanned: scanned, info: withLast.info(file));
}

/// The title, the working directory and the time of the last message of a
/// session, as found in the lines of its transcript given so far.
class _Scan {
  String? _cwd, _aiTitle, _customTitle, _firstPrompt, _firstCommand;
  bool _hasConversation = false;
  DateTime? _lastActivity;

  _Scan copy() => _Scan()
    .._cwd = _cwd
    .._aiTitle = _aiTitle
    .._customTitle = _customTitle
    .._firstPrompt = _firstPrompt
    .._firstCommand = _firstCommand
    .._hasConversation = _hasConversation
    .._lastActivity = _lastActivity;

  /// Takes in the lines of [bytes], which follow those given before.
  void add(Uint8List bytes) {
    final lines = _markedLines(bytes);
    for (final line in lines) {
      // The title can be set anywhere and its last setting counts. The rest
      // is settled early in the file: the directory by the first line that
      // names one, the prompt by the first one typed.
      final wanted =
          _titleLine |
          (_cwd == null ? _cwdLine : 0) |
          (_firstPrompt == null ? _userLine : 0);
      if (line.kinds & wanted == 0) continue;
      final json = _decodeLine(bytes, line);
      if (json == null) continue;
      if (_cwd == null && json['cwd'] is String) _cwd = json['cwd'] as String;

      switch (json['type']) {
        case 'ai-title':
          if (json['aiTitle'] is String) _aiTitle = json['aiTitle'] as String;
        case 'custom-title':
          if (json['customTitle'] is String) {
            _customTitle = json['customTitle'] as String;
          }
        case 'user':
          if (!_isOwnMessage(json)) continue;
          _hasConversation = true;
          if (_firstPrompt != null) continue;
          final prompt = promptOf(json);
          final text = prompt == null || prompt.text.isEmpty
              ? null
              : prompt.text;
          // A typed prompt names the session better than a slash command
          // such as /clear, so keep looking past commands.
          if (text != null && text.startsWith('/')) {
            _firstCommand ??= text;
          } else {
            _firstPrompt = text;
          }
      }
    }

    // The last message is found from the end.
    for (final line in lines.reversed) {
      const message = _userLine | _assistantLine | _commandOutputLine;
      if (line.kinds & message == 0) continue;
      final json = _decodeLine(bytes, line);
      if (json == null || !_isOwnMessage(json)) continue;
      final time = messageTime(json);
      if (time == null) continue;
      _lastActivity = time;
      break;
    }
  }

  /// The session whose transcript is [file]. Null when nothing was said in
  /// it.
  SessionInfo? info(File file) {
    if (!_hasConversation) return null;
    final name = file.uri.pathSegments.last;
    var title =
        _customTitle ??
        _aiTitle ??
        _firstPrompt ??
        _firstCommand ??
        '(no prompt)';
    title = oneLine(title).trim();
    if (title.length > 120) title = '${title.substring(0, 120)}…';
    return SessionInfo(
      id: name.substring(0, name.length - '.jsonl'.length),
      path: file.path,
      title: title,
      projectDir:
          _cwd ?? file.parent.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
      // Not the file's modification time: Claude Code rewrites old
      // transcripts (on resume or upgrade, say) without anything having
      // been said.
      lastActivity: _lastActivity ?? file.lastModifiedSync(),
    );
  }
}
