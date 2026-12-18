import 'dart:convert';

import '../../core/utils/date.dart';

/// How long a session may run before the app asks whether it is real, and
/// how much further it must run before it asks again.
///
/// Three hours is longer than any session anyone sits through by accident
/// and short enough that a timer forgotten at lunch is caught the same
/// afternoon.
const Duration kStillGoingInterval = Duration(hours: 3);

/// A session, as the wall clock sees it.
///
/// The timer used to be a counter that a one-second ticker incremented. A
/// ticker only fires while the app is awake, so locking the phone, taking a
/// call or switching apps stopped time: an hour of real work logged as the
/// minute before the screen went dark. And the count lived only in memory,
/// so iOS reclaiming the app mid-session lost the whole thing.
///
/// Kept as two timestamps and a total instead. Elapsed is derived, never
/// accumulated, so nothing has to be running for time to pass.
class SessionClock {
  const SessionClock({
    required this.startedAt,
    this.pausedTotal = Duration.zero,
    this.pausedAt,
    this.taskId,
    this.taskName,
    this.taskSecondsBefore = 0,
    this.confirmedAt = Duration.zero,
    this.pauses = const [],
    this.creditedUntil = const [],
  });

  /// When Start was first pressed.
  final DateTime startedAt;

  /// Everything spent paused before the current pause, if any.
  final Duration pausedTotal;

  /// When the current pause began; null while running.
  final DateTime? pausedAt;

  /// The task the session belongs to, so a restored session knows what it
  /// was for.
  final String? taskId;

  /// The task's name, and the seconds it had logged before this session
  /// began.
  ///
  /// The app needs neither — it has the task list. They are here for the
  /// Live Activity, which runs in its own process with no Firestore and no
  /// network: with these two it can name the session and fill the milestone
  /// ring without asking anybody. Both can be missing, because a session
  /// can start on a cold launch before the task list has arrived.
  final String? taskName;
  final int taskSecondsBefore;

  /// The elapsed reading at which someone last said the session was real.
  ///
  /// A timer left running overnight counts the night, because the clock is
  /// the wall's. Asking "Still going?" is the guard — and this is what
  /// stops it asking again on every glance, without stopping it asking
  /// again later.
  final Duration confirmedAt;

  /// When each finished pause was, oldest first.
  ///
  /// [pausedTotal] says how long was spent paused and not when, which is
  /// all a session ending now needs. "Set end time" ends it earlier, and
  /// then when matters: a pause taken after the chosen end is not part of
  /// the session and used to be taken off it anyway. Both sides that
  /// resume a session — this class and the Lock Screen's intent — add to
  /// the list as they add to the total. A session resumed by a build that
  /// did not has paused time with no place on the clock; see
  /// [loggedUntil].
  final List<PauseSpan> pauses;

  /// Where each part of this session already credited to its task ended,
  /// oldest first. Empty for nearly every session: a session is credited
  /// once, at Stop, and is gone.
  ///
  /// "Stop and sign out" credits the session and KEEPS it when the server
  /// does not answer, so the owner can try again. The time up to that
  /// moment is then on the task (in the list and in Firestore's queue)
  /// under the session's key, and a later Stop under the same key added
  /// nothing: everything worked after the failed save was dropped while
  /// the app said it was logged. So the session remembers how far it has
  /// been credited, and what comes after is credited as a part of its own
  /// (see [creditKey]).
  final List<DateTime> creditedUntil;

  /// The key the part of the session not yet credited goes under: the
  /// session's own (the instant it started) until some of it has been
  /// credited, and after that one that also names where the last credit
  /// ended.
  String get creditKey => creditKeyFrom(creditedUntil.lastOrNull);

  /// The key of the part of the session that begins at [from]; null is the
  /// session's start.
  String creditKeyFrom(DateTime? from) {
    final base = '${startedAt.millisecondsSinceEpoch}';
    return from == null ? base : '$base+${from.millisecondsSinceEpoch}';
  }

  /// The seconds already credited, as [creditedUntil] has it.
  int get creditedSeconds {
    final last = creditedUntil.lastOrNull;
    return last == null ? 0 : loggedUntil(last).inSeconds;
  }

  bool get isPaused => pausedAt != null;

  /// Someone has just said the session is real; do not ask again until it
  /// has run [kStillGoingInterval] further.
  SessionClock confirmedNow(DateTime now) => copyWith(
    confirmedAt: elapsedAt(now),
  );

  /// Whether to ask whether this session is still going.
  ///
  /// A paused session never asks: it is accruing nothing, so there is
  /// nothing to protect against.
  bool shouldAsk(DateTime now) {
    if (isPaused) return false;
    return elapsedAt(now) - confirmedAt >= kStillGoingInterval;
  }

