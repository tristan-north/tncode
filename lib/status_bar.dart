import 'package:material_ui/material_ui.dart';

import 'format.dart';
import 'git.dart';
import 'theme.dart';
import 'usage.dart';

/// The bar along the bottom of the window. On its left is the branch that
/// is checked out in the project, which opens a menu of the branches to
/// check another out, and beside it whether the files of the project are as
/// they were committed, or how many are not, or that this cannot be told.
/// On its right is how full the context of the session
/// is, and how much of the plan's limits is used: of five hours, of the
/// week, and of the week for the model in use, when the plan has a limit of
/// its own on that model. A click there asks for them again.
class StatusBar extends StatefulWidget {
  const StatusBar({
    super.key,
    required this.projectDir,
    required this.contextUsage,
    required this.plan,
    required this.onRefresh,
    this.openCheckout = Checkout.new,
  });

  /// The directory of the project that is open, if one is.
  final String? projectDir;

  /// How full the context of the session that is shown is, if it is known.
  final ContextUsage? contextUsage;

  /// How much of the plan's limits is used, if it is known.
  final PlanUsage? plan;

  /// Called to have the usage asked for again.
  final VoidCallback onRefresh;

  /// Makes what follows the branch of a directory.
  final Checkout Function(String dir) openCheckout;

  @override
  State<StatusBar> createState() => _StatusBarState();
}

class _StatusBarState extends State<StatusBar> {
  static const _itemHeight = 30.0;

  Checkout? _checkout;
  final _branchKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(StatusBar old) {
    super.didUpdateWidget(old);
    if (old.projectDir != widget.projectDir) {
      _checkout?.dispose();
      _follow();
    }
  }

  @override
  void dispose() {
    _checkout?.dispose();
    super.dispose();
  }

  void _follow() {
    final dir = widget.projectDir;
    _checkout = dir == null ? null : widget.openCheckout(dir)
      ?..addListener(() => setState(() {}));
  }

