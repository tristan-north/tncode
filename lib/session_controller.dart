import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'agent.dart';
import 'conversation.dart';
import 'live_turn.dart';
import 'one_at_a_time.dart';
import 'paths.dart';
import 'rewind.dart';
import 'sessions.dart';

/// How many prompts, with their replies, the page shows.
const _exchangeCount = 10;

/// How many sessions the session bar offers.
const _sessionCount = 8;

/// What a load put on the page.
enum Loaded {
  /// The first exchanges since the app started.
  first,

  /// The exchanges of another session than the one that was shown.
  switched,

  /// Changed exchanges of the session that was shown, in its transcript or
  /// in what Claude is saying to a prompt sent from here.
  updated,
}

/// A row of the list of the page.
sealed class PageRow {
  const PageRow(this.key);

  /// What tells the row from the others that are shown. A row keeps it for
  /// as long as it is shown, and one that takes the place of another, as a
  /// message does of what had come of it while Claude wrote it, has the key
  /// of that one.
  final String key;
}

/// What stands above the entries of an [exchange].
final class HeadingRow extends PageRow {
  HeadingRow(this.exchange) : super('heading ${exchange.prompt.id}');

  final Exchange exchange;
}

final class EntryRow extends PageRow {
  const EntryRow(this.entry, super.key);

  final Entry entry;
}

/// What shows that Claude is at work on [turn], under the last entry of
/// its exchange. The row stays when the work is done, with nothing in it,
/// so that the room it took is given up over a moment and not at once.
final class WorkingRow extends PageRow {
  const WorkingRow(this.turn) : super('working');

  final LiveTurn turn;
}

/// Which session is open and what of it the page shows. It reads the
/// sessions when it is made and again whenever a transcript changes, and
/// shows the turn of [agent] as it comes.
class SessionController extends ChangeNotifier implements Rewinder {
  /// Reads the transcripts under [root], which is [claudeProjectsDir] unless
  /// another directory is given.
  SessionController({
    String? root,
    this.onlySession,
    this.startProject,
    this.startNew = false,
    this.agent,
    this.onLoaded,
    this.onProblem,
  }) : _store = SessionStore(root: root) {
    _watcher = SessionWatcher(_scheduleLoad, root: root);
    agent?.addListener(_agentChanged);
    _load();
  }

  /// The one session to offer: `latest`, or the start of its id. Null to
  /// offer them all.
  final String? onlySession;

  /// The name of the project whose latest session to open at. Null for the
  /// session with the latest message.
  final String? startProject;

  /// Whether to open at a new session of the project that would be opened
  /// at, and not at a session that it has.
  final bool startNew;

  /// What sends prompts to Claude. Null when the sessions are only read.
  final Agent? agent;

  /// Called when [exchanges] have changed, after the listeners and before
  /// the page is built again.
  final void Function(Loaded)? onLoaded;

  /// Called with the reason when what was asked for cannot be shown.
  final void Function(String)? onProblem;

  final SessionStore _store;
  late final SessionWatcher _watcher;
  Timer? _loadTimer;
  bool _disposed = false;

  /// Loads the sessions. When a transcript changed while a load was under
  /// way, they are loaded again after it.
  late final OneAtATime _load = OneAtATime(
    _loadNow,
    again: () {
      // A rewind is shown at once.
      if (_rewound && !_disposed) {
        _load();
      } else {
        _scheduleLoad();
      }
    },
  );

  /// The latest exchanges of the session that is shown: those that its
  /// transcript holds, with the turn of [agent] among them if it is of this
  /// session. Null until the first load is done.
  List<Exchange>? get exchanges => _exchanges == null ? null : _shown;
  List<Exchange> _shown = const [];

  /// The latest exchanges that the transcript of the session holds.
  List<Exchange>? _exchanges;

  /// Why the sessions could not be read, if they could not.
  Object? get error => _error;
  Object? _error;

  /// The sessions on the session bar: those with the latest messages, the
  /// latest first.
  List<SessionInfo> get sessions => _sessions;
  List<SessionInfo> _sessions = const [];

  /// The path of the session that was asked for. The one whose prompts are
  /// shown is another until the load that follows [selectSession] is done.
  String? get session => _session;
  String? _session;

  /// The path of the session whose prompts are shown, which is the first
  /// part of the name of each of its entries.
  String? get shownSession => _shownSession;
  String? _shownSession;

  /// What to know of the session that is shown: that a rewind of it was
  /// dropped. Null when there is nothing, and from when the next prompt is
  /// sent or another session is shown.
  String? get notice => _notice;
  String? _notice;

