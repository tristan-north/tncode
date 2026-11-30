/// A slash command of Claude Code: one of its own, or a skill or command of
/// the user, the project or a plugin.
class SlashCommand {
  const SlashCommand({
    required this.name,
    this.description = '',
    this.argumentHint = '',
    this.aliases = const [],
  });

  /// The name, without the slash.
  final String name;
  final String description;

  /// What the command takes after its name, such as `<file>`, or nothing.
  final String argumentHint;

  /// Other names that run the same command.
  final List<String> aliases;

  /// The commands in what the sidecar says of them, which is a list of the
  /// SDK's SlashCommand. Where several have one name, the one that the name
  /// runs is kept: Claude Code's own, or else the first.
  static List<SlashCommand> parseAll(List<Object?> list) {
    final commands = <String, SlashCommand>{};
    for (final item in list) {
      if (item is! Map<String, dynamic>) continue;
      final name = item['name'];
      if (name is! String || name.isEmpty) continue;
      if (commands.containsKey(name) && item['builtin'] != true) continue;
      final description = item['description'];
      final hint = item['argumentHint'];
      final aliases = item['aliases'];
      commands[name] = SlashCommand(
        name: name,
        description: description is String ? description : '',
        argumentHint: hint is String ? hint : '',
        aliases: aliases is List ? aliases.whereType<String>().toList() : [],
      );
    }
    return commands.values.toList();
  }
}

/// What is typed of a slash command's name, when [text] is the start of
/// one and nothing more: a slash and then no space. Null otherwise.
String? commandQuery(String text) =>
    RegExp(r'^/(\S*)$').firstMatch(text)?.group(1);

/// The [commands] that [query] can be completed to, in the order they came
/// in: first those with a name that starts with it, then those with a name
/// that it is somewhere in. Capitals do not matter.
List<SlashCommand> matchingCommands(List<SlashCommand> commands, String query) {
  final typed = query.toLowerCase();
  final starting = <SlashCommand>[];
  final holding = <SlashCommand>[];
  for (final command in commands) {
    final names = [
      command.name,
      ...command.aliases,
    ].map((n) => n.toLowerCase());
    if (names.any((name) => name.startsWith(typed))) {
      starting.add(command);
    } else if (names.any((name) => name.contains(typed))) {
      holding.add(command);
    }
  }
  return [...starting, ...holding];
}
