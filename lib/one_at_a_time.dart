/// Work that is asked for time and again and never done twice at once. What
/// is asked for while it is done is done once more after, however many
/// times it was asked for.
class OneAtATime {
  /// Does the work that it is given when called. When it was asked for
  /// while it was done, [again] is called after, to do it later or in
  /// another way, and without [again] it is done once more at once.
  OneAtATime(this._run, {this.again});

  final Future<void> Function() _run;
  final void Function()? again;
  bool _asked = false;

  /// Whether the work is being done.
  bool get running => _running;
  bool _running = false;

  /// Completes when the work that was last started is done.
  Future<void> get done => _done;
  Future<void> _done = Future.value();

  /// Does the work, or has it done again after the work that is being done.
  /// Completes when the work that is then being done is done.
  Future<void> call() {
    if (_running) {
      _asked = true;
      return _done;
    }
    _running = true;
    return _done = _work();
  }

  Future<void> _work() async {
    try {
      await _run();
    } finally {
      _running = false;
      if (_asked) {
        _asked = false;
        (again ?? call)();
      }
    }
  }
}
