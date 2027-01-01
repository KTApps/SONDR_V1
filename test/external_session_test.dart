import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/features/timer/live_activity.dart';
import 'package:sondr/features/timer/session_clock.dart';
import 'package:sondr/features/timer/session_store.dart';
import 'package:sondr/features/timer/timer_controller.dart';

/// The session can change while the app is not looking.
///
/// Pause and Resume on the Lock Screen run in another process and write
/// straight to shared storage — the app may be suspended, or not running at
/// all. So the clock the app holds in memory is only ever a cache, and
/// anything that reads or writes the session has to re-read first. Writing
/// a stale copy back would undo a pause the owner made, and keep counting
/// time they had stopped.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final t0 = DateTime(2026, 10, 19, 9);

  late DateTime now;
  late _MemoryStore store;
  late _FakeTasks tasks;
  late _RecordingCard card;

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [
        nowProvider.overrideWithValue(() => now),
        sessionStoreProvider.overrideWithValue(store),
        tasksRepositoryProvider.overrideWithValue(tasks),
        liveActivityProvider.overrideWithValue(card),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  /// A session the app started and is counting.
  Future<TimerController> running() async {
    final timer = container().read(timerControllerProvider.notifier);
    await timer.restored;
    await timer.start();
    return timer;
  }

  /// What a Lock Screen tap does: writes the session, nothing else.
  void pausedFromTheLockScreen(DateTime at) {
    store.saved = store.saved!.pause(at);
  }

  void resumedFromTheLockScreen(DateTime at) {
    store.saved = store.saved!.resume(at);
  }

  setUp(() {
    now = t0;
    store = _MemoryStore();
    tasks = _FakeTasks([const Task(id: 't1', name: 'Spanish')]);
    card = _RecordingCard();
  });

  group('a pause made elsewhere', () {
    test('is picked up when the app comes back', () async {
      final timer = await running();
      now = t0.add(const Duration(minutes: 30));
      pausedFromTheLockScreen(now);
      now = t0.add(const Duration(hours: 2));

      await timer.sync();

      expect(timer.state.status, TimerStatus.paused);
      expect(
        timer.state.sessionElapsed,
        const Duration(minutes: 30),
        reason: 'the app kept counting through a pause it did not make',
      );
    });

    test('survives the app writing afterwards', () async {
      final timer = await running();
      now = t0.add(const Duration(minutes: 30));
      pausedFromTheLockScreen(now);
      now = t0.add(const Duration(hours: 2));

      // Anything the app does now must build on the pause, not bury it.
      await timer.confirmStillGoing();

      expect(store.saved!.isPaused, isTrue, reason: 'the pause was overwritten');
      expect(store.saved!.pausedAt, t0.add(const Duration(minutes: 30)));
    });

    test('is what gets logged when the app stops the session', () async {
      final c = container();
      c.read(selectedTaskIdProvider.notifier).select('t1');
      await c.read(tasksProvider.future);
      final timer = c.read(timerControllerProvider.notifier);
      await timer.restored;
      await timer.start();

      now = t0.add(const Duration(minutes: 30));
      pausedFromTheLockScreen(now);
      now = t0.add(const Duration(hours: 9));

      final outcome = await timer.stop();

      expect(
        outcome.loggedSeconds,
        30 * 60,
        reason: 'it logged the hours the session spent paused',
      );
    });

    test('stops the "Still going?" prompt', () async {
      final timer = await running();
      now = t0.add(const Duration(minutes: 30));
      pausedFromTheLockScreen(now);
      now = t0.add(const Duration(hours: 6));

      await timer.sync();

      expect(
        timer.shouldAskStillGoing,
        isFalse,
        reason: 'it asked about a session that has been stopped for hours',
      );
    });

    test('Start resumes it rather than beginning a second session', () async {
      final timer = await running();
      now = t0.add(const Duration(minutes: 30));
      pausedFromTheLockScreen(now);
      now = t0.add(const Duration(minutes: 50));

      await timer.start();

      expect(timer.state.status, TimerStatus.running);
      expect(timer.clock!.startedAt, t0, reason: 'the session restarted');
      expect(timer.clock!.pausedTotal, const Duration(minutes: 20));
      expect(timer.state.sessionElapsed, const Duration(minutes: 30));
    });
  });

  group('a resume made elsewhere', () {
    test('is picked up, and time runs again', () async {
      final timer = await running();
      now = t0.add(const Duration(minutes: 30));
      await timer.pause();
      now = t0.add(const Duration(minutes: 40));
      resumedFromTheLockScreen(now);
      now = t0.add(const Duration(minutes: 55));

      await timer.sync();

      expect(timer.state.status, TimerStatus.running);
      expect(timer.state.sessionElapsed, const Duration(minutes: 45));
    });

    test('follows the ordinary "Still going?" rules from then on', () async {
      final timer = await running();
      now = t0.add(const Duration(minutes: 30));
      await timer.pause();
      now = t0.add(const Duration(hours: 1));
      resumedFromTheLockScreen(now);

      now = t0.add(const Duration(hours: 3, minutes: 20));
      await timer.sync();
      expect(timer.shouldAskStillGoing, isFalse, reason: 'under three hours run');

      now = t0.add(const Duration(hours: 4));
      await timer.sync();
      expect(timer.shouldAskStillGoing, isTrue);
    });

    test('Pause pauses from where it actually is', () async {
      final timer = await running();
      now = t0.add(const Duration(minutes: 10));
      await timer.pause();
      now = t0.add(const Duration(minutes: 40));
      resumedFromTheLockScreen(now);
      now = t0.add(const Duration(minutes: 50));

      await timer.pause();

      expect(store.saved!.pausedAt, now);
      expect(store.saved!.pausedTotal, const Duration(minutes: 30));
      expect(timer.state.sessionElapsed, const Duration(minutes: 20));
    });
  });

  // Build 123: the Lock Screen's Pause and Resume need no unlock, so they
  // are tapped far more, and very often with no app behind them at all —
  // the phone in a pocket, the app long since ended by iOS. Whatever the
  // buttons wrote is all there is when the app next opens: a new process,
  // nothing in memory, one stored session.
  group('paused and resumed with the app not running', () {
    /// The app starts a session, then goes away entirely.
    Future<void> startedThenKilled() async {
      final c = ProviderContainer(
        overrides: [
          nowProvider.overrideWithValue(() => now),
          sessionStoreProvider.overrideWithValue(store),
          tasksRepositoryProvider.overrideWithValue(tasks),
          liveActivityProvider.overrideWithValue(card),
        ],
      );
      c.read(selectedTaskIdProvider.notifier).select('t1');
      await c.read(tasksProvider.future);
      final timer = c.read(timerControllerProvider.notifier);
      await timer.restored;
      await timer.start();
      c.dispose();
    }

    /// The next launch: a new container, and only the store to go on.
    Future<(ProviderContainer, TimerController)> relaunched() async {
      final c = container();
      c.read(selectedTaskIdProvider.notifier).select('t1');
      await c.read(tasksProvider.future);
      final timer = c.read(timerControllerProvider.notifier);
      await timer.restored;
      return (c, timer);
    }

    test('paused on the Lock Screen: the next launch finds it paused, '
        'at the moment of the tap', () async {
      await startedThenKilled();
      pausedFromTheLockScreen(t0.add(const Duration(minutes: 40)));
      now = t0.add(const Duration(hours: 5));

      final (_, timer) = await relaunched();

      expect(timer.state.status, TimerStatus.paused);
      expect(timer.state.sessionElapsed, const Duration(minutes: 40));
      expect(timer.shouldAskStillGoing, isFalse);
      expect(store.saved!.pausedAt, t0.add(const Duration(minutes: 40)),
          reason: 'the launch moved the pause');
    });

    test('paused and resumed twice: the next launch is running, and has '
        'counted every minute once', () async {
      await startedThenKilled();
      // 09:00 start. Out 10:00–10:30 and 11:00–13:00; opened at 14:00.
      pausedFromTheLockScreen(t0.add(const Duration(hours: 1)));
      resumedFromTheLockScreen(t0.add(const Duration(hours: 1, minutes: 30)));
      pausedFromTheLockScreen(t0.add(const Duration(hours: 2)));
      resumedFromTheLockScreen(t0.add(const Duration(hours: 4)));
      now = t0.add(const Duration(hours: 5));

      final (_, timer) = await relaunched();

      expect(timer.state.status, TimerStatus.running);
      expect(
        timer.state.sessionElapsed,
        const Duration(hours: 2, minutes: 30),
        reason: 'five hours on the clock, two and a half of them paused',
      );
      expect(timer.clock!.startedAt, t0, reason: 'still the one session');
      expect(timer.clock!.pauses, hasLength(2));
    });

    test('…and Stop logs exactly that, once', () async {
      await startedThenKilled();
      pausedFromTheLockScreen(t0.add(const Duration(hours: 1)));
      resumedFromTheLockScreen(t0.add(const Duration(hours: 1, minutes: 30)));
      pausedFromTheLockScreen(t0.add(const Duration(hours: 2)));
      resumedFromTheLockScreen(t0.add(const Duration(hours: 4)));
      now = t0.add(const Duration(hours: 5));
      final (_, timer) = await relaunched();

      final outcome = await timer.stop();

      expect(outcome.loggedSeconds, 2 * 3600 + 30 * 60);
      expect(
        tasks.tasks.single.totalSeconds,
        2 * 3600 + 30 * 60,
        reason: 'the task was credited more, or less, than was worked',
      );
      expect(store.saved, isNull);
      // A second Stop — the card's link arriving as the button is tapped —
      // has nothing left to log.
      expect((await timer.stop()).loggedSeconds, 0);
      expect(tasks.tasks.single.totalSeconds, 2 * 3600 + 30 * 60);
    });

    test('paused on the Lock Screen and stopped in the app: the pause is '
        'where the session ended', () async {
      await startedThenKilled();
      pausedFromTheLockScreen(t0.add(const Duration(minutes: 25)));
      now = t0.add(const Duration(hours: 7));
      final (_, timer) = await relaunched();

      final outcome = await timer.stop();

      expect(outcome.loggedSeconds, 25 * 60);
      expect(tasks.tasks.single.totalSeconds, 25 * 60);
    });

    test('resumed on the Lock Screen, paused again in the app: one total, '
        'both pauses in it', () async {
      await startedThenKilled();
      pausedFromTheLockScreen(t0.add(const Duration(minutes: 10)));
      resumedFromTheLockScreen(t0.add(const Duration(minutes: 30)));
      now = t0.add(const Duration(minutes: 45));
      final (_, timer) = await relaunched();

      await timer.pause();
      await pumpEventQueue(); // the pause is written down
      now = t0.add(const Duration(hours: 1));
      await timer.start(); // Resume, in the app
      await pumpEventQueue();

      expect(timer.clock!.pausedTotal, const Duration(minutes: 35));
      expect(timer.state.status, TimerStatus.running);
      now = t0.add(const Duration(hours: 2));
      expect(
        store.saved!.elapsedAt(now),
        const Duration(hours: 1, minutes: 25),
        reason: 'two hours, less twenty minutes out and fifteen more',
      );
    });

    test('a tap while the app is open and one while it is not: the app '
        'never counts over the Lock Screen\'s pause', () async {
      // Open, counting in memory.
      final timer = await running();
      now = t0.add(const Duration(minutes: 20));
      pausedFromTheLockScreen(now);
      // The app's own ticker would have gone on; the stored pause is the
      // truth when it next looks.
      now = t0.add(const Duration(hours: 1));
      await timer.sync();
      expect(timer.state.sessionElapsed, const Duration(minutes: 20));
      resumedFromTheLockScreen(now);
      now = t0.add(const Duration(hours: 1, minutes: 10));
      await timer.sync();
      expect(timer.state.status, TimerStatus.running);
      expect(timer.state.sessionElapsed, const Duration(minutes: 30));
    });

    test('a part already credited is not credited again after Lock Screen '
        'taps', () async {
      await startedThenKilled();
      // A save that was made and the session kept (a failed sign-out
      // save): the first hour is the task's already.
      store.saved = store.saved!.copyWith(
        creditedUntil: [t0.add(const Duration(hours: 1))],
      );
      tasks.tasks[0] = tasks.tasks[0].crediting(Task.sessionKey(t0), 3600, t0);
      pausedFromTheLockScreen(t0.add(const Duration(hours: 2)));
      resumedFromTheLockScreen(t0.add(const Duration(hours: 3)));
      now = t0.add(const Duration(hours: 4));
      final (_, timer) = await relaunched();

      expect(store.saved!.creditedUntil, [t0.add(const Duration(hours: 1))],
          reason: 'the buttons carry `credited` across untouched');
      await timer.stop();

      expect(
        tasks.tasks.single.totalSeconds,
        3 * 3600,
        reason: 'four hours on the clock, one paused: three in all with the '
            'hour already the task\'s, not four or five',
      );
    });
  });

  testWidgets('an external pause stops the ticker', (tester) async {
    // Nothing visible changes if the ticker keeps running over a paused
    // session — elapsed is frozen either way. What it leaves behind is a
    // timer firing once a second forever, and flutter_test fails a test
    // that ends with one pending. That is the assertion.
    final c = ProviderContainer(
      overrides: [
        nowProvider.overrideWithValue(() => now),
        sessionStoreProvider.overrideWithValue(store),
        tasksRepositoryProvider.overrideWithValue(tasks),
        liveActivityProvider.overrideWithValue(card),
      ],
    );
    final timer = c.read(timerControllerProvider.notifier);
    await timer.restored;
    await timer.start();
    now = t0.add(const Duration(minutes: 30));
    pausedFromTheLockScreen(now);

    await timer.sync();

    expect(timer.state.status, TimerStatus.paused);
    // Deliberately not disposed: disposing cancels the ticker and would
    // hide exactly what this is looking for.
  });

  group('the store is the truth, but an empty read is not', () {
    test('a session started a moment ago is not deleted by a stale read',
        () async {
      final timer = container().read(timerControllerProvider.notifier);
      await timer.restored;
      store.gate = _Gate();
      await timer.start();
      // The write has not landed; a sync in this window reads nothing.
      store.saved = null;

      await timer.sync();

      expect(
        timer.state.status,
        TimerStatus.running,
        reason: 'an empty read threw away a session that was just started',
      );
    });

    test('an unchanged store leaves the clock exactly as it was', () async {
      final timer = await running();
      final before = timer.clock;

      await timer.sync();

      expect(identical(timer.clock, before), isTrue);
    });

    test('a confirmation made elsewhere is kept', () async {
      final timer = await running();
      now = t0.add(const Duration(hours: 3));
      // Something else confirmed the session is real.
      store.saved = store.saved!.confirmedNow(now);

      await timer.sync();

      expect(timer.shouldAskStillGoing, isFalse);
      expect(timer.clock!.confirmedAt, const Duration(hours: 3));
    });
  });
}

