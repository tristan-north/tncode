import 'dart:convert';
import 'dart:typed_data';

import 'format.dart';

/// The entries of a conversation, made from its messages. A message has the
/// same form in a transcript as when the Agent SDK passes it on, so both are
/// read here.

/// An image attached to a message, with its pixel size when the file format
/// is one we can read it from, so the view can reserve its space before the
/// image has been decoded.
class EntryImage {
  EntryImage(this.bytes, this.width, this.height);

  /// The image that [bytes] are the file of.
  factory EntryImage.of(Uint8List bytes) {
    final size = _imageSize(bytes);
    return EntryImage(bytes, size?.$1, size?.$2);
  }

  final Uint8List bytes;
  final int? width;
  final int? height;
}

/// An entry, named by its session's path and its [Entry.id].
typedef EntryName = (String, String);

enum EntryKind {
  user,
  assistant,
  thinking,
  tool,
  output,
  note,

  /// Why a turn that was sent from the app ended badly.
  problem,
}

class Entry {
  Entry(
    this.kind,
    this.text, {
    required this.id,
    this.time,
    this.images = const [],
    this.toolName,
    this.toolInput,
  });

  /// What tells the entry from the others of its session. It is made from
  /// the id of the message that the entry comes from, so the entry has the
  /// same one whenever and wherever its message is read: in a transcript,
  /// in the same transcript when it has grown, or as the Agent SDK sends it.
  final String id;

  final EntryKind kind;

  /// The message text. For tools this is the one-line summary of the call.
  final String text;
  final DateTime? time;
  final List<EntryImage> images;
  final String? toolName;
  final String? toolInput;
  String? toolResult;
  bool toolError = false;

  /// Whether the call was not made because it was not allowed: by a rule,
  /// by the user, or by whoever answered for the user.
  bool toolDenied = false;

  /// For the call that starts a subagent, what the subagent has said and
  /// done. Only a turn that is under way has these: a transcript keeps them
  /// in a file of their own, which is not read.
  final List<Entry> children = [];

  /// This call with the result that [from] has, as another entry.
  Entry withResultOf(Entry from) =>
      Entry(
          kind,
          text,
          id: id,
          time: time,
          images: images,
          toolName: toolName,
          toolInput: toolInput,
        )
        ..toolResult = from.toolResult
        ..toolError = from.toolError
        ..toolDenied = from.toolDenied
        ..children.addAll(children);
}

const _maxResultChars = 20000;

/// When a message was written.
DateTime? messageTime(Map<String, dynamic> json) {
  final value = json['timestamp'];
  return value is String ? DateTime.tryParse(value)?.toLocal() : null;
}

/// Makes [entries] from the messages of a conversation, given in the order
/// they were written.
class ConversationBuilder {
  /// [scope] goes before the ids of entries whose messages have no id of
  /// their own, to keep them apart from those of another builder.
  ConversationBuilder({this.scope = ''});

  final String scope;
  final entries = <Entry>[];

  /// How many entries have been given an id.
  int _named = 0;

  /// The id of the entry made from the block at [block] of [json]. A message
  /// without an id, which Claude Code does not write, names its entries by
  /// their position in the conversation.
  String _id(Map<String, dynamic> json, int block) {
    final position = _named++;
    final uuid = json['uuid'];
    return uuid is String ? '$uuid/$block' : '$scope#$position';
  }

  /// The tool calls so far, by id, for their results to be added to.
  final _tools = <String, Entry>{};

  /// Has the result of the call with the id [call], which was made before
  /// the messages given here, put on the entry returned. The entry is not
  /// among [entries] and has nothing else of the call.
  Entry awaitResult(String call) =>
      _tools[call] = toolCall(id: call, name: null, input: null);

  /// Where the entries of [json] go: under the call that started the
  /// subagent, for a message of a subagent.
  List<Entry> _target(Map<String, dynamic> json) =>
      _tools[json['parent_tool_use_id']]?.children ?? entries;

  /// Adds a message of either side, or the output of a command.
  void add(Map<String, dynamic> json) {
    if (json['type'] == 'assistant') {
      addAssistant(json);
    } else if (isCommandOutput(json)) {
      addCommandOutput(json);
    } else {
      addUser(json);
    }
  }

