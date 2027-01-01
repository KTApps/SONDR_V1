import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import '../../core/utils/date.dart';
import 'firestore_tasks_repository.dart';
import 'local_tasks_repository.dart';
import 'models/task.dart';
import 'session_log.dart';
import 'task_order.dart';
import 'tasks_repository.dart';

/// The active [TasksRepository]. Firestore when Firebase is ready and selected,
/// otherwise the local in-memory implementation (tests, offline, init failure).
/// Nothing downstream knows or cares which one it is.
final tasksRepositoryProvider = Provider<TasksRepository>((ref) {
  final uid = ref.watch(currentUidProvider);
  if (kUseFirebase && ref.watch(firebaseReadyProvider) && uid != null) {
    return FirestoreTasksRepository(db: FirebaseFirestore.instance, uid: uid);
  }
  return LocalTasksRepository();
});

/// Owns the task list and the mutations the timer screen needs. Async to match
/// the eventual backend; the local repository resolves instantly so no loading
/// state is visible in practice.
class TasksController extends AsyncNotifier<List<Task>> {
  @override
  Future<List<Task>> build() {
    return ref.watch(tasksRepositoryProvider).fetchAll();
  }

  TasksRepository get _repo => ref.read(tasksRepositoryProvider);

  /// Field-level writes: the repository's own, or whole-task ones for a
  /// repository that has nothing finer.
  TaskFieldWrites get _writes {
    final repo = _repo;
    return repo is TaskFieldWrites
        ? repo as TaskFieldWrites
        : WholeTaskWrites(repo);
  }

  /// Creates a task and refreshes the list. Returns the new task.
  ///
  /// An empty name is a caller's mistake, not a task: every entry point trims
  /// and treats nothing-typed as a cancel, so reaching here with one means a
  /// guard upstream has gone. Better to fail loudly than to leave a nameless
  /// pill in the list that cannot be told apart from any other.
  Future<Task> addTask(String name) async {
    if (name.trim().isEmpty) {
      throw ArgumentError.value(name, 'name', 'A task needs a name');
    }
    final task = await _repo.create(name);
    state = AsyncData(await _repo.fetchAll());
    return task;
  }

  /// Calls [taskId] [name], then refreshes the list. Returns whether
  /// anything changed: an empty name, the name it already has, or a task
  /// that is not there is a cancel, not a write.
  Future<bool> renameTask(String taskId, String name) async {
    final value = name.trim();
    if (value.isEmpty) return false;
    final current = state.value ?? await _repo.fetchAll();
    final task = current.where((t) => t.id == taskId).firstOrNull;
    if (task == null || task.name == value) return false;
    await _repo.rename(taskId, value);
    state = AsyncData(await _repo.fetchAll());
    return true;
  }

  /// Archives [taskId] (or restores it), then refreshes the list.
  ///
  /// A no-op when the task is already in that state, so a double tap on the
  /// swipe tray costs nothing. Only the flag is written — never this
  /// phone's copy of the task's hours, which another phone may have added
  /// to since.
  Future<void> setArchived(String taskId, bool archived) async {
    final current = state.value ?? await _repo.fetchAll();
    final task = current.where((t) => t.id == taskId).firstOrNull;
    if (task == null || task.archived == archived) return;
    await _writes.setArchived(taskId, archived);
    state = AsyncData(await _repo.fetchAll());
  }

  /// Removes [taskId]'s document and refreshes the list. The task's photos
  /// and collages are removed by `deleteTask`, which calls this last, so the
  /// list only loses the task once nothing of it is left behind.
  /// Finish [taskId] at [at], or pick it up again with [at] null. The
  /// field only; not a second of its history moves.
  Future<void> setFinished(String taskId, DateTime? at) async {
    final current = state.value ?? await _repo.fetchAll();
    final task = current.where((t) => t.id == taskId).firstOrNull;
    if (task == null || (task.finished && at != null && task.finishedAt == at)) {
      return;
    }
    if (!task.finished && at == null) return;
    final repo = _repo;
    if (repo is TaskFinishWrites) {
      await (repo as TaskFinishWrites).setFinished(taskId, at);
    } else {
      await repo.save(task.finishedAs(at));
    }
    state = AsyncData(await _repo.fetchAll());
  }

  Future<void> finishTask(String taskId, {DateTime? at}) =>
      setFinished(taskId, at ?? DateTime.now());

  Future<void> pickUpTask(String taskId) => setFinished(taskId, null);

  Future<void> deleteTask(String taskId) async {
    await _repo.delete(taskId);
    state = AsyncData(await _repo.fetchAll());
  }

