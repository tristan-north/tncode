import 'package:flutter_test/flutter_test.dart';
import 'package:tncode/conversation.dart';

/// A PNG file of one pixel.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
    'WjR9awAAAABJRU5ErkJggg==';

Map<String, dynamic> _user(
  Object content, [
  Map<String, Object?> more = const {},
]) => {
  'type': 'user',
  'uuid': 'u1',
  'message': {'role': 'user', 'content': content},
  ...more,
};

Map<String, Object?> _text(String text) => {'type': 'text', 'text': text};

Map<String, Object?> _image([String data = _png]) => {
  'type': 'image',
  'source': {'type': 'base64', 'media_type': 'image/png', 'data': data},
};

/// What a builder makes of [json] as a prompt, to hold [promptOf] against.
({String text, int images})? _built(Map<String, dynamic> json) {
  final builder = ConversationBuilder()..addUser(json);
  final prompt = builder.entries
      .where((e) => e.kind == EntryKind.user)
      .firstOrNull;
  return prompt == null
      ? null
      : (text: prompt.text, images: prompt.images.length);
}

void main() {
  group('promptOf', () {
    final messages = <String, Map<String, dynamic>>{
      'typed text': _user('Hello'),
      'text in a block': _user([_text('Hello')]),
      'text with images': _user([_text('Look'), _image(), _image()]),
      'images alone': _user([_image()]),
      'a slash command': _user(
        '<command-name>/clear</command-name><command-args></command-args>',
      ),
      'a shell escape': _user('<bash-input>ls</bash-input>'),
      'the output of a command': _user(
        '<local-command-stdout>done</local-command-stdout>',
      ),
      'output and then text, with an image': _user([
        _text('<bash-stdout>out</bash-stdout>'),
        _text('And this'),
        _image(),
      ]),
      'a caveat': _user('<local-command-caveat>x</local-command-caveat>'),
      'a reminder alone': _user('<system-reminder>x</system-reminder>'),
      'a task notification': _user(
        '<task-notification><summary>Done</summary></task-notification>',
      ),
      'where Claude was told to stop': _user([
        _text('[Request interrupted by user]'),
      ]),
      'where Claude was told to stop in a tool call': _user([
        _text('[Request interrupted by user for tool use]'),
      ]),
      'a prompt that starts as that does': _user(
        '[Request interrupted by user] is in my log. Why?',
      ),
      'the result of a tool call': _user([
        {'type': 'tool_result', 'tool_use_id': 't1', 'content': 'out'},
      ]),
      'a note to Claude': _user('[Image: 2x2]', {'isMeta': true}),
      'a note of the SDK': _user('[Image: 2x2]', {'isSynthetic': true}),
      'what a subagent is told': _user('Go', {'parent_tool_use_id': 't1'}),
      'a summary': _user('So far', {'isCompactSummary': true}),
      'no content': {'type': 'user', 'uuid': 'u1'},
    };

    for (final MapEntry(key: name, value: json) in messages.entries) {
      test('agrees with the builder on $name', () {
        expect(promptOf(json), _built(json));
      });
    }

    test('gives the text and counts the images', () {
      expect(promptOf(messages['typed text']!), (text: 'Hello', images: 0));
      expect(promptOf(messages['text with images']!), (
        text: 'Look',
        images: 2,
      ));
      expect(promptOf(messages['images alone']!), (text: '', images: 1));
      expect(promptOf(messages['a slash command']!)!.text, '/clear');
      expect(promptOf(messages['where Claude was told to stop']!), isNull);
      expect(
        promptOf(messages['where Claude was told to stop in a tool call']!),
        isNull,
      );
      expect(
        promptOf(messages['a prompt that starts as that does']!)!.text,
        '[Request interrupted by user] is in my log. Why?',
      );
      expect(promptOf(messages['the result of a tool call']!), isNull);
      expect(promptOf(messages['a note to Claude']!), isNull);
      expect(promptOf(messages['a summary']!), isNull);
    });

    test('does not decode the images', () {
      // The builder cannot read this one, and leaves it out.
      final json = _user([_text('Look'), _image('not base64!')]);
      expect(promptOf(json), (text: 'Look', images: 1));
      expect(_built(json), (text: 'Look', images: 0));
    });
  });

  test('the builder leaves out a note to Claude, of either side', () {
    final builder = ConversationBuilder()
      ..addUser(_user('A note', {'isMeta': true}))
      ..addAssistant({
        'type': 'assistant',
        'isMeta': true,
        'message': {
          'content': [_text('Another')],
        },
      });
    expect(builder.entries, isEmpty);
  });
}
