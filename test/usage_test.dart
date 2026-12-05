import 'package:flutter_test/flutter_test.dart';
import 'package:tncode/usage.dart';

void main() {
  test('reads how full the context is', () {
    final usage = ContextUsage.parse({
      'totalTokens': 50130,
      'maxTokens': 1000000,
      'rawMaxTokens': 1000000,
      'percentage': 5,
      'model': 'claude-fable-5-2',
    })!;
    expect(usage.percent, 5);
    expect(usage.tokens, 50130);
    expect(usage.window, 1000000);
    expect(usage.model, 'claude-fable-5-2');

    expect(ContextUsage.parse(null), isNull);
    expect(ContextUsage.parse({'totalTokens': 5}), isNull);
  });

  test('reads the limits of the plan', () {
    final plan = PlanUsage.parse({
      'rate_limits_available': true,
      'rate_limits': {
        'five_hour': {
          'utilization': 17,
          'resets_at': '2026-11-30T07:10:00.317535+00:00',
        },
        'seven_day': {'utilization': 12.4, 'resets_at': null},
        'seven_day_opus': null,
        'model_scoped': [
          {'display_name': 'Fable', 'utilization': 23, 'resets_at': null},
          {'display_name': 'Other', 'utilization': null, 'resets_at': null},
        ],
      },
    })!;
    expect(plan.fiveHours!.percent, 17);
    expect(
      plan.fiveHours!.resets!.toUtc(),
      DateTime.utc(2026, 11, 30, 7, 10, 0, 317, 535),
    );
    expect(plan.week!.percent, 12);
    expect(plan.week!.resets, isNull);
    // A limit that does not say how much of it is used is not one.
    expect(plan.models.single.name, 'Fable');
  });

  test('finds the limit on the model in use, if it has one', () {
    final plan = PlanUsage.parse({
      'rate_limits': {
        'model_scoped': [
          {'display_name': 'Fable', 'utilization': 23},
        ],
      },
    })!;
    expect(plan.fiveHours, isNull);
    expect(plan.ofModel('claude-fable-5-2')!.percent, 23);
    expect(plan.ofModel('claude-opus-5-5'), isNull);
    expect(plan.ofModel(null), isNull);
  });

  test('a plan has no limits when Claude Code says of none', () {
    expect(PlanUsage.parse(null), isNull);
    expect(
      PlanUsage.parse({'rate_limits_available': false, 'rate_limits': null}),
      isNull,
    );
  });

  test('reads the applied model and effort from settings', () {
    final settings = SessionSettings.parse({
      'applied': {'model': 'claude-opus-5-5', 'effort': 'high'},
    })!;
    expect(settings.model, 'claude-opus-5-5');
    expect(settings.effort, 'high');

    final noEffort = SessionSettings.parse({
      'applied': {'model': 'claude-haiku-5-5', 'effort': null},
    })!;
    expect(noEffort.model, 'claude-haiku-5-5');
    expect(noEffort.effort, isNull);

    expect(SessionSettings.parse(null), isNull);
    expect(SessionSettings.parse({'effective': {}}), isNull);
  });
}