  /// The task [taskId], from the list once there is one.
  ///
  /// For crediting a session, which must not be decided on a list that has
  /// not arrived: a Stop from the Lock Screen can launch the app and reach
  /// here before the first fetch has answered. Waits for that fetch, and
  /// asks once more before believing a task is gone.
  ///
  /// Null only when a list that DID load does not hold the task — it was
  /// deleted. Throws when no list can be had, so the caller keeps the
  /// session rather than crediting nobody.
  Future<Task?> find(String taskId) async {
    Task? pick(List<Task>? tasks) =>
        tasks?.where((t) => t.id == taskId).firstOrNull;

    var tasks = state.value;
    if (tasks == null && state.isLoading) {
      try {
        tasks = await future.timeout(kTaskListWait);
      } catch (_) {
        // Asked again below; that answer is the one that counts.
      }
    }
    final held = pick(tasks);
    if (held != null) return held;
    final fresh = await _repo.fetchAll().timeout(kTaskListWait);
    if (ref.mounted) state = AsyncData(fresh);
    return pick(fresh);
  }

  /// Credit [seconds] to [taskId] on [when]'s day. This is how a session
  /// lands in a task's history.
  ///
  /// The server ADDS the seconds to the day (see [TaskFieldWrites.credit]),
  /// so time another phone logged meanwhile is kept. An addition sent
  /// twice counts twice, so the guard is here: pass the [session] a real
  /// stop is crediting — `Task.sessionKey` of its start — and a session
  /// the task already remembers adds nothing. The session lives on one
  /// phone, and this list is read through Firestore's cache, which holds
  /// this phone's own writes whether or not the server has them yet; so
  /// "already credited" is known here even offline and after a relaunch.
  /// Without a session this adds every time, which is what the debug time
  /// injectors want.
  ///
  /// The list is updated at once, before the write is acknowledged: the
  /// milestone check and everything on screen read the credited figures
  /// straight away.
  ///
  /// [confirmed] waits for the server to acknowledge the write and throws
  /// if it will not — for signing out, which must know. Without it the
  /// write is left to land when it can: offline, an acknowledgement never
  /// comes, and a Stop that waited for one never finished. A failure is
  /// then caught here and the list re-read to say what is true.
  ///
  /// [days] is the same seconds split over the calendar days they were
  /// worked on (by `DayKey`), for a session that did not all happen on
  /// [when]'s day; it replaces [seconds] and [when]'s day when given.
  ///
  /// [applied] is called once the credit is in the list and on its way —
  /// before any wait for the server, and not at all for a session already
  /// credited.
  Future<void> logSeconds(
    String taskId,
    int seconds,
    DateTime when, {
    String? session,
    bool confirmed = true,
    Map<String, int>? days,
    void Function()? applied,
  }) async {
    final byDay = <String, int>{
      for (final e in (days ?? {DayKey.of(when): seconds}).entries)
        if (e.value > 0) e.key: e.value,
    };
    seconds = byDay.values.fold<int>(0, (a, s) => a + s);
    if (seconds <= 0) return;
    final current = state.value ?? await _repo.fetchAll();
    final task = current.where((t) => t.id == taskId).firstOrNull;
    if (task == null) return;
    final writes = _writes;
    final day = byDay.keys.last;
    final already = session != null && task.hasCredited(session);

    final Future<void> write;
    if (already) {
      // Nothing to add. Still written — the session's key again, which
      // changes nothing — because the caller may be waiting for the server
      // to acknowledge the credit this retries, and writes are
      // acknowledged in order.
      write = writes.credit(taskId, day: day, seconds: 0, session: session);
    } else {
      var credited = task;
      if (session == null) {
        for (final e in byDay.entries) {
          credited = credited.addingSeconds(e.value, DayKey.parse(e.key));
        }
      } else {
        credited = task.creditingDays(session, byDay);
      }
      state = AsyncData([
        for (final t in current) t.id == taskId ? credited : t,
      ]);
      write = byDay.length == 1
          ? writes.credit(taskId, day: day, seconds: seconds, session: session)
          : writes.creditDays(taskId, days: byDay, session: session);
      applied?.call();
      // The task remembers only its latest credits; the server's list is
      // only ever added to, so what fell out here is taken out there.
      final dropped = [
        for (final s in task.creditedSessions)
          if (!credited.creditedSessions.contains(s)) s,
      ];
      if (dropped.isNotEmpty) {
        unawaited(_quietly(writes.forgetCredits(taskId, dropped)));
      }
    }

    // The session itself, beside the day it was credited to. Keyed by the
    // same instant as the credit, so a retry rewrites rather than adds.
    // A synthetic credit (the debug tools) has no session; its moment is
    // its key. A session already credited is not logged again.
    final record = already
        ? null
        : SessionRecord(
            taskId: taskId,
            // A later part of a session (see `SessionClock.creditKey`) is
            // keyed by where it began, after the '+'.
            at:
                int.tryParse((session ?? '').split('+').last) ??
                when.millisecondsSinceEpoch,
            seconds: seconds,
          );
    final log = ref.read(sessionLogProvider);

    if (!confirmed) {
      unawaited(
        write.then<void>(
          (_) {},
          onError: (Object e) {
            debugPrint('SONDR credit error: ${e.runtimeType}');
            return _reread();
          },
        ),
      );
      if (record != null) unawaited(_quietly(log.record(record)));
      return;
    }

    try {
      await write;
    } catch (_) {
      // Refused, or never acknowledged: what the cache holds now is the
      // truth, credited or not.
      unawaited(_reread());
      rethrow;
    }
    if (ref.mounted) state = AsyncData(await _repo.fetchAll());
    if (record != null) await log.record(record);
  }

