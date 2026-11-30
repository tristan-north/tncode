import 'package:flutter_test/flutter_test.dart';
import 'package:tncode/commands.dart';

void main() {
  test('what is typed of a command is a slash and no space', () {
    expect(commandQuery('/'), '');
    expect(commandQuery('/cle'), 'cle');
    expect(commandQuery('/clear '), isNull);
    expect(commandQuery('/review this'), isNull);
    expect(commandQuery(' /clear'), isNull);
    expect(commandQuery('a/b'), isNull);
    expect(commandQuery(''), isNull);
  });

  test('offers the names that start with what is typed, then the rest', () {
    const commands = [
      SlashCommand(name: 'security-review'),
      SlashCommand(name: 'code-review'),
      SlashCommand(name: 'review'),
      SlashCommand(name: 'clear'),
      SlashCommand(name: 'usage', aliases: ['cost', 'stats']),
    ];
    List<String> names(String query) => [
      for (final command in matchingCommands(commands, query)) command.name,
    ];

    expect(names(''), hasLength(5));
    expect(names('re'), ['review', 'security-review', 'code-review']);
    expect(names('CL'), ['clear']);
    expect(names('co'), ['code-review', 'usage']);
    expect(names('zz'), isEmpty);
  });

  test('reads the commands of the SDK, one for each name', () {
    final commands = SlashCommand.parseAll([
      {'name': 'run', 'description': 'Of the project', 'argumentHint': ''},
      {
        'name': 'run',
        'description': 'Of Claude Code',
        'argumentHint': '<what>',
        'builtin': true,
      },
      {'name': 'run', 'description': 'Of a plugin', 'argumentHint': ''},
      {
        'name': 'usage',
        'aliases': ['cost'],
      },
      {'description': 'No name'},
      'not a command',
    ]);

    expect([for (final c in commands) c.name], ['run', 'usage']);
    expect(commands.first.description, 'Of Claude Code');
    expect(commands.first.argumentHint, '<what>');
    expect(commands.last.description, '');
    expect(commands.last.aliases, ['cost']);
  });
}