  /// Adds what a slash command that Claude Code ran itself said, such as
  /// the findings of /code-review or the model that /model set. The Agent
  /// SDK sends it as a message of Claude's with one block of text and the
  /// same id, so it is shown as that message is, and has its entry's id.
  void addCommandOutput(Map<String, dynamic> json) {
    final content = json['content'];
    if (content is! String) return;
    final text = _commandOutput(content.replaceAll(_reminder, ''));
    if (text.isEmpty) return;
    _target(json).add(
      Entry(
        EntryKind.assistant,
        text,
        id: _id(json, 0),
        time: messageTime(json),
      ),
    );
  }

  /// Adds a message of Claude's: its text, thinking and tool calls.
  void addAssistant(Map<String, dynamic> json) {
    if (isNoteToClaude(json)) return;
    final message = json['message'];
    if (message is! Map) return;
    final content = message['content'];
    if (content is! List) return;
    final time = messageTime(json);
    final entries = _target(json);

    for (final (i, block) in content.indexed) {
      if (block is! Map) continue;
      switch (block['type']) {
        case 'text':
          final text = block['text'];
          if (text is String && text.trim().isNotEmpty) {
            entries.add(
              Entry(
                EntryKind.assistant,
                text.trim(),
                id: _id(json, i),
                time: time,
              ),
            );
          }
        case 'thinking':
          final text = block['thinking'];
          if (text is String && text.trim().isNotEmpty) {
            entries.add(
              Entry(
                EntryKind.thinking,
                text.trim(),
                id: _id(json, i),
                time: time,
              ),
            );
          }
        case 'tool_use':
          final id = block['id'];
          final position = _id(json, i);
          final entry = toolCall(
            id: id is String ? id : position,
            name: block['name'],
            input: block['input'],
            time: time,
          );
          entries.add(entry);
          if (id is String) _tools[id] = entry;
      }
    }
  }

  /// Adds a message of the user's side: what was typed, the output of
  /// commands, and the results of tool calls, which go to their calls.
  void addUser(Map<String, dynamic> json) {
    if (isNoteToClaude(json)) return;
    final message = json['message'];
    final content = message is Map ? message['content'] : null;
    if (content is List) {
      for (final block in content) {
        if (block is! Map || block['type'] != 'tool_result') continue;
        final tool = _tools[block['tool_use_id']];
        if (tool == null) continue;
        tool.toolResult = _toolResultText(block['content']);
        tool.toolError = block['is_error'] == true;
        tool.toolDenied = _denied(json, block['tool_use_id']);
      }
    }

    final time = messageTime(json);
    final (:parts, images: blocks) = _userParts(json);
    List<EntryImage>? images;
    for (final part in parts) {
      // A typed prompt has the images that came with it.
      final own = part.withImages
          ? images ??= [for (final block in blocks) ?_decodeImage(block)]
          : const <EntryImage>[];
      // Nothing is left of a prompt of images when none can be read.
      if (part.kind == EntryKind.user && part.text.isEmpty && own.isEmpty) {
        continue;
      }
      entries.add(
        Entry(
          part.kind,
          part.text,
          id: _id(json, part.block),
          time: time,
          images: own,
        ),
      );
    }
  }
}

/// Whether the message [json] is a note that Claude Code wrote to Claude,
/// such as the size of a picture that a tool gave back. Nobody said it, and
/// it is not shown. A transcript marks it `isMeta` and the Agent SDK
/// `isSynthetic`.
bool isNoteToClaude(Map<String, dynamic> json) =>
    json['isMeta'] == true || json['isSynthetic'] == true;

/// Whether the line [json] of a transcript holds what a slash command that
/// Claude Code ran itself said, such as /code-review or /model. A
/// transcript keeps that in a line of its own, not in a message.
bool isCommandOutput(Map<String, dynamic> json) =>
    json['type'] == 'system' && json['subtype'] == 'local_command';

/// The prompt that the message [json] of the user's side holds, which
/// starts an exchange: its text, and how many images came with it. Null for
/// a message that holds none, such as the results of tool calls.
///
/// The images are counted and not decoded, so this costs little for a
/// message that is mostly pictures.
({String text, int images})? promptOf(Map<String, dynamic> json) {
  final (:parts, :images) = _userParts(json);
  for (final part in parts) {
    if (part.kind != EntryKind.user) continue;
    return (text: part.text, images: part.withImages ? images.length : 0);
  }
  return null;
}

/// A part of a message of the user's side that is shown as an entry: the
/// position of its block, and whether the images of the message go with it.
typedef _UserPart = ({int block, EntryKind kind, String text, bool withImages});

