import 'package:flutter/widgets.dart';

/// Whether the keyboard is in a box that text is typed in.
bool get typingInTextField =>
    FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<EditableText>() !=
    null;

extension TextEditing on TextEditingController {
  /// Puts [inserted] where the cursor is, in place of any text that is
  /// selected, and the cursor after it. Without a cursor, it goes at the end.
  void insert(String inserted) {
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: text.length);
    value = TextEditingValue(
      text: text.replaceRange(selection.start, selection.end, inserted),
      selection: TextSelection.collapsed(
        offset: selection.start + inserted.length,
      ),
    );
  }

  /// Makes [whole] all that is in the box, with the cursor at its end.
  void setTextAtEnd(String whole) {
    value = TextEditingValue(
      text: whole,
      selection: TextSelection.collapsed(offset: whole.length),
    );
  }
}