  /// Every project, by directory, the one with the latest message first.
  List<String> get projects => _projects;
  List<String> _projects = const [];

  /// The directory of the project that the session asked for belongs to.
  /// That session is not on the bar yet when it has just been picked by its
  /// project.
  String? get project => _info(_session)?.projectDir;

  /// The sessions that were made here with [newSession] and whose
  /// transcripts have not been read, the latest first: one has none until
  /// Claude Code has had its first prompt.
  final _drafts = <SessionInfo>[];

  /// The paths of the [_drafts] that something is typed in, which are kept
  /// when another session is picked.
  final _typed = <String>{};

  bool _isDraft(SessionInfo? session) =>
      _drafts.any((d) => identical(d, session));

  /// Says whether something is typed, or an image attached, in the box of
  /// [session]. A new session that nothing was sent in is kept while it
  /// has.
  void setTyped(String? session, bool typed) {
    if (session == null) return;
    if (typed) {
      _typed.add(session);
    } else {
      _typed.remove(session);
    }
  }

  /// Lets go of each new session that nothing was sent or typed in, other
  /// than the one at [keep].
  void _dropUnused({String? keep}) {
    _drafts.removeWhere(
      (d) =>
          d.path != keep &&
          !_typed.contains(d.path) &&
          agent?.turnFor(d.path) == null,
    );
  }

  /// The paths of the sessions that were made here. They are offered
  /// whichever one [onlySession] names.
  final _made = <String>{};

  /// Whether the session that is shown is a new one, with no prompt yet.
  bool get isNew {
    final shown = _shownInfo;
    return _isDraft(shown) && agent?.turnFor(shown!.path) == null;
  }

  /// The session at [path]: the one whose transcript was read, or else the
  /// one made here that has none yet.
  SessionInfo? _info(String? path) =>
      _store.sessions.where((s) => s.path == path).firstOrNull ??
      _drafts.where((d) => d.path == path).firstOrNull;

  /// A session that is yet to be started, in the project of [sibling]. Its
  /// id is made up here and given to Claude Code with its first prompt, so
  /// where its transcript will be is known from the start: beside that of
  /// [sibling].
  SessionInfo _draftBeside(SessionInfo sibling) {
    final id = randomUuid();
    final draft = SessionInfo(
      id: id,
      path: '${File(sibling.path).parent.path}/$id.jsonl',
      title: 'New session',
      projectDir: sibling.projectDir,
      lastActivity: DateTime.now(),
    );
    _made.add(draft.path);
    return draft;
  }

  /// Opens a new session in the project of the one that is open. It has no
  /// prompts, and Claude Code knows nothing of it until the first is sent.
  /// One that is left with nothing sent or typed in it is gone.
  void newSession() {
    final current = _info(_session);
    if (current == null) return;
    // A new session with nothing sent is open as it is.
    if (_isDraft(current) && agent?.turnFor(current.path) == null) return;
    _dropUnused();
    final draft = _draftBeside(current);
    _drafts.insert(0, draft);
    _session = draft.path;
    notifyListeners();
    _load();
  }

  /// What the entries shown must contain, in lower case. Empty to show them
  /// all.
  String get query => _query;
  String _query = '';
  set query(String value) {
    value = value.trim().toLowerCase();
    if (value == _query) return;
    _query = value;
    _updateRows();
    notifyListeners();
  }

  /// What the list shows: each [Exchange] that has entries passing [query],
  /// as its heading, followed by those entries, and by the row that shows
  /// that Claude is at work if it is the exchange of the turn of [agent].
  List<PageRow> get rows => _rows;
  List<PageRow> _rows = const [];

  /// The key of the row of each entry of the [exchanges], by the entry's
  /// id.
  Map<String, String> _keys = const {};

  /// How many of the [rows] are entries.
  int get entryCount => _entryCount;
  int _entryCount = 0;

  /// Which collapsible entries are open, by name: a reload makes new
  /// entries for a session that has changed, and the transcript comes to
  /// hold the entries of a turn. Each keeps its name.
  final _expanded = <EntryName>{};

  /// The name of [entry], which must be one of the [exchanges].
  EntryName nameOf(Entry entry) => (_shownSession!, entry.id);

  bool isOpen(Entry entry) => _expanded.contains(nameOf(entry));

  /// Opens a collapsible entry, or closes it if it is open.
  void toggle(Entry entry) {
    final name = nameOf(entry);
    if (!_expanded.remove(name)) _expanded.add(name);
    notifyListeners();
  }

  void selectSession(SessionInfo session) {
    if (session.path == _session) return;
    // A new session that nothing was sent or typed in is not kept. One that
    // has its first prompt stays on the bar until its transcript is read.
    _dropUnused(keep: session.path);
    _session = session.path;
    notifyListeners();
    _load();
  }