  /// How long this session has run, at [now].
  ///
  /// While paused the answer stops moving: the clock is read at the moment
  /// of the pause, not now.
  Duration elapsedAt(DateTime now) {
    final end = pausedAt ?? now;
    final raw = end.difference(startedAt) - pausedTotal;
    // A clock moved backwards — a timezone change, an NTP correction —
    // must never produce a negative session.
    return raw.isNegative ? Duration.zero : raw;
  }

  SessionClock pause(DateTime now) =>
      isPaused ? this : copyWith(pausedAt: now);

  SessionClock resume(DateTime now) {
    final since = pausedAt;
    if (since == null) return this;
    final waited = now.difference(since);
    // A clock moved backwards cannot subtract time: a negative pause
    // counts as none, and is not recorded as one.
    if (waited <= Duration.zero) return copyWith(clearPausedAt: true);
    return copyWith(
      pausedTotal: pausedTotal + waited,
      clearPausedAt: true,
      pauses: [...pauses, PauseSpan(since, now)],
    );
  }

  /// Everything carries over unless it is named.
  ///
  /// Written out field by field on purpose: this used to drop whatever it
  /// was not asked about, so pausing a session threw away the "Still
  /// going?" confirmation and the prompt fired again the moment it resumed.
  SessionClock copyWith({
    Duration? pausedTotal,
    DateTime? pausedAt,
    bool clearPausedAt = false,
    String? taskName,
    int? taskSecondsBefore,
    Duration? confirmedAt,
    List<PauseSpan>? pauses,
    List<DateTime>? creditedUntil,
  }) => SessionClock(
    startedAt: startedAt,
    pausedTotal: pausedTotal ?? this.pausedTotal,
    pausedAt: clearPausedAt ? null : (pausedAt ?? this.pausedAt),
    taskId: taskId,
    taskName: taskName ?? this.taskName,
    taskSecondsBefore: taskSecondsBefore ?? this.taskSecondsBefore,
    confirmedAt: confirmedAt ?? this.confirmedAt,
    pauses: pauses ?? this.pauses,
    creditedUntil: creditedUntil ?? this.creditedUntil,
  );

  /// The time logged if the session ended at [end].
  ///
  /// The same arithmetic as [elapsedAt] — paused time comes off either way
  /// — so a corrected end time cannot smuggle in a different definition of
  /// how long the work took. But only the paused time BEFORE [end]: start
  /// at 9, pause 12 to 1, "I actually stopped at 11" is two hours' work,
  /// and taking the lunch hour off it logged one.
  ///
  /// Paused time with no place on the clock — [pausedTotal] beyond what
  /// [pauses] accounts for, from a session resumed by a build that kept no
  /// list — comes off in full, as it always did: it cannot be shown to
  /// have happened after [end].
  Duration loggedUntil(DateTime end) {
    var placed = Duration.zero;
    var before = Duration.zero;
    for (final pause in pauses) {
      placed += pause.length;
      before += pause.lengthBefore(end);
    }
    final unplaced = pausedTotal - placed;
    final raw =
        end.difference(startedAt) -
        before -
        (unplaced.isNegative ? Duration.zero : unplaced) -
        _pauseSoFar(end);
    return raw.isNegative ? Duration.zero : raw;
  }

  /// The current pause, counted only up to [end].
  Duration _pauseSoFar(DateTime end) {
    final since = pausedAt;
    if (since == null || !end.isAfter(since)) return Duration.zero;
    return end.difference(since);
  }

