import 'sessions.dart';

/// Rewinds the session that is shown, as `/rewind` does in Claude Code.
abstract interface class Rewinder {
  /// The prompts that the session can be rewound to, the oldest first.
  Future<List<RewindPoint>> rewindPoints();

  /// Rewinds the conversation to before [point] was sent. Returns why that
  /// could not be done, or null when it was.
  String? rewind(RewindPoint point);
}
