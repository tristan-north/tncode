import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'agent.dart';
import 'annotation_layer.dart';
import 'annotations.dart';
import 'composer.dart';
import 'entry_widgets.dart';
import 'launch.dart';
import 'notes.dart';
import 'notes_sidebar.dart';
import 'paths.dart';
import 'project_picker.dart';
import 'row_heights.dart';
import 'session_bar.dart';
import 'session_controller.dart';
import 'conversation.dart';
import 'smooth_height.dart';
import 'status_bar.dart';
import 'theme.dart';
import 'working_indicator.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.options});

  final LaunchOptions options;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final SessionController _controller;

  /// What types to Claude.
  final _agent = Agent();
  late final AppLifecycleListener _lifecycle;

  /// False from when the exchanges load until the view has scrolled to its
  /// end.
  bool _atLatest = false;
  bool _searching = false;

  final _annotations = Annotations();

  late final _notes = Notes(widget.options.notes ?? defaultNotesPath());
  bool _showNotes = true;
  final _noteFocus = FocusNode();

  late final _scroll = FollowingScrollController(
    follow: () => _opening || (_follow && _atLatest),
    historyExtent: _measureHistory,
  );

  /// True from when a conversation is put on the page until its list has
  /// settled at its end: the list is put there while it is first laid out,
  /// so the conversation is not seen anywhere else first.
  bool _opening = false;

  /// What the list knows the rows by that were there when the conversation
  /// was put on the page. The list is built from its end: these rows grow
  /// upwards from the bottom of the view, so that only the last of them
  /// are made, and the rows that come later grow downwards from there, so
  /// that no row changes its place in the list when they do.
  Set<String> _historyKeys = const {};
  final _historyKey = GlobalKey();
  final _laterKey = GlobalKey();

  /// How high the rows above the centre of the list are, with the room
  /// over them. The list does not know when they are all out of sight, so
  /// this is what it last knew.
  double? _historyExtent;

  double? _measureHistory() {
    final sliver = _historyKey.currentContext?.findRenderObject();
    final geometry = sliver is RenderSliver ? sliver.geometry : null;
    if (geometry != null && geometry.cacheExtent > 0) {
      _historyExtent = geometry.scrollExtent;
    }
    return _historyExtent;
  }

  /// How high the rows were when they were last laid out, from which the
  /// list guesses how long it is.
  final _heights = RowHeights();

  /// Counts the conversations put on the page. Each has a list of its own.
  int _opened = 0;

  /// The search that the rows shown are of.
  String _query = '';

  /// Whether the view was at its end when it last moved. One that was stays
  /// there while what is under it grows.
  bool _follow = false;

  /// The keys of the rows that were shown at the last load, and those of
  /// them that came with it, with when that was: they grow from nothing if
  /// they are built soon after.
  Set<String> _keys = const {};
  Set<String> _freshKeys = const {};
  DateTime _freshSince = DateTime(0);

  final _searchField = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    final options = widget.options;
    _controller = SessionController(
      onlySession: options.session,
      startProject: options.project,
      startNew: options.newSession,
      agent: _agent,
      onLoaded: _loaded,
      onProblem: options.fail,
    )..addListener(_changed);
    _scroll.addListener(() {
      final position = _scroll.position;
      _follow = position.pixels >= position.maxScrollExtent - 1;
    });
    // A screenshot sends nothing.
    if (options.screenshot == null) _agent.start();
    // The sidecar is stopped with the app. Should the app be killed, the
    // sidecar stops by itself when its input closes.
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        _agent.stop();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _controller.dispose();
    _agent.dispose();
    _scroll.dispose();
    _searchField.dispose();
    _searchFocus.dispose();
    _annotations.dispose();
    _notes.dispose();
    _noteFocus.dispose();
    super.dispose();
  }

  void _changed() {
    // Other rows match another search: they are shown from their end.
    if (_controller.query != _query) {
      _query = _controller.query;
      _open();
      WidgetsBinding.instance.addPostFrameCallback((_) => _opening = false);
    }
    setState(() {});
  }

  /// Has the rows that are now to be shown put on the page as a
  /// conversation that is opened, at its end.
  void _open() {
    _historyKeys = {for (final row in _controller.rows) row.key};
    _opened++;
    _historyExtent = null;
    _opening = _follow = true;
  }

  /// Called before the page is built with what was loaded, so the view is
  /// still where it was.
  void _loaded(Loaded kind) {
    final options = widget.options;
    final first = kind == Loaded.first;
    final keys = {for (final row in _controller.rows) row.key};
    // Not the first rows of a page that had none: a list does not keep a
    // row with no height that it starts with.
    _freshKeys = kind == Loaded.updated && _keys.isNotEmpty
        ? keys.difference(_keys)
        : const {};
    _freshSince = DateTime.now();
    _keys = keys;
    // A view that is at its end stays there as messages arrive; one that
    // has been scrolled back is left where it is. A session opens at its
    // end.
    final follow = switch (kind) {
      Loaded.first => !options.openAtTop,
      Loaded.switched => true,
      Loaded.updated =>
        _scroll.hasClients &&
            (_follow ||
                _scroll.position.pixels >= _scroll.position.maxScrollExtent),
    };
    // The list keeps itself at its end while it is laid out, so there is
    // nothing to do here but say whether it is to.
    if (kind == Loaded.updated) {
      if (follow) _follow = true;
      return;
    }
    _open();
    _opening = _follow = follow;
    // On the first load the list stays hidden until it has settled, so a
    // list that is to open at its top does not flash its end.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!follow) await _scrollToTop();
      _opening = false;
      if (mounted) setState(() => _atLatest = true);
      if (first) options.settled();
    });
  }

  void _openSearch() {
    setState(() => _searching = true);
    _searchFocus.requestFocus();
  }

  void _closeSearch() {
    _searchField.clear();
    _controller.query = '';
    setState(() => _searching = false);
  }

  /// Opens the notes sidebar, if it is closed, and puts the keyboard in the
  /// box that a note is added in.
  void _addNote() {
    setState(() => _showNotes = true);
    _noteFocus.requestFocus();
  }

  /// Sends [text] and [images] to Claude and shows them, wherever the view
  /// was.
  void _send(String text, List<Uint8List> images) {
    _controller.send(text, images: images);
    _follow = true;
  }

  Future<void> _scrollToTop() => _scrollTo((p) => p.minScrollExtent);

  Future<void> _scrollToBottom() => _scrollTo((p) => p.maxScrollExtent);

  /// The list only knows the height of rows it has built, so a far end is
  /// an estimate, which can fall short of or overshoot the real end and is
  /// corrected once the rows there are built: jump until it settles.
  Future<void> _scrollTo(double Function(ScrollPosition) end) async {
    for (var i = 0; i < 20; i++) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      if (i > 0 && position.pixels == end(position)) return;
      _scroll.jumpTo(end(position));
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final project = _controller.project;
    return Scaffold(
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              _openSearch,
          const SingleActivator(LogicalKeyboardKey.keyN, control: true):
              _addNote,
          const SingleActivator(
            LogicalKeyboardKey.keyO,
            control: true,
            shift: true,
          ): _controller.newSession,
          if (_searching)
            const SingleActivator(LogicalKeyboardKey.escape): _closeSearch,
        },
        // A scope, so that the keyboard stays inside the shortcuts when a
        // box lets it go, as a click outside the box does: it goes to the
        // nearest scope, which would otherwise be the route's, above them.
        child: FocusScope(
          autofocus: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Material(
                color: colors.surfaceContainerLow,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [_buildHeader(), if (_searching) _buildSearchBar()],
                ),
              ),
              if (_controller.sessions.isNotEmpty)
                Material(
                  color: colors.surfaceContainerLow,
                  child: SessionBar(
                    sessions: _controller.sessions,
                    current: _controller.session,
                    onSelected: _controller.selectSession,
                    onNew: _controller.newSession,
                  ),
                ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: _buildBody()),
                          if (_controller.session != null)
                            Composer(
                              agent: _agent,
                              session: _controller.session,
                              projectDir: project,
                              canSend: _controller.canSend,
                              onSend: _send,
                              rewinder: _controller,
                              notice: _controller.notice,
                              onTyped: _controller.setTyped,
                            ),
                        ],
                      ),
                    ),
                    if (_showNotes)
                      NotesSidebar(
                        notes: _notes,
                        // Notes made when there are no sessions belong to no
                        // project.
                        project: project ?? '',
                        addFocus: _noteFocus,
                        projectLabel: _controller.projects.isEmpty
                            ? null
                            : ProjectPicker(
                                projects: _controller.projects,
                                current: project ?? '',
                                notes: _notes,
                                onSelected: _controller.selectProject,
                              ),
                      ),
                  ],
                ),
              ),
              Material(
                color: colors.surfaceContainerLow,
                child: StatusBar(
                  projectDir: project,
                  contextUsage: _agent.contextFor(_controller.session),
                  plan: _agent.plan,
                  onRefresh: _controller.refreshUsage,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final colors = Theme.of(context).colorScheme;
    final exchanges = _controller.exchanges;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Icon(
              Icons.forum_outlined,
              size: 16,
              color: colors.onPrimaryContainer,
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Claude Sessions',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
              ),
              Text(
                exchanges == null
                    ? 'Loading…'
                    : 'Latest ${exchanges.length} prompts',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
              ),
            ],
          ),
          const Spacer(),
          ListenableBuilder(
            listenable: _annotations,
            builder: (context, _) {
              final session = _controller.shownSession;
              if (_annotations.countInSession(session) == 0) {
                return const SizedBox.shrink();
              }
              return IconButton(
                tooltip: 'Discard the annotations of this session',
                icon: const Icon(Icons.delete_sweep_outlined, size: 20),
                onPressed: () => _annotations.clearSession(session),
              );
            },
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: 'Search these messages (Ctrl+F)',
            icon: const Icon(Icons.search, size: 20),
            isSelected: _searching,
            onPressed: _searching ? _closeSearch : _openSearch,
          ),
          IconButton(
            tooltip: 'Scroll to top',
            icon: const Icon(Icons.vertical_align_top, size: 20),
            onPressed: _scrollToTop,
          ),
          IconButton(
            tooltip: 'Scroll to bottom',
            icon: const Icon(Icons.vertical_align_bottom, size: 20),
            onPressed: _scrollToBottom,
          ),
          ListenableBuilder(
            listenable: _notes,
            builder: (context, _) {
              final count = _notes.openCount(_controller.project ?? '');
              return IconButton(
                tooltip: _showNotes
                    ? 'Hide the notes'
                    : 'Show the notes (Ctrl+N adds one)',
                // The number of notes to do, while they are out of sight.
                icon: Badge(
                  isLabelVisible: !_showNotes && count > 0,
                  label: Text('$count'),
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  textColor: Theme.of(context).colorScheme.onPrimary,
                  child: const Icon(Icons.checklist, size: 20),
                ),
                isSelected: _showNotes,
                onPressed: () => setState(() => _showNotes = !_showNotes),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBar() {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 10, 10),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _searchField,
              focusNode: _searchFocus,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                hintText: 'Show only messages containing…',
                prefixIcon: Icon(Icons.search, size: 18),
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (value) => _controller.query = value,
            ),
          ),
          const SizedBox(width: 12),
          if (_controller.query.isNotEmpty)
            Text(
              '${_controller.entryCount} matching',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          IconButton(
            tooltip: 'Close search (Esc)',
            icon: const Icon(Icons.close, size: 18),
            onPressed: _closeSearch,
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    final error = _controller.error;
    if (error != null) return _Message('Could not read sessions:\n$error');
    final exchanges = _controller.exchanges;
    if (exchanges == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (exchanges.isEmpty && _controller.isNew) {
      return _Message(
        'A new session in ${shortenHome(_controller.project ?? '')}\n'
        'It starts with the first prompt that is sent.',
      );
    }
    if (exchanges.isEmpty) {
      final root = claudeProjectsDir();
      return _Message(
        root == null
            ? 'Cannot find Claude Code sessions: HOME is not set'
            : 'No prompts found in\n$root',
      );
    }
    final rows = _controller.rows;
    if (rows.isEmpty) {
      return _Message('No messages contain “${_controller.query}”');
    }
    // Rows that have just come grow from nothing.
    final fresh =
        DateTime.now().difference(_freshSince) < SmoothHeight.duration * 3
        ? _freshKeys
        : const <String>{};

    // Rows of a kind are about as high as each other for the text that
    // each has to show, with what is around the text counted as so much
    // text. What is folded shows one line whatever is in it.
    RowSort sortOf(PageRow row) {
      final Entry entry;
      switch (row) {
        case HeadingRow():
          return ('heading', 1);
        case WorkingRow():
          return ('working', 1);
        case EntryRow():
          entry = row.entry;
      }
      final folds = const {EntryKind.tool, EntryKind.note}.contains(entry.kind);
      if (folds && !_controller.isOpen(entry)) {
        return ((entry.kind, 'folded'), 1);
      }
      // A call that is opened shows what went in and what came out.
      final shown = entry.kind == EntryKind.tool
          ? (entry.toolInput ?? '').length + (entry.toolResult ?? '').length
          : entry.text.length;
      return ((entry.kind, entry.images.length), shown + 200);
    }

    (Object, RowSort) measureOf(PageRow row) => (row.key, sortOf(row));

    // The rows up to the last one that was there when the conversation was
    // opened are above the centre of the list, the rest below it.
    var later = 0;
    for (final (i, row) in rows.indexed) {
      if (_historyKeys.contains(row.key)) later = i + 1;
    }

    Widget buildRow(BuildContext context, int i) {
      final row = rows[i];
      final heading = row is HeadingRow;
      final last = i + 1 == rows.length || rows[i + 1] is HeadingRow;
      // An exchange is drawn as one panel, which is made of its rows: the
      // heading rounds the top corners and the last entry the bottom ones.
      const radius = Radius.circular(10);
      final content = Padding(
        padding: EdgeInsets.fromLTRB(14, heading ? 12 : 0, 14, last ? 10 : 0),
        child: switch (row) {
          HeadingRow(:final exchange) => ExchangeHeading(exchange),
          WorkingRow(:final turn) =>
            turn.running
                ? WorkingIndicator(model: turn.model, effort: turn.effort)
                : const SizedBox(width: double.infinity),
          EntryRow(:final entry) => _buildEntry(entry),
        },
      );
      // The list would hand a row what the row before it at its place had
      // kept, were they not told apart: a row that came above the indicator
      // would not be new to it.
      final gap = heading && i > 0 ? 22.0 : 0.0;
      return Center(
        key: ValueKey(row.key),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: conversationMaxWidth),
          child: SmoothHeight(
            fresh: fresh.contains(row.key),
            gap: gap,
            // A row above the centre that is opened keeps its top where it
            // is, as one below the centre does.
            onResize: i < later ? _scroll.resized : null,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainer,
              borderRadius: BorderRadius.vertical(
                top: heading ? radius : Radius.zero,
                bottom: last ? radius : Radius.zero,
              ),
            ),
            // Measured inside what grows, so that a row that has just come
            // counts as what it will be and not as what it is on the way.
            child: MeasuredRow(
              heights: _heights,
              id: row.key,
              sort: sortOf(row),
              above: gap,
              child: content,
            ),
          ),
        ),
      );
    }

    return Opacity(
      opacity: _atLatest ? 1 : 0,
      child: AnnotationLayer(
        board: _annotations,
        scroll: _scroll,
        child: SelectionArea(
          child: CustomScrollView(
            key: ValueKey(_opened),
            controller: _scroll,
            center: _laterKey,
            anchor: 1,
            slivers: [
              SliverPadding(
                key: _historyKey,
                padding: const EdgeInsets.fromLTRB(
                  conversationMargin,
                  12,
                  conversationMargin,
                  0,
                ),
                sliver: SliverList(
                  delegate: MeasuredRowsDelegate(
                    (context, i) => buildRow(context, later - 1 - i),
                    childCount: later,
                    extentAfter: (i) => _heights.extentOf(
                      rows.take(later - 1 - i).map(measureOf),
                    ),
                  ),
                ),
              ),
              SliverPadding(
                key: _laterKey,
                padding: const EdgeInsets.fromLTRB(
                  conversationMargin,
                  0,
                  conversationMargin,
                  12,
                ),
                sliver: SliverList(
                  delegate: MeasuredRowsDelegate(
                    (context, i) => buildRow(context, later + i),
                    childCount: rows.length - later,
                    extentAfter: (i) => _heights.extentOf(
                      rows.skip(later + i + 1).map(measureOf),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEntry(Entry entry) {
    return EntryView(
      entry: entry,
      name: _controller.nameOf(entry),
      open: _controller.isOpen(entry),
      onToggle: () => _controller.toggle(entry),
      annotations: _annotations,
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