/// What the message [json] of the user's side shows, and the blocks of its
/// images that have a file in them. Both [ConversationBuilder.addUser] and
/// [promptOf] go by this, so they agree on what a prompt is.
({List<_UserPart> parts, List<Map> images}) _userParts(
  Map<String, dynamic> json,
) {
  const nothing = (parts: <_UserPart>[], images: <Map>[]);
  // What a subagent is told is the prompt of the call that started it,
  // which the call shows already.
  if (isNoteToClaude(json) || json['parent_tool_use_id'] is String) {
    return nothing;
  }
  final message = json['message'];
  final content = message is Map ? message['content'] : null;

  // Each text with the position of its block.
  final texts = <(int, String)>[];
  final images = <Map>[];
  if (content is String) {
    texts.add((0, content));
  } else if (content is List) {
    for (final (i, block) in content.indexed) {
      if (block is! Map) continue;
      switch (block['type']) {
        case 'text':
          final text = block['text'];
          if (text is String) texts.add((i, text));
        case 'image':
          final source = block['source'];
          if (source is Map &&
              source['type'] == 'base64' &&
              source['data'] is String) {
            images.add(block);
          }
      }
    }
  }

  if (json['isCompactSummary'] == true) {
    final text = [for (final (_, text) in texts) text].join('\n\n').trim();
    return (
      parts: [(block: 0, kind: EntryKind.note, text: text, withImages: false)],
      images: const [],
    );
  }

  final parts = <_UserPart>[];
  for (final (i, raw) in texts) {
    final shown = _classifyUserText(raw);
    if (shown == null) continue;
    final (kind, text) = shown;
    parts.add((
      block: i,
      kind: kind,
      text: text,
      withImages: kind == EntryKind.user && parts.isEmpty,
    ));
  }
  if (parts.isEmpty && images.isNotEmpty) {
    parts.add((block: 0, kind: EntryKind.user, text: '', withImages: true));
  }
  return (parts: parts, images: images);
}

String? _tag(String text, String tag) {
  final match = RegExp('<$tag>(.*?)</$tag>', dotAll: true).firstMatch(text);
  return match?.group(1)?.trim();
}

final _ansi = RegExp(r'\x1B\[[0-9;?]*[A-Za-z]');
final _reminder = RegExp(
  r'<system-reminder>.*?</system-reminder>',
  dotAll: true,
);

/// Whether the message [json] says that the tool call with id [call], whose
/// result it holds, was not allowed. A transcript says so of the one result
/// in a line, and the Agent SDK of each result by the id of its call.
bool _denied(Map<String, dynamic> json, Object? call) {
  bool rejects(Object? decision) =>
      decision is Map &&
      const ['reject', 'deny'].contains(decision['decision']);
  if (rejects(json['permissionDecision'])) return true;
  final meta = json['tool_result_meta'];
  if (meta is! List) return false;
  return meta.whereType<Map>().any(
    (result) => result['id'] == call && rejects(result['permission_decision']),
  );
}

const _interruptions = {
  '[Request interrupted by user]',
  '[Request interrupted by user for tool use]',
};

/// Turns the raw text of a user turn into the kind and text of what the
/// person actually saw or typed: slash commands, shell escapes and their
/// output are stored wrapped in tags. Null for a turn that is bookkeeping
/// and never appeared on screen.
(EntryKind, String)? _classifyUserText(String raw) {
  final text = raw.replaceAll(_reminder, '').trim();
  if (text.isEmpty || text.startsWith('<local-command-caveat>')) return null;

  final command = _tag(text, 'command-name');
  if (command != null) {
    final args = _tag(text, 'command-args') ?? '';
    return (EntryKind.user, '$command $args'.trim());
  }

  final bashInput = _tag(text, 'bash-input');
  if (bashInput != null) return (EntryKind.user, '! $bashInput');

  if (text.startsWith('<local-command-stdout>') ||
      text.startsWith('<local-command-stderr>') ||
      text.startsWith('<bash-stdout>') ||
      text.startsWith('<bash-stderr>')) {
    final output = _commandOutput(text);
    return output.isEmpty ? null : (EntryKind.output, output);
  }

  // Claude Code writes one of these where Claude was told to stop. A prompt
  // that only starts like them is a prompt.
  if (_interruptions.contains(text)) return (EntryKind.note, 'Interrupted');

  if (text.startsWith('<task-notification>')) {
    return (
      EntryKind.note,
      _tag(text, 'summary') ?? 'Background task finished',
    );
  }

  return (EntryKind.user, text);
}

