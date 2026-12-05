final _whitespace = RegExp(r'\s+');

/// [text] with each run of spaces and line breaks made one space.
String oneLine(String text) => text.replaceAll(_whitespace, ' ');

/// [n] in two digits at the least.
String twoDigits(int n) => n.toString().padLeft(2, '0');

/// The time of day of [t], such as `18:05`.
String hourMinute(DateTime t) => '${twoDigits(t.hour)}:${twoDigits(t.minute)}';
