import 'package:material_ui/material_ui.dart';

import 'paths.dart';
import 'sessions.dart';
import 'theme.dart';

/// The bar under the header, with a button for each of [sessions].
class SessionBar extends StatelessWidget {
  const SessionBar({
    super.key,
    required this.sessions,
    required this.current,
    required this.onSelected,
    required this.onNew,
  });

  final List<SessionInfo> sessions;

  /// The path of the session that is open.
  final String? current;
  final ValueChanged<SessionInfo> onSelected;

  /// Called to open a new session in the project of the one that is open.
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      // The button for a new session is as high as the others.
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final session in sessions) ...[
              Expanded(
                child: _SessionButton(
                  session: session,
                  active: session.path == current,
                  onPressed: () => onSelected(session),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Tooltip(
              message: 'New session in this project (Ctrl+Shift+O)',
              child: OutlinedButton(
                onPressed: onNew,
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.onSurfaceVariant,
                  side: BorderSide(color: colors.outlineVariant),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  visualDensity: VisualDensity.standard,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Icon(Icons.add, size: 18),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A button on the session bar: the session's project, in a pill of the
/// project's colour, above the session's title. It is filled in grey when its
/// session is the one shown.
class _SessionButton extends StatelessWidget {
  const _SessionButton({
    required this.session,
    required this.active,
    required this.onPressed,
  });

  final SessionInfo session;
  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = projectColor(session.projectDir);
    return Tooltip(
      message: '${session.title}\n${shortenHome(session.projectDir)}',
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: active ? colors.onSurface : colors.onSurfaceVariant,
          backgroundColor: active ? colors.surfaceContainerHighest : null,
          side: BorderSide(
            color: active ? colors.outline : colors.outlineVariant,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          // The compact density of a desktop would take the padding above
          // and below away.
          visualDensity: VisualDensity.standard,
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        // The buttons share the bar's width equally, and each one's text
        // starts at its left edge.
        child: Align(
          alignment: Alignment.centerLeft,
          heightFactor: 1,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: ShapeDecoration(
                  color: color,
                  shape: const StadiumBorder(),
                ),
                child: Text(
                  projectName(session.projectDir),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle.copyWith(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: colors.surface,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                session.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