  /// Opens the latest session of [project].
  void selectProject(String project) {
    if (project == this.project) return;
    final latest = _store.sessions
        .where((s) => s.projectDir == project)
        .firstOrNull;
    if (latest != null) selectSession(latest);
  }

  /// Whether [send] can be used: a session is shown and Claude is not at
  /// work on the prompt before of it.
  bool get canSend =>
      agent != null &&
      !agent!.busyIn(_shownSession) &&
      _shownInfo != null &&
      !_disposed;

  SessionInfo? get _shownInfo => _info(_shownSession);

  /// Sends [text] to Claude as the next prompt of the session that is shown,
  /// with [images], which are PNG files.
  void send(String text, {List<Uint8List> images = const []}) {
    final session = _shownInfo;
    if (!canSend || session == null) return;
    _notice = null;
    // A session that was rewound goes on from where it was rewound to,
    // until its transcript shows that it has.
    agent!.send(
      session,
      text,
      images: images,
      resumeAt: _store.resumeAt(session.path),
      // A first prompt that failed before Claude Code wrote anything is
      // followed by another first prompt.
      fresh: _isDraft(session) && !File(session.path).existsSync(),
    );
  }

  @override
  Future<List<RewindPoint>> rewindPoints() async {
    final session = _shownInfo;
    if (session == null || _isDraft(session)) return const [];
    return _store.rewindPoints(session);
  }

  @override
  String? rewind(RewindPoint point) {
    final session = _shownInfo;
    final agent = this.agent;
    if (session == null || agent == null) return 'No session is shown';
    if (!canSend) return 'Claude is at work in this session';
    final head = point.parent;
    if (head == null) {
      return 'The conversation cannot be rewound to before the prompt that '
          'it starts with';
    }
    // The prompt that was sent last from here is one of those left behind.
    agent.forget(session.path);
    _store.rewind(session, head);
    _notice = null;
    _rewound = true;
    _load();
    return null;
  }

  /// Whether the session that is shown has been rewound and not read since.
  /// Its transcript is as it was, and is read again for what is left.
  bool _rewound = false;

  /// How long a session that is being written to goes before it is asked
  /// again how full its context is. A Claude Code is started for the asking
  /// when the session has none.
  static const _usageInterval = Duration(minutes: 1);
  Timer? _usageTimer;

  /// Asks how full the context of [session] is, which is the one shown and
  /// has changed: at once when [now], and otherwise when it has not been
  /// asked for a while.
  void _loadUsage(SessionInfo session, {required bool now}) {
    if (now) {
      _usageTimer?.cancel();
      _usageTimer = null;
      agent?.loadUsage(session);
    } else {
      _usageTimer ??= Timer(_usageInterval, () {
        _usageTimer = null;
        refreshUsage();
      });
    }
  }

  /// Asks how full the context of the session that is shown is, and how
  /// much of the plan's limits is used.
  void refreshUsage() {
    final session = _shownInfo;
    // Claude Code has no session to ask about until the first prompt.
    if (session == null || _isDraft(session) || _disposed) return;
    agent?.loadUsage(session);
  }

  void _agentChanged() {
    if (_disposed || _exchanges == null) return;
    _updateRows();
    notifyListeners();
    onLoaded?.call(Loaded.updated);
  }

  @override
  void dispose() {
    _disposed = true;
    agent?.removeListener(_agentChanged);
    _watcher.dispose();
    _loadTimer?.cancel();
    _usageTimer?.cancel();
    super.dispose();
  }

  /// A transcript is written to many times a second while Claude is at
  /// work, so a change is acted on half a second later, together with all
  /// that follow it in that time.
  void _scheduleLoad() {
    if (_disposed) return;
    _loadTimer ??= Timer(const Duration(milliseconds: 500), () {
      _loadTimer = null;
      _load();
    });
  }