  /// Opens the menu of branches over the name of the one checked out, and
  /// checks out the one that is picked.
  Future<void> _pickBranch() async {
    final branch = _checkout;
    if (branch == null) return;
    final names = await branch.branches();
    if (!mounted || branch != _checkout || names.isEmpty) return;
    final colors = Theme.of(context).colorScheme;
    final button = _branchKey.currentContext!.findRenderObject() as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final at = button.localToGlobal(Offset.zero, ancestor: overlay);
    final picked = await showMenu<String>(
      context: context,
      color: colors.surfaceBright,
      popUpAnimationStyle: menuAnimation,
      // The menu stands on the name, as far as it has room to: it is put
      // where its height, which is that of its items and the space around
      // them, ends at the top of the name.
      position: RelativeRect.fromRect(
        at.translate(0, -(names.length * _itemHeight + 16)) & button.size,
        Offset.zero & overlay.size,
      ),
      items: [
        for (final name in names)
          PopupMenuItem(
            value: name,
            height: _itemHeight,
            child: Text(
              name,
              style: monoStyle.copyWith(
                fontSize: 12,
                fontWeight: name == branch.name && !branch.detached
                    ? FontWeight.w700
                    : FontWeight.w400,
                color: name == branch.name && !branch.detached
                    ? colors.primary
                    : colors.onSurface,
              ),
            ),
          ),
      ],
    );
    if (picked == null || (picked == branch.name && !branch.detached)) return;
    final refused = await branch.switchTo(picked);
    if (refused == null || !mounted) return;
    // Git says why, and which files are in the way.
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          width: 640,
          duration: const Duration(seconds: 12),
          showCloseIcon: true,
          backgroundColor: colors.surfaceBright,
          closeIconColor: colors.onSurfaceVariant,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Could not switch to $picked',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: colors.error,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                refused,
                maxLines: 12,
                overflow: TextOverflow.ellipsis,
                style: monoStyle.copyWith(
                  fontSize: 11,
                  color: colors.onSurface,
                ),
              ),
            ],
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final name = _checkout?.name;
    final changed = _checkout?.changed;
    // The count is not shown when it cannot be kept right.
    final (label, tip, color) = _checkout?.unwatched ?? false
        ? (
            'not watched',
            'The files of the project could not be watched, '
                'so how many are changed is not known',
            colors.error,
          )
        : switch (changed) {
            0 => ('clean', 'Every file is as it was committed', null),
            1 => (
              '1 changed',
              '1 file is not as it was committed',
              colors.tertiary,
            ),
            _ => (
              '$changed changed',
              '$changed files are not as they were committed',
              colors.tertiary,
            ),
          };
    final usage = widget.contextUsage;
    final plan = widget.plan;
    final ofModel = plan?.ofModel(usage?.model);
    final dim = TextStyle(fontSize: 13, color: colors.onSurfaceVariant);
    // A click on the bar is not one outside the box that a prompt is typed
    // in, which would take the keyboard from it.
    return TextFieldTapRegion(
      child: DefaultTextStyle.merge(
        style: dim,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            children: [
              if (name != null)
                Tooltip(
                  message: _checkout!.detached
                      ? 'No branch is checked out. Check one out'
                      : 'Check out another branch',
                  child: InkWell(
                    key: _branchKey,
                    borderRadius: BorderRadius.circular(4),
                    onTap: _pickBranch,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 2, 0, 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.call_split,
                            size: 15,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 360),
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: monoStyle.copyWith(
                                fontSize: 13,
                                color: colors.onSurface,
                              ),
                            ),
                          ),
                          Icon(
                            Icons.arrow_drop_down,
                            size: 18,
                            color: colors.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (name != null && changed != null)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Tooltip(
                    message: tip,
                    child: Text(label, style: TextStyle(color: color)),
                  ),
                ),
              const Spacer(),
              if (usage != null || plan != null)
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: widget.onRefresh,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 16,
                      children: [
                        if (usage != null)
                          _Used(
                            label: 'Context',
                            percent: usage.percent,
                            tooltip: _contextTooltip(usage),
                          ),
                        if (plan?.fiveHours case final limit?)
                          _Used(
                            label: '5h',
                            bar: true,
                            percent: limit.percent,
                            tooltip: _limitTooltip('the 5 hour limit', limit),
                          ),
                        if (plan?.week case final limit?)
                          _Used(
                            label: 'Week',
                            bar: true,
                            percent: limit.percent,
                            tooltip: _limitTooltip('the weekly limit', limit),
                          ),
                        if (ofModel != null)
                          _Used(
                            label: 'Weekly ${ofModel.name}',
                            bar: true,
                            percent: ofModel.percent,
                            tooltip: _limitTooltip(
                              'the weekly limit on ${ofModel.name}',
                              ofModel,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

String _contextTooltip(ContextUsage usage) {
  final tokens = usage.tokens, window = usage.window, model = usage.model;
  return [
    if (tokens != null && window != null)
      '${_thousands(tokens)} of ${_thousands(window)} tokens of context in use',
    if (model != null) 'The model is $model',
    'Click to ask again',
  ].join('\n');
}

String _limitTooltip(String limit, LimitUsage usage) {
  final resets = usage.resets;
  return [
    '${usage.percent}% of $limit of the plan is used',
    if (resets != null) 'It starts afresh ${_when(resets)}',
    'Click to ask again',
  ].join('\n');
}

/// 1234567 as `1,234,567`.
String _thousands(int number) =>
    '$number'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');

/// A time in the days to come, such as `at 18:10` or `on Sunday at 19:00`.
String _when(DateTime time) {
  const days = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  final clock = hourMinute(time);
  return DateUtils.isSameDay(time, DateTime.now())
      ? 'at $clock'
      : 'on ${days[time.weekday - 1]} at $clock';
}

/// How much of something is used, as its name and a part of 100. The part
/// is drawn to be noticed when little is left.
class _Used extends StatelessWidget {
  const _Used({
    required this.label,
    required this.percent,
    required this.tooltip,
    this.bar = false,
  });

  final String label;
  final int percent;
  final String tooltip;

  /// Whether the part is drawn as a bar that is filled so far, and not
  /// written.
  final bool bar;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = percent >= 90
        ? colors.error
        : percent >= 75
        ? colors.tertiary
        : colors.onSurface;
    if (bar) {
      return Tooltip(
        message: tooltip,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            Text(label),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: SizedBox(
                width: 56,
                height: 6,
                child: LinearProgressIndicator(
                  value: (percent / 100).clamp(0.0, 1.0),
                  color: color,
                  backgroundColor: colors.outlineVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Tooltip(
      message: tooltip,
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(text: '$label '),
            TextSpan(
              text: '$percent%',
              style: monoStyle.copyWith(fontSize: 13, color: color),
            ),
          ],
        ),
      ),
    );
  }
}