/// The output of a command, out of the tags that it is stored in.
String _commandOutput(String text) => text
    .replaceAll(RegExp(r'</?(local-command|bash)-std(out|err)>'), '')
    .replaceAll(_ansi, '')
    .trim();

/// The image of a block that [_userParts] gave. Null when its file cannot
/// be read.
EntryImage? _decodeImage(Map block) {
  final Uint8List bytes;
  try {
    bytes = base64Decode((block['source'] as Map)['data'] as String);
  } on FormatException {
    return null;
  }
  return EntryImage.of(bytes);
}

/// Reads the pixel size from a PNG, GIF or JPEG header.
(int, int)? _imageSize(Uint8List b) {
  final data = ByteData.sublistView(b);
  // PNG: signature, then the IHDR chunk holding width and height.
  if (b.length >= 24 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E) {
    return (data.getUint32(16), data.getUint32(20));
  }
  // GIF: "GIF", version, then little-endian width and height.
  if (b.length >= 10 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
    return (data.getUint16(6, Endian.little), data.getUint16(8, Endian.little));
  }
  // JPEG: walk the segments to the start-of-frame one.
  if (b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8) {
    var i = 2;
    while (i + 9 < b.length && b[i] == 0xFF) {
      final marker = b[i + 1];
      final isFrame =
          marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC;
      if (isFrame) return (data.getUint16(i + 7), data.getUint16(i + 5));
      i += 2 + data.getUint16(i + 2);
    }
  }
  return null;
}

/// The entry of a call of the tool called [name] with [input].
///
/// A call is named by its own id, when it has one, and not by that of its
/// message: the id is known as soon as Claude starts to write the call, so
/// the call that is shown while it is written is the call it becomes.
/// [whole] is false for such a call, of whose input only a part has come.
Entry toolCall({
  required String id,
  required Object? name,
  required Object? input,
  DateTime? time,
  bool whole = true,
}) => Entry(
  EntryKind.tool,
  _toolSummary(input, whole: whole),
  id: id,
  time: time,
  toolName: name is String ? name : 'tool',
  toolInput: _toolInputText(input),
);

/// One line that says what a call is for: Claude's own words for it, which
/// the calls of some tools have, such as those that run a command or start
/// a subagent, or else what it is a call on.
///
/// A command or a prompt is long, and is written before the words that say
/// what it is for. So a call that is not [whole] yet is not summed up by
/// either: it has no line until those words come.
String _toolSummary(Object? input, {required bool whole}) {
  if (input is! Map) return '';
  for (final key in [
    'description',
    if (whole) 'command',
    'file_path',
    'pattern',
    'query',
    'url',
    'skill',
    if (whole) 'prompt',
  ]) {
    final value = input[key];
    if (value is String && value.isNotEmpty) {
      return oneLine(value);
    }
  }
  return whole ? input.values.whereType<String>().firstOrNull ?? '' : '';
}

/// What a call shows of its input when it is opened: the command or the
/// prompt as it is, for a call that has one, followed by whatever else was
/// given. The description is left out, being what [_toolSummary] shows.
String _toolInputText(Object? input) {
  const encoder = JsonEncoder.withIndent('  ');
  if (input is! Map) return encoder.convert(input);
  final main = const [
    'command',
    'prompt',
  ].where((key) => input[key] is String).firstOrNull;
  final rest = {
    for (final MapEntry(:key, :value) in input.entries)
      if (key != main && (main == null || key != 'description')) key: value,
  };
  if (main == null) {
    return rest.length == 1 && rest.values.first is String
        ? rest.values.first as String
        : encoder.convert(rest);
  }
  return [
    input[main] as String,
    if (rest.isNotEmpty) encoder.convert(rest),
  ].join('\n\n');
}

String _toolResultText(Object? content) {
  String text;
  if (content is String) {
    text = content;
  } else if (content is List) {
    text = content
        .whereType<Map>()
        .map(
          (b) => switch (b['type']) {
            'text' => b['text'] as String? ?? '',
            'image' => '[image]',
            _ => '',
          },
        )
        .join('\n');
  } else {
    text = '';
  }
  text = text.replaceAll(_ansi, '').trimRight();
  if (text.length > _maxResultChars) {
    final dropped = text.length - _maxResultChars;
    text =
        '${text.substring(0, _maxResultChars)}\n… ($dropped more characters)';
  }
  return text;
}
