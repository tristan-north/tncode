import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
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
/// have changed since the one before.
class SessionStore {
  /// Reads the transcripts under [root], which is [claudeProjectsDir] unless
  /// another directory is given.
  SessionStore({String? root}) : _root = root ?? claudeProjectsDir();

  final String? _root;
  final _scanned = <String, ({_Stamp stamp, SessionInfo? info})>{};

  /// The exchanges of the sessions that were last asked for, by path, the
  /// one asked for longest ago first, so that going back to a session that
  /// has not changed reads nothing.
  final _parsed =
      <String, ({SessionInfo info, int count, List<Exchange> exchanges})>{};
  static const _parsedCount = 6;
  bool _loaded = false;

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

    final batches = _batches(changed, Platform.numberOfProcessors.clamp(1, 8));
    final scanned = await Future.wait(batches.map(_runScan));
    final infos = {
      for (final info in scanned.expand((sessions) => sessions))
        info.path: info,
    };
    removed.forEach(_scanned.remove);
    for (final path in changed.keys) {
      _scanned[path] = (stamp: stamps[path]!, info: infos[path]);
    }
    sessions = [for (final (:info, stamp: _) in _scanned.values) ?info]
      ..sort((a, b) => b.lastActivity.compareTo(a.lastActivity));
    _loaded = true;
    return true;
  }

  /// The [count] latest exchanges of [session], which must be one of
  /// [sessions]. The oldest comes first.
  ///
  /// The exchanges of a session that has not changed since the last call are
  /// the same objects as then.
  Future<List<Exchange>> recentExchanges(SessionInfo session, int count) async {
    // A session that has changed has another [SessionInfo].
    var parsed = _parsed.remove(session.path);
    if (parsed == null ||
        !identical(parsed.info, session) ||
        parsed.count != count) {
      parsed = (
        info: session,
        count: count,
        exchanges: await _runExchanges(session, count),
      );
    }
    _parsed[session.path] = parsed;
    if (_parsed.length > _parsedCount) _parsed.remove(_parsed.keys.first);
    return parsed.exchanges;
  }

  /// The prompts of [session] that it can be rewound to, the oldest first.
  /// The whole transcript is read for them.
  Future<List<RewindPoint>> rewindPoints(SessionInfo session) =>
      _runRewindPoints(session.path);
}

// The work for other isolates is started from top-level functions, so that
// the closures sent to them cannot capture the store.

Future<Map<String, _Stamp>> _runStamps(String root) =>
    Isolate.run(() => _sessionFileStamps(root));

Future<List<SessionInfo>> _runScan(List<String> paths) =>
    Isolate.run(() => _scanSessions(paths));

Future<List<Exchange>> _runExchanges(SessionInfo session, int count) =>
    Isolate.run(() => _exchanges(session, count));

Future<List<RewindPoint>> _runRewindPoints(String path) =>
    Isolate.run(() => _rewindPoints(path));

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

  /// A slash command or shell escape that Claude said nothing to, such as
  /// `/clear`.
  bool get isBareCommand =>
      _isCommandText(prompt.text) &&
      !replies.any((e) => e.kind == EntryKind.assistant);
}

/// Whether [text] is a slash command or a shell escape.
bool _isCommandText(String text) =>
    text.startsWith('/') || text.startsWith('! ');

