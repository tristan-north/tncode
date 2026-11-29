import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'paths.dart';

/// The process that passes messages between the app and the Claude Agent
/// SDK. What is sent and what comes back is described at the top of
/// `sidecar/sidecar.mjs`.
abstract interface class Sidecar {
  void send(Map<String, Object?> message);

  /// Stops the process. Nothing is heard of it afterwards.
  void kill();
}

/// Starts a [Sidecar]. Each message of it goes to [onMessage]. [onExit] is
/// called with the reason if it stops without having been killed. Throws a
/// [SidecarException] if it cannot be started.
typedef StartSidecar = Future<Sidecar> Function({
  required void Function(Map<String, dynamic>) onMessage,
  required void Function(String) onExit,
});

class SidecarException implements Exception {
  SidecarException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The sidecar itself: `sidecar/sidecar.mjs`, run by the `node` on PATH. The
/// two exchange lines of JSON over its stdin and stdout, and its stderr is
/// its log, which is passed on to the app's.
class NodeSidecar implements Sidecar {
  NodeSidecar._(this._process);

  static Future<Sidecar> start({
    required void Function(Map<String, dynamic>) onMessage,
    required void Function(String) onExit,
  }) async {
    final script = sidecarScript();
    if (script == null) {
      throw SidecarException(
        'Cannot find sidecar/sidecar.mjs above the app. '
        'Set TNCODE_SIDECAR to where it is.',
      );
    }
    final Process process;
    try {
      process = await Process.start('node', [script]);
    } on ProcessException catch (error) {
      throw SidecarException('Could not start node: ${error.message}');
    }
    final sidecar = NodeSidecar._(process);

    final messages = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          final Object? message;
          try {
            message = jsonDecode(line);
          } on FormatException {
            return;
          }
          if (message is Map<String, dynamic> && !sidecar._killed) {
            onMessage(message);
          }
        });
    String? lastLog;
    final logs = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          if (line.trim().isNotEmpty) lastLog = line.trim();
          stderr.writeln(line);
        });
    // The exit is told after the last of what the process wrote.
    Future.wait([messages.asFuture<void>(), logs.asFuture<void>()])
        .then((_) => process.exitCode)
        .then((code) {
          if (sidecar._killed) return;
          onExit(lastLog == null ? 'exit code $code' : '$lastLog');
        });
    return sidecar;
  }

  final Process _process;
  bool _killed = false;

  @override
  void send(Map<String, Object?> message) {
    if (_killed) return;
    try {
      _process.stdin.writeln(jsonEncode(message));
    } on StateError {
      // The process has gone, which its exit tells.
    }
  }

  @override
  void kill() {
    _killed = true;
    _process.kill();
  }
}
