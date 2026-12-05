import 'package:material_ui/material_ui.dart';

import 'commands.dart';
import 'theme.dart';

/// The slash commands that what is typed can be completed to, one to a row,
/// with one of them picked. It scrolls to keep that one in view.
class CommandMenu extends StatefulWidget {
  const CommandMenu({
    super.key,
    required this.commands,
    required this.selected,
    required this.onPick,
  });

  final List<SlashCommand> commands;

  /// The index of the command that is picked.
  final int selected;
  final ValueChanged<SlashCommand> onPick;

  @override
  State<CommandMenu> createState() => _CommandMenuState();
}

class _CommandMenuState extends State<CommandMenu> {
  static const _rowHeight = 28.0;
  static const _rowsShown = 8;
  static const _padding = 4.0;

  final _scroll = ScrollController();

  @override
  void didUpdateWidget(CommandMenu old) {
    super.didUpdateWidget(old);
    // The list has its new length when it has been laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) => _showSelected());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _showSelected() {
    if (!mounted) return;
    revealRow(_scroll, widget.selected, _rowHeight, padding: 2 * _padding);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceBright,
      elevation: 6,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(6),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxHeight: _rowsShown * _rowHeight + 2 * _padding,
        ),
        child: ListView.builder(
          controller: _scroll,
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: _padding),
          itemExtent: _rowHeight,
          itemCount: widget.commands.length,
          itemBuilder: (context, index) => _buildRow(index, colors),
        ),
      ),
    );
  }

  Widget _buildRow(int index, ColorScheme colors) {
    final command = widget.commands[index];
    final dim = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    return InkWell(
      // The keyboard stays in the box that is typed in.
      canRequestFocus: false,
      onTap: () => widget.onPick(command),
      child: Container(
        color: index == widget.selected
            ? colors.primary.withValues(alpha: 0.16)
            : null,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.centerLeft,
        child: Row(
          children: [
            // The descriptions of short names start in one line.
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 190, maxWidth: 420),
              child: Text.rich(
                TextSpan(
                  text: '/${command.name}',
                  children: [
                    if (command.argumentHint.isNotEmpty)
                      TextSpan(
                        text: ' ${command.argumentHint}',
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: monoStyle.copyWith(
                  fontSize: 12,
                  color: index == widget.selected
                      ? colors.primary
                      : colors.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                command.description,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: dim,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Scrolls a list whose rows are all [rowHeight] high, and which has
/// [padding] around them in all, as far as it takes for the row at [index]
/// to be seen.
void revealRow(
  ScrollController scroll,
  int index,
  double rowHeight, {
  double padding = 0,
}) {
  if (!scroll.hasClients) return;
  final position = scroll.position;
  final top = index * rowHeight;
  final bottom = top + rowHeight + padding;
  if (top < position.pixels) {
    scroll.jumpTo(top);
  } else if (bottom > position.pixels + position.viewportDimension) {
    scroll.jumpTo(bottom - position.viewportDimension);
  }
}