  /// The list again, after a write did not go as assumed.
  Future<void> _reread() async {
    try {
      final fresh = await _repo.fetchAll();
      if (ref.mounted) state = AsyncData(fresh);
    } catch (_) {
      // Nothing better to show than what is there.
    }
  }

  /// A write nobody is waiting for must still have its failure caught.
  Future<void> _quietly(Future<void> write) async {
    try {
      await write;
    } catch (e) {
      debugPrint('SONDR task write error: ${e.runtimeType}');
    }
  }
}

/// How long crediting a session waits for the task list before giving up
/// and keeping the session.
const Duration kTaskListWait = Duration(seconds: 10);

final tasksProvider =
    AsyncNotifierProvider<TasksController, List<Task>>(TasksController.new);

/// The tasks you are working on NOW — everything not archived.
///
/// This is the list every CHOOSING surface reads: the dropdown and Profile's
/// in-progress strip. Deliberately not the list the records read — the
/// calendar, the day detail and the Milestones page stay on [tasksProvider],
/// because archiving a task does not un-log its hours.
final activeTasksProvider = Provider<List<Task>>((ref) {
  return _byName([
    for (final t in ref.watch(tasksProvider).value ?? const <Task>[])
      if (!t.archived && !t.finished) t,
  ]);
});

/// Finished and not put away: listed after the active tasks wherever tasks
/// are listed, and never offered to start. A task both finished and
/// archived is with the archived ones.
final finishedShelfProvider = Provider<List<Task>>((ref) {
  return _byName([
    for (final t in ref.watch(tasksProvider).value ?? const <Task>[])
      if (t.finished && !t.archived) t,
  ]);
});

/// Alphabetical, so a list someone scans for a name is where the name
/// would be. Creation order only ever matched that by accident, and the
/// accident ran out at the fourth task.
List<Task> _byName(List<Task> tasks) =>
    tasks..sort((a, b) => compareTaskNames(a.name, b.name));

/// The put-away tasks, for the archived view behind the dropdown's "Archived".
final archivedTasksProvider = Provider<List<Task>>((ref) {
  return _byName([
    for (final t in ref.watch(tasksProvider).value ?? const <Task>[])
      if (t.archived) t,
  ]);
});

/// The id of the explicitly selected task. **Null is the default "Task"
/// (collective overview) mode** — no specific task; the dial shows every task's
/// day-split and is view-only. A non-null id is a specific task: the centre
/// follows it and the timer controls appear. Kept independent of the task list
/// so logging time never resets it.
class SelectedTaskId extends Notifier<String?> {
  @override
  String? build() => null;

  /// Choose a specific task.
  void select(String id) => state = id;

  /// Snap back to collective "Task" mode (used by the double-tap shortcut).
  void clear() => state = null;
}

final selectedTaskIdProvider =
    NotifierProvider<SelectedTaskId, String?>(SelectedTaskId.new);

/// The specific task currently driving the centre/controls, or **null in
/// collective mode** (also null if the selected id no longer exists). No
/// fallback to the first task — null genuinely means the overview.
final selectedTaskProvider = Provider<Task?>((ref) {
  final id = ref.watch(selectedTaskIdProvider);
  if (id == null) return null;
  final tasks = ref.watch(tasksProvider).value ?? const <Task>[];
  // A finished task cannot be started, so it is never the chosen one —
  // even where its id is still the one held (finished on another phone).
  return tasks.where((t) => t.id == id && !t.finished).firstOrNull;
});
