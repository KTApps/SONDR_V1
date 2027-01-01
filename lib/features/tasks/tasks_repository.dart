import '../../core/utils/date.dart';
import 'models/task.dart';

/// Data-access seam for tasks. The app depends only on this interface; today it
/// is backed by an in-memory implementation, and the Firebase/Firestore version
/// drops in later without any feature code changing. Methods are async to match
/// that eventual backend even though the local implementation resolves
/// instantly.
abstract interface class TasksRepository {
  /// All of the user's tasks, in display order.
  Future<List<Task>> fetchAll();

  /// Creates a new task with [name] and returns it.
  Future<Task> create(String name);

  /// Writes the WHOLE task from the caller's copy of it.
  ///
  /// Not how time is logged, a task archived or renamed: a whole-task write
  /// puts this phone's copy of every field over whatever another phone has
  /// written since. Those go through [TaskFieldWrites]. Left for a
  /// repository that can do nothing finer (see [WholeTaskWrites]).
  Future<void> save(Task task);

  /// Calls [taskId] [name]. The task's own document, and the name each of
  /// its private photos carries. Posts, notices and shares still waiting to
  /// upload keep the name they were made under: they are records of what
  /// was said at the time.
  Future<void> rename(String taskId, String name);

  /// Removes the task document itself. Everything that hangs off a task —
  /// photos, collages — is someone else's to remove; see `deleteTask`.
  Future<void> delete(String taskId);
}

/// Changes to a task that touch only the fields they are about.
///
/// A task is one document that two phones on the same account can both
/// write. Crediting used to be read-modify-write over this phone's copy of
/// the whole task: a Stop wrote back every day's total as this phone last
/// saw it, plus the session, and with them its idea of the name and the
/// archive flag. Whatever the other phone had logged that day was gone,
/// and a task it had archived or renamed came back.
///
/// So each change here names its own fields and nothing else, and time is
/// ADDED by the server rather than set by the client.
abstract interface class TaskFieldWrites {
  /// Add [seconds] to [taskId]'s total for [day] (a `DayKey`), and remember
  /// [session] as credited — in ONE write, so the time and the record that
  /// it was counted cannot land apart.
  ///
  /// An addition is not idempotent, so the caller must not send the same
  /// session's seconds twice; it asks the task whether [session] is already
  /// credited first. With [seconds] at 0 nothing is added: that is the
  /// retry of a credit already made, a write that changes nothing and is
  /// acknowledged only after the one before it.
  ///
  /// Must fail, not create, when the task no longer exists.
  Future<void> credit(
    String taskId, {
    required String day,
    required int seconds,
    String? session,
  });

  /// [credit] for a session that ran on more than one day: every day in
  /// [days] (seconds by `DayKey`) and the [session], still in ONE write.
  Future<void> creditDays(
    String taskId, {
    required Map<String, int> days,
    String? session,
  });

  /// Drop [sessions] from the credited ones the task remembers, so the list
  /// stays bounded.
  Future<void> forgetCredits(String taskId, List<String> sessions);

  /// Put [taskId] away, or bring it back. The flag only.
  Future<void> setArchived(String taskId, bool archived);
}

/// Finishing a task, and picking it up again: the `finishedAt` field only.
///
/// Its own interface, apart from [TaskFieldWrites], so a repository written
/// before tasks could be finished is still a whole one; the controller
/// falls back to a whole-task save for those (single-writer stand-ins).
abstract interface class TaskFinishWrites {
  /// Mark [taskId] finished at [at], or not finished when [at] is null.
  Future<void> setFinished(String taskId, DateTime? at);
}

/// [TaskFieldWrites] over a repository that can only write whole tasks.
///
/// The in-memory stand-ins the tests use are single-writer, so reading the
/// task back and saving the changed copy is the same thing there. Neither
/// real repository goes through this.
class WholeTaskWrites implements TaskFieldWrites {
  const WholeTaskWrites(this._repo);

  final TasksRepository _repo;

  Future<Task?> _find(String taskId) async =>
      (await _repo.fetchAll()).where((t) => t.id == taskId).firstOrNull;

  @override
  Future<void> credit(
    String taskId, {
    required String day,
    required int seconds,
    String? session,
  }) async {
    final task = await _find(taskId);
    if (task == null) throw StateError('No task $taskId to credit');
    final when = DayKey.parse(day);
    await _repo.save(
      session == null
          ? task.addingSeconds(seconds, when)
          : task.crediting(session, seconds, when),
    );
  }

  @override
  Future<void> creditDays(
    String taskId, {
    required Map<String, int> days,
    String? session,
  }) async {
    final task = await _find(taskId);
    if (task == null) throw StateError('No task $taskId to credit');
    var next = task;
    if (session == null) {
      for (final e in days.entries) {
        next = next.addingSeconds(e.value, DayKey.parse(e.key));
      }
    } else {
      next = task.creditingDays(session, days);
    }
    await _repo.save(next);
  }

  @override
  Future<void> forgetCredits(String taskId, List<String> sessions) async {}

  @override
  Future<void> setArchived(String taskId, bool archived) async {
    final task = await _find(taskId);
    if (task == null) throw StateError('No task $taskId to archive');
    await _repo.save(task.archivedAs(archived));
  }
}