  Future<void> _loadNow() async {
    try {
      final changed = await _store.refresh();
      if (_disposed) return;
      final first = _exchanges == null;
      final rewound = _rewound;
      _rewound = false;
      if (!changed && !first && _session == _shownSession && !rewound) return;
      var sessions = _store.sessions;
      // A session named on the command line is shown alone.
      final wanted = onlySession;
      if (wanted != null) {
        final named = wanted == 'latest'
            ? sessions.where((s) => !_made.contains(s.path)).take(1).toList()
            : sessions.where((s) => s.id.startsWith(wanted)).toList();
        if (named.isEmpty) onProblem?.call('no session matches "$wanted"');
        sessions = [
          for (final s in sessions)
            if (named.contains(s) || _made.contains(s.path)) s,
        ];
      }

      // A project named on the command line opens at its latest session.
      var path = _session;
      final named = startProject;
      if (first && named != null) {
        path = sessions
            .where((s) => projectName(s.projectDir) == named)
            .firstOrNull
            ?.path;
        if (path == null) onProblem?.call('no project matches "$named"');
      }
      if (first && startNew) {
        final beside =
            sessions.where((s) => s.path == path).firstOrNull ??
            sessions.firstOrNull;
        if (beside != null) {
          final draft = _draftBeside(beside);
          _drafts.insert(0, draft);
          path = draft.path;
        }
      }
      // A session that was made here is as any other once its transcript
      // is read.
      _drafts.removeWhere((d) => sessions.any((s) => s.path == d.path));
      final drafts = [..._drafts];
      // The session stays the one that was picked, whichever has the latest
      // message, and stays on the bar when eight others have later ones.
      final session =
          sessions.where((s) => s.path == path).firstOrNull ??
          drafts.where((d) => d.path == path).firstOrNull ??
          sessions.firstOrNull;
      // A new session is the latest there is.
      final shown = [...drafts, ...sessions].take(_sessionCount).toList();
      if (session != null && !shown.contains(session)) shown.last = session;
      // What is left of a conversation that was rewound is opened as
      // another one is, at its end.
      final switched = !first && (session?.path != _shownSession || rewound);

      final isDraft = drafts.any((d) => identical(d, session));
      final exchanges = session == null || isDraft
          ? const <Exchange>[]
          : await _store.recentExchanges(session, _exchangeCount);
      if (_disposed) return;
      // Another session was picked meanwhile: the load that follows this
      // one shows it.
      if (!first && _session != _shownSession && _session != session?.path) {
        _load();
        return;
      }

      // Most changes are to sessions that are not the one on the page.
      final before = _exchanges;
      var same =
          !switched && before != null && before.length == exchanges.length;
      for (var i = 0; same && i < exchanges.length; i++) {
        same = identical(before![i], exchanges[i]);
      }
      _exchanges = exchanges;
      _sessions = shown;
      // Sessions come latest first, and so do the projects made from them.
      _projects = {for (final s in sessions) s.projectDir}.toList();
      _session = _shownSession = session?.path;
      agent?.show(_shownSession);
      _error = null;
      if (_store.takeOvertaken(session?.path)) {
        _notice =
            'The rewind was dropped: this conversation has gone on from its '
            'end elsewhere, and the next prompt goes on from there.';
      } else if (switched) {
        _notice = null;
      }
      if (!same) _updateRows();
      notifyListeners();
      if (same) return;
      // Claude Code has no session to ask about until the first prompt.
      if (session != null && !isDraft) {
        _loadUsage(session, now: first || switched);
      }
      onLoaded?.call(
        first
            ? Loaded.first
            : switched
            ? Loaded.switched
            : Loaded.updated,
      );
    } catch (error) {
      if (!_disposed) {
        _error = error;
        notifyListeners();
      }
      onProblem?.call('could not read sessions: $error');
    }
  }

  void _updateRows() {
    bool matches(Entry e) =>
        e.text.toLowerCase().contains(_query) ||
        (e.toolName?.toLowerCase().contains(_query) ?? false) ||
        (e.toolInput?.toLowerCase().contains(_query) ?? false) ||
        (e.toolResult?.toLowerCase().contains(_query) ?? false);
    final rows = <PageRow>[];
    final keys = <String, String>{};
    var entryCount = 0;
    final turn = agent?.turnFor(_shownSession);
    final loaded = _exchanges ?? const <Exchange>[];
    _shown = turn != null ? turn.among(loaded) : loaded;
    for (final exchange in _shown) {
      final entries = <EntryRow>[];
      for (final e in [exchange.prompt, ...exchange.replies]) {
        // An entry keeps the key that it had, and one that is new has the
        // key of what showed it while it was written, if that was seen.
        final written = turn?.writtenAs(e.id);
        final key = keys[e.id] =
            _keys[e.id] ?? (written == null ? e.id : _keys[written] ?? written);
        if (_query.isEmpty || matches(e)) entries.add(EntryRow(e, key));
      }
      if (entries.isEmpty) continue;
      rows
        ..add(HeadingRow(exchange))
        ..addAll(entries);
      if (turn != null && exchange.prompt.id == turn.prompt.id) {
        rows.add(WorkingRow(turn));
      }
      entryCount += entries.length;
    }
    _keys = keys;
    _rows = rows;
    _entryCount = entryCount;
  }
}
