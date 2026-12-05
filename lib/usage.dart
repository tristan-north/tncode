// What Claude Code says of how much is used: of the context of a session,
// and of the limits of the plan. Both come from the Agent SDK, through the
// sidecar, as the SDK gives them.

/// How full the context of a session is.
class ContextUsage {
  const ContextUsage({
    required this.percent,
    this.model,
    this.tokens,
    this.window,
  });

  /// How much of [window] is in use, out of 100. It is more than 100 when
  /// the context is over its limit.
  final int percent;

  /// The id of the model that Claude Code would answer the next prompt
  /// with, such as `claude-fable-5-2`, which is the model whose window this
  /// is measured against.
  final String? model;

  /// The tokens in use, and how many the context holds.
  final int? tokens;
  final int? window;

  /// Reads what the SDK's getContextUsage answers. Null when it does not
  /// say how full the context is.
  static ContextUsage? parse(Object? json) {
    if (json is! Map) return null;
    final percent = json['percentage'];
    if (percent is! num) return null;
    final model = json['model'];
    final tokens = json['totalTokens'];
    final window = json['rawMaxTokens'] ?? json['maxTokens'];
    return ContextUsage(
      percent: percent.round(),
      model: model is String ? model : null,
      tokens: tokens is num ? tokens.round() : null,
      window: window is num ? window.round() : null,
    );
  }
}

/// How much of one limit of the plan is used.
class LimitUsage {
  const LimitUsage({required this.percent, this.resets, this.name});

  /// How much of the limit is used, out of 100.
  final int percent;

  /// When the limit starts afresh.
  final DateTime? resets;

  /// For a limit on one model, what the plan calls the model, such as
  /// `Fable`.
  final String? name;

  static LimitUsage? parse(Object? json) {
    if (json is! Map) return null;
    final percent = json['utilization'];
    if (percent is! num) return null;
    final resets = json['resets_at'];
    final name = json['display_name'];
    return LimitUsage(
      percent: percent.round(),
      resets: resets is String ? DateTime.tryParse(resets)?.toLocal() : null,
      name: name is String ? name : null,
    );
  }
}

/// How much of the plan's limits is used, across everything that uses the
/// plan.
class PlanUsage {
  const PlanUsage({this.fiveHours, this.week, this.models = const []});

  /// The limit on five hours of use, and the limit on a week of it.
  final LimitUsage? fiveHours;
  final LimitUsage? week;

  /// The weekly limits that are each on one model.
  final List<LimitUsage> models;

  /// The limit that is on the model with id [model], if there is one: the
  /// one that the plan calls by a name that the id has in it, as
  /// `claude-fable-5-2` has `Fable`.
  LimitUsage? ofModel(String? model) {
    if (model == null) return null;
    final id = model.toLowerCase();
    return models
        .where((limit) => id.contains(limit.name!.toLowerCase()))
        .firstOrNull;
  }

  /// Reads what the SDK's usage method answers. Null when it has no limits
  /// of a plan, as when Claude Code is used with an API key.
  static PlanUsage? parse(Object? json) {
    final limits = json is Map ? json['rate_limits'] : null;
    if (limits is! Map) return null;
    final scoped = limits['model_scoped'];
    return PlanUsage(
      fiveHours: LimitUsage.parse(limits['five_hour']),
      week: LimitUsage.parse(limits['seven_day']),
      models: [
        if (scoped is List)
          for (final limit in scoped.map(LimitUsage.parse))
            if (limit != null && (limit.name ?? '').isNotEmpty) limit,
      ],
    );
  }
}

/// The model and effort level that Claude Code applies in a session, from the
/// SDK's `getSettings`.
class SessionSettings {
  const SessionSettings({this.model, this.effort});

  /// The id of the model in use, such as `claude-opus-5-5`.
  final String? model;

  /// The effort level in use, such as `medium` or `high`. Null when no effort
  /// is applied.
  final String? effort;

  /// Reads what the SDK's `getSettings` answers. Null when it has no applied
  /// settings.
  static SessionSettings? parse(Object? json) {
    final applied = json is Map ? json['applied'] : null;
    if (applied is! Map) return null;
    final model = applied['model'];
    final effort = applied['effort'];
    return SessionSettings(
      model: model is String && model.isNotEmpty ? model : null,
      effort: effort is String && effort.isNotEmpty ? effort : null,
    );
  }
}