class _Gate {}

class _RecordingCard implements LiveActivity {
  final List<String> calls = [];

  @override
  Stream<String> get links => const Stream<String>.empty();

  @override
  Future<void> show(SessionClock clock) async => calls.add('show');

  @override
  Future<void> clear() async => calls.add('clear');

  @override
  Future<void> ready() async => calls.add('ready');
}

class _MemoryStore implements SessionStore {
  SessionClock? saved;
  _Gate? gate;

  @override
  Future<SessionClock?> read() async => saved;

  @override
  Future<void> write(SessionClock clock) async {
    if (gate != null) {
      gate = null;
      return; // the write that has not landed yet
    }
    saved = clock;
  }

  @override
  Future<void> clear() async => saved = null;
}

class _FakeTasks implements TasksRepository {

  @override
  Future<void> rename(String taskId, String name) async {}
  @override
  Future<void> delete(String taskId) async {}

  _FakeTasks(this.tasks);

  final List<Task> tasks;

  @override
  Future<List<Task>> fetchAll() async => tasks;

  @override
  Future<Task> create(String name) async => throw UnimplementedError();

  @override
  Future<void> save(Task task) async {
    final i = tasks.indexWhere((t) => t.id == task.id);
    if (i >= 0) tasks[i] = task;
  }
}