  /// The stretches the session was actually running, up to [end], oldest
  /// first.
  ///
  /// Paused time with no place on the clock (see [loggedUntil]) is taken
  /// off the end: it cannot be shown to have happened anywhere else.
  List<(DateTime, DateTime)> _runningUntil(DateTime end) {
    final gaps = <(DateTime, DateTime)>[
      for (final p in pauses) (p.from, p.to),
      if (pausedAt != null && pausedAt!.isBefore(end)) (pausedAt!, end),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final spans = <(DateTime, DateTime)>[];
    var cursor = startedAt;
    var placed = Duration.zero;
    for (final p in pauses) {
      placed += p.length;
    }
    for (final (from, to) in gaps) {
      if (!cursor.isBefore(end)) break;
      if (from.isAfter(cursor)) {
        spans.add((cursor, from.isBefore(end) ? from : end));
      }
      if (to.isAfter(cursor)) cursor = to;
    }
    if (cursor.isBefore(end)) spans.add((cursor, end));

    var unplaced = pausedTotal - placed;
    while (unplaced > Duration.zero && spans.isNotEmpty) {
      final (from, to) = spans.removeLast();
      final length = to.difference(from);
      if (length > unplaced) {
        spans.add((from, to.subtract(unplaced)));
        break;
      }
      unplaced -= length;
    }
    return spans;
  }

  /// The seconds the session ran on each calendar day, between [from] (its
  /// start when null) and [end], keyed by [DayKey], oldest day first.
  ///
  /// A session is credited to the days it was worked on, not the day
  /// somebody stopped it: one paused at 11 at night and stopped the next
  /// morning belongs to last night, and one that ran through midnight
  /// belongs to both days, split at midnight. Days are the phone's local
  /// ones, in the time zone it is in when this is asked.
  ///
  /// Adds up to the whole seconds the stretch ran for; the fraction each
  /// day leaves over goes to the last day.
  Map<String, int> secondsByDay({DateTime? from, required DateTime end}) {
    final ms = <String, int>{};
    for (var (a, b) in _runningUntil(end)) {
      if (from != null && a.isBefore(from)) a = from;
      while (a.isBefore(b)) {
        final local = a.toLocal();
        final midnight = DateTime(local.year, local.month, local.day + 1);
        final stop = midnight.isBefore(b) ? midnight : b;
        final key = DayKey.of(local);
        ms[key] = (ms[key] ?? 0) + stop.difference(a).inMilliseconds;
        a = stop;
      }
    }
    if (ms.isEmpty) return const {};
    final total = ms.values.fold<int>(0, (a, v) => a + v) ~/ 1000;
    final days = <String, int>{
      for (final e in ms.entries)
        if (e.value >= 1000) e.key: e.value ~/ 1000,
    };
    final short = total - days.values.fold<int>(0, (a, v) => a + v);
    if (short > 0) {
      final last = ms.keys.last;
      days[last] = (days[last] ?? 0) + short;
    }
    return days;
  }

  Map<String, dynamic> toMap() => {
    'startedAt': startedAt.millisecondsSinceEpoch,
    'pausedMs': pausedTotal.inMilliseconds,
    if (pausedAt != null) 'pausedAt': pausedAt!.millisecondsSinceEpoch,
    if (taskId != null) 'taskId': taskId,
    if (taskName != null) 'taskName': taskName,
    if (taskSecondsBefore > 0) 'taskSecondsBefore': taskSecondsBefore,
    if (confirmedAt > Duration.zero) 'confirmedMs': confirmedAt.inMilliseconds,
    if (pauses.isNotEmpty) 'pauses': [for (final p in pauses) p.toList()],
    if (creditedUntil.isNotEmpty)
      'credited': [for (final t in creditedUntil) t.millisecondsSinceEpoch],
  };

  static SessionClock? fromMap(Map<String, dynamic>? map) {
    if (map == null) return null;
    final started = map['startedAt'];
    if (started is! int) return null;
    final pausedAt = map['pausedAt'];
    return SessionClock(
      startedAt: DateTime.fromMillisecondsSinceEpoch(started),
      pausedTotal: Duration(
        milliseconds: map['pausedMs'] is int ? map['pausedMs'] as int : 0,
      ),
      pausedAt: pausedAt is int
          ? DateTime.fromMillisecondsSinceEpoch(pausedAt)
          : null,
      taskId: map['taskId'] is String ? map['taskId'] as String : null,
      taskName: map['taskName'] is String ? map['taskName'] as String : null,
      taskSecondsBefore: map['taskSecondsBefore'] is int
          ? map['taskSecondsBefore'] as int
          : 0,
      confirmedAt: Duration(
        milliseconds: map['confirmedMs'] is int
            ? map['confirmedMs'] as int
            : 0,
      ),
      pauses: [
        if (map['pauses'] case final List<dynamic> spans)
          for (final span in spans) ?PauseSpan.fromList(span),
      ],
      creditedUntil: [
        if (map['credited'] case final List<dynamic> ends)
          for (final end in ends)
            if (end is int) DateTime.fromMillisecondsSinceEpoch(end),
      ],
    );
  }

  String encode() => jsonEncode(toMap());

  /// Null for anything that is not a session this app wrote.
  static SessionClock? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? fromMap(decoded) : null;
    } catch (_) {
      return null;
    }
  }
}

/// One finished pause: from the moment it began to the moment it ended.
class PauseSpan {
  const PauseSpan(this.from, this.to);

  final DateTime from;
  final DateTime to;

  Duration get length => to.difference(from);

  /// How much of this pause had happened by [end].
  Duration lengthBefore(DateTime end) {
    if (!end.isAfter(from)) return Duration.zero;
    return (end.isBefore(to) ? end : to).difference(from);
  }

  /// `[fromMs, toMs]`, as `sondr.session` holds it.
  List<int> toList() => [
    from.millisecondsSinceEpoch,
    to.millisecondsSinceEpoch,
  ];

  /// Null for anything that is not a pause: the wrong shape, or one that
  /// ends before it begins.
  static PauseSpan? fromList(Object? raw) {
    if (raw is! List || raw.length != 2) return null;
    final from = raw[0];
    final to = raw[1];
    if (from is! int || to is! int || to <= from) return null;
    return PauseSpan(
      DateTime.fromMillisecondsSinceEpoch(from),
      DateTime.fromMillisecondsSinceEpoch(to),
    );
  }
}
