/// One of the questions that Claude asks with its AskUserQuestion tool, to
/// be answered by picking from [options] or in the user's own words.
class Question {
  Question(this.text, this.header, this.options, {required this.multiSelect});

  final String text;

  /// A word or two that names the question.
  final String header;
  final List<({String label, String description})> options;

  /// Whether more than one option can be picked.
  final bool multiSelect;
}

/// The questions of one call of AskUserQuestion, which waits for [answer].
class Questions {
  Questions._(this.request, this._input, this.questions);

  /// Reads the input of a call. Null when there is no question in it that
  /// can be shown.
  static Questions? parse(Object request, Object? input) {
    if (input is! Map<String, dynamic>) return null;
    final asked = input['questions'];
    if (asked is! List) return null;
    final questions = <Question>[];
    for (final question in asked.whereType<Map>()) {
      final text = question['question'];
      final header = question['header'];
      final options = question['options'];
      if (text is! String) continue;
      questions.add(
        Question(text, header is String ? header : '', [
          if (options is List)
            for (final option in options.whereType<Map>())
              if (option['label'] case final String label)
                (
                  label: label,
                  description: switch (option['description']) {
                    final String description => description,
                    _ => '',
                  },
                ),
        ], multiSelect: question['multiSelect'] == true),
      );
    }
    return questions.isEmpty ? null : Questions._(request, input, questions);
  }

  /// What the sidecar calls this request for an answer.
  final Object request;
  final Map<String, dynamic> _input;
  final List<Question> questions;

  /// What to give the tool for [answers], which has the answer to each
  /// question by its text: the label of the option picked, the labels of
  /// several joined with `, `, or the user's own words.
  Map<String, Object?> answer(Map<String, String> answers) => {
    'behavior': 'allow',
    'updatedInput': {..._input, 'answers': answers},
  };
}