/// The [count] latest exchanges of [session], the oldest first.
///
/// A transcript can be many megabytes, most of them pictures that tools
/// gave back, so it is read from its end and only as far back as it takes.
List<Exchange> _exchanges(SessionInfo session, int count) {
  final Uint8List bytes;
  try {
    bytes = File(session.path).readAsBytesSync();
  } on FileSystemException {
    return []; // Unreadable file: leave it out.
  }
  final reader = _TranscriptReader(bytes);
  for (var wanted = count; ;) {
    reader.read(wanted);
    final conversation = ConversationBuilder();
    for (final json in reader.messages.reversed) {
      if (json['type'] == 'user') {
        conversation.addUser(json);
      } else {
        conversation.addAssistant(json);
      }
    }
    final exchanges = <Exchange>[];
    for (final entry in conversation.entries) {
      if (entry.kind == EntryKind.user) {
        exchanges.add(Exchange(session, entry));
      } else if (exchanges.isNotEmpty) {
        exchanges.last.replies.add(entry);
      }
    }
    exchanges.removeWhere((e) => e.isBareCommand);
    if (exchanges.length >= count || reader.atStart) {
      return exchanges.sublist(
        exchanges.length > count ? exchanges.length - count : 0,
      );
    }
    // Some of the prompts were bare commands: read further back for as
    // many more.
    wanted = reader.prompts + count - exchanges.length;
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
class _TranscriptReader {
  _TranscriptReader(this._bytes) : _end = _bytes.length;

  final Uint8List _bytes;

  /// Where the part of the file that is not read yet ends.
  int _end;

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
    while (_end > 0 && (prompts < wanted || _passed != null)) {
      final start = _bytes.lastIndexOf(0x0A, _end - 1) + 1;
      final line = _markedLine(_bytes, start, _end);
      _end = start - 1;
      if (line.kinds & (_userLine | _assistantLine | _chainLine) == 0) continue;
      final json = _decodeLine(_bytes, line);
      if (json != null && json['isSidechain'] != true) _add(json);
    }
    // The line that was followed is not in the file, so nothing shows that
    // what was passed was left behind.
    if (_end <= 0) _keepPassed();
  }

  void _add(Map<String, dynamic> json) {
    final type = json['type'];
    final shown =
        (type == 'user' || type == 'assistant') && json['isMeta'] != true;
    final id = json['uuid'];
    final passed = _passed;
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
      if (_passedPrompts == 0) _keepPassed();
      _passed = null;
      _passedPrompts = 0;
    } else if (_follows != null && id != _follows) {
      _passed = [];
      if (shown) _keep(json, _passed!);
      return;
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
/// that a rewind has left behind.
List<RewindPoint> _rewindPoints(String path) {
  final Uint8List bytes;
  try {
    bytes = File(path).readAsBytesSync();
  } on FileSystemException {
    return [];
  }
  // 1 << 62 prompts are more than a file has.
  final reader = _TranscriptReader(bytes)..read(1 << 62);
  final points = <RewindPoint>[];
  // Whether Claude said anything to the last of the points.
  var answered = true;
  // A slash command or shell escape that Claude said nothing to is not
  // shown on the page, and is not offered either.
  void dropBareCommand() {
    if (answered || points.isEmpty) return;
    if (_isCommandText(points.last.text)) points.removeLast();
  }

  for (final json in reader.messages.reversed) {
    if (json['type'] == 'assistant') {
      final message = ConversationBuilder()..addAssistant(json);
      answered |= message.entries.any((e) => e.kind == EntryKind.assistant);
      continue;
    }
    final id = json['uuid'];
    final parent = json['parentUuid'];
    final message = ConversationBuilder()..addUser(json);
    final prompt = message.entries
        .where((e) => e.kind == EntryKind.user)
        .firstOrNull;
    if (prompt == null || id is! String) continue;
    dropBareCommand();
    answered = false;
    points.add(
      RewindPoint(
        id: id,
        parent: parent is String ? parent : null,
        text: prompt.text,
        time: prompt.time,
        images: prompt.images.length,
      ),
    );
  }
  dropBareCommand();
  return points;
}

/// Whether the message [json] starts an exchange.
bool _isPrompt(Map<String, dynamic> json) {
  if (json['type'] != 'user') return false;
  final message = ConversationBuilder()..addUser(json);
  return message.entries.any((e) => e.kind == EntryKind.user);
}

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

List<SessionInfo> _scanSessions(List<String> paths) {
  final sessions = <SessionInfo>[];
  for (final path in paths) {
    try {
      final info = _scanSession(File(path));
      if (info != null) sessions.add(info);
    } on FileSystemException {
      // Unreadable file: leave it out.
    }
  }
  return sessions;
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
    _chainLine = 16;
final _markers = {
  // Every line of a conversation's chain has this, whatever its type.
  ascii.encode('"parentUuid":'): _chainLine,
  ascii.encode('"type":"user"'): _userLine,
  ascii.encode('"type":"assistant"'): _assistantLine,
  ascii.encode('"type":"ai-title"'): _titleLine,
  ascii.encode('"type":"custom-title"'): _titleLine,
  ascii.encode('"cwd":"'): _cwdLine,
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
  if (next != 0x74 /* t */ && next != 0x63 /* c */ && next != 0x70 /* p */ ) {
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
bool _isOwnMessage(Map<String, dynamic> json) => switch (json['type']) {
  'assistant' => json['isSidechain'] != true,
  'user' => json['isMeta'] != true && json['isSidechain'] != true,
  _ => false,
};

/// Pulls the title and working directory out of a session file.
SessionInfo? _scanSession(File file) {
  final bytes = file.readAsBytesSync();
  final lines = _markedLines(bytes);

  String? cwd, aiTitle, customTitle, firstPrompt, firstCommand;
  var hasConversation = false;
  for (final line in lines) {
    // The title can be set anywhere and its last setting counts. The rest is
    // settled early in the file: the directory by the first line that names
    // one, the prompt by the first one typed.
    final wanted =
        _titleLine |
        (cwd == null ? _cwdLine : 0) |
        (firstPrompt == null ? _userLine : 0);
    if (line.kinds & wanted == 0) continue;
    final json = _decodeLine(bytes, line);
    if (json == null) continue;
    if (cwd == null && json['cwd'] is String) cwd = json['cwd'] as String;

    switch (json['type']) {
      case 'ai-title':
        if (json['aiTitle'] is String) aiTitle = json['aiTitle'] as String;
      case 'custom-title':
        if (json['customTitle'] is String) {
          customTitle = json['customTitle'] as String;
        }
      case 'user':
        if (!_isOwnMessage(json)) continue;
        hasConversation = true;
        if (firstPrompt != null) continue;
        final message = ConversationBuilder()..addUser(json);
        final text = message.entries
            .where((e) => e.kind == EntryKind.user && e.text.isNotEmpty)
            .map((e) => e.text)
            .firstOrNull;
        // A typed prompt names the session better than a slash command such
        // as /clear, so keep looking past commands.
        if (text != null && text.startsWith('/')) {
          firstCommand ??= text;
        } else {
          firstPrompt = text;
        }
    }
  }
  if (!hasConversation) return null;

  // The last message is found from the end of the file.
  DateTime? lastActivity;
  for (final line in lines.reversed) {
    if (line.kinds & (_userLine | _assistantLine) == 0) continue;
    final json = _decodeLine(bytes, line);
    if (json == null || !_isOwnMessage(json)) continue;
    lastActivity = messageTime(json);
    if (lastActivity != null) break;
  }

  final name = file.uri.pathSegments.last;
  var title =
      customTitle ?? aiTitle ?? firstPrompt ?? firstCommand ?? '(no prompt)';
  title = oneLine(title).trim();
  if (title.length > 120) title = '${title.substring(0, 120)}…';
  return SessionInfo(
    id: name.substring(0, name.length - '.jsonl'.length),
    path: file.path,
    title: title,
    projectDir:
        cwd ?? file.parent.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
    // Not the file's modification time: Claude Code rewrites old transcripts
    // (on resume or upgrade, say) without anything having been said.
    lastActivity: lastActivity ?? file.lastModifiedSync(),
  );
}
