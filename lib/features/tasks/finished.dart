import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/date.dart';
import '../../core/utils/duration_format.dart';
import '../photos/collages_repository.dart';
import '../photos/models/collage.dart';
import 'models/task.dart';
import 'session_log.dart';
import 'tasks_providers.dart';

/// Finishing a task: the words, the numbers, and what the rest of the app
/// reads to show finished things.
///
/// A task is finished when its owner says it is done — the book read. It
/// leaves the Tasks menu for the head of Archive and cannot be started
/// until it is picked up again; its photos are kept
/// together as one collage, which may be shared like a milestone. Nothing
/// here needs a record made for it: the numbers come from the seconds the
/// task has always kept by day, the session log where there is one, and
/// the photos it already has. A task from long before build 123 finishes
/// as well as one made today.

/// "7h 43m": a finished task's whole time, as its ring and its row say it.
/// Whole minutes, rounded down; under a minute is "0m".
String formatFinishedTotal(int totalSeconds) =>
    DurationFormat.hm(Duration(seconds: totalSeconds < 0 ? 0 : totalSeconds));

/// "Finished The Hobbit".
String finishedTitle(String taskName) => 'Finished $taskName';

/// "Finish The Hobbit?"
String finishQuestion(String taskName) => 'Finish $taskName?';

/// "Pick up The Hobbit again?"
String pickUpQuestion(String taskName) => 'Pick up $taskName again?';

const String kFinishLabel = 'Finish';
const String kPickUpLabel = 'Pick up';

/// What picking a task up again does, under its question.
const String kPickUpBody = 'It goes back with your tasks, with all its time.';

String _count(int n, String one, String many) => '$n ${n == 1 ? one : many}';

/// "7h 43m over 12 days. It moves to Finished, with its photos kept
/// together." — the confirm sheet's body.
String finishBody({required int totalSeconds, required int days}) {
  final over = days > 0
      ? '${formatFinishedTotal(totalSeconds)} over ${_count(days, 'day', 'days')}. '
      : '';
  return '${over}It moves to Finished, with its photos kept together.';
}

/// "12 days · 9 sessions · 14 photos" — the line under a finished post's
/// title, and, without photos, under a milestone's. A part that is null or
/// zero is left out; with nothing to say the line is null.
String? finishedLine({int? days, int? sessions, int? photos}) {
  final parts = [
    if (days != null && days > 0) _count(days, 'day', 'days'),
    if (sessions != null && sessions > 0)
      _count(sessions, 'session', 'sessions'),
    if (photos != null && photos > 0) _count(photos, 'photo', 'photos'),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// How many sessions a task has taken up to [until].
///
/// The session log is forward-only: it began in a later build than tasks
/// did, so an older task has days of time with no session to its name.
/// Those days each count as one session — the least they can have been —
/// and the log is taken from its own first session on. A day the log
/// covers is never counted twice.
int sessionCountOf(Task task, List<SessionRecord> log, {DateTime? until}) {
  final limit = until?.millisecondsSinceEpoch;
  final mine = [
    for (final r in log)
      if (r.taskId == task.id && r.seconds > 0 && (limit == null || r.at <= limit))
        r,
  ];
  // Several parts of one session are keyed apart; they began at different
  // instants, so each is its own record and is counted as logged.
  String? firstLogged;
  for (final r in mine) {
    final day = DayKey.of(DateTime.fromMillisecondsSinceEpoch(r.at));
    if (firstLogged == null || day.compareTo(firstLogged) < 0) firstLogged = day;
  }
  final untilDay = until == null ? null : DayKey.of(until);
  var before = 0;
  task.secondsByDay.forEach((day, secs) {
    if (secs <= 0) return;
    if (untilDay != null && day.compareTo(untilDay) > 0) return;
    if (firstLogged == null || day.compareTo(firstLogged) < 0) before++;
  });
  return before + mine.length;
}

/// The numbers a task is finished with.
@immutable
class FinishedStats {
  const FinishedStats({
    required this.totalSeconds,
    required this.days,
    required this.sessions,
    this.photos,
  });

  final int totalSeconds;

  /// First day of work to the finish day, both counted.
  final int days;
  final int sessions;

  /// Every photo the task has; null until they have been counted.
  final int? photos;

  /// From what the task already holds: its seconds by day and [log].
  factory FinishedStats.of(
    Task task,
    List<SessionRecord> log, {
    required DateTime at,
    int? photos,
  }) => FinishedStats(
    totalSeconds: task.totalSeconds,
    days: task.daysSpanned(at),
    sessions: sessionCountOf(task, log, until: at),
    photos: photos,
  );

  FinishedStats withPhotos(int? count) => FinishedStats(
    totalSeconds: totalSeconds,
    days: days,
    sessions: sessions,
    photos: count,
  );

  String get ring => formatFinishedTotal(totalSeconds);

  String? get line => finishedLine(days: days, sessions: sessions, photos: photos);

  @override
  bool operator ==(Object other) =>
      other is FinishedStats &&
      other.totalSeconds == totalSeconds &&
      other.days == days &&
      other.sessions == sessions &&
      other.photos == photos;

  @override
  int get hashCode => Object.hash(totalSeconds, days, sessions, photos);

  @override
  String toString() =>
      'FinishedStats($totalSeconds s, $days days, $sessions sessions, $photos photos)';
}

/// Every finished task, archived ones included, newest finish first: the
/// head of the Archive view, and the middle of every list of tasks to
/// choose from (active, then these, then the archived).
final finishedTasksProvider = Provider<List<Task>>((ref) {
  final tasks = [
    for (final t in ref.watch(tasksProvider).value ?? const <Task>[])
      if (t.finished) t,
  ]..sort((a, b) => b.finishedAt!.compareTo(a.finishedAt!));
  return tasks;
});

/// How many tasks are finished: Profile's "finished" figure.
final finishedCountProvider = Provider<int>(
  (ref) => ref.watch(finishedTasksProvider).length,
);

/// The finished moments — one collage record per finished task, and those
/// of tasks picked up again after being shared — newest first. A moment
/// with no photos is still one.
final finishedMomentsProvider =
    FutureProvider.autoDispose<List<Collage>>((ref) async {
  final all = await ref.watch(collageRecordsProvider.future);
  return [for (final c in all) if (c.isFinished) c];
});
