import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/features/timer/live_activity.dart';
import 'package:sondr/features/timer/session_clock.dart';
import 'package:sondr/features/timer/session_store.dart';
import 'package:sondr/features/timer/timer_controller.dart';

/// The four ways a session's time was lost or stranded, found in the timer
/// audit: two phones on one account, Stop offline, a session credited and
/// then restored, and a Lock Screen Stop that beat the task list.
class _Card implements LiveActivity {
  int clears = 0;
  @override
  Stream<String> get links => const Stream<String>.empty();
  @override
  Future<void> show(SessionClock clock) async {}
  @override
  Future<void> clear() async => clears++;
  @override
  Future<void> ready() async {}
}

class _Store implements SessionStore {
  SessionClock? saved;
  @override
  Future<SessionClock?> read() async => saved;
  @override
  Future<void> write(SessionClock clock) async => saved = clock;
  @override
  Future<void> clear() async => saved = null;
}

/// The server's copy of the tasks, written the way Firestore is: a credit
/// is an `update` that ADDS to one day and unions one key, applied to the
/// document as it stands — whatever this phone last read of it.
///
/// [ackGate], when set, is the acknowledgement that never comes offline:
/// the write is applied (the local cache takes it at once) and its future
/// stays open.
class _Server implements TasksRepository, TaskFieldWrites {
  _Server(List<Task> seed) {
    for (final t in seed) {
      docs[t.id] = t.toMap();
    }
  }

  final Map<String, Map<String, dynamic>> docs = {};
  Completer<List<Task>>? fetchGate;
  Object? fetchError;
  Completer<void>? ackGate;
  int credits = 0;
  int wholeTaskWrites = 0;

  List<Task> get tasks =>
      [for (final e in docs.entries) Task.fromMap(e.key, e.value)];

  @override
  Future<List<Task>> fetchAll() async {
    if (fetchError != null) throw fetchError!;
    if (fetchGate != null) return fetchGate!.future;
    return tasks;
  }

  @override
  Future<Task> create(String name) async => throw UnimplementedError();

  @override
  Future<void> rename(String taskId, String name) async =>
      docs[taskId]!['name'] = name;

  @override
  Future<void> delete(String taskId) async => docs.remove(taskId);

  @override
  Future<void> save(Task task) async {
    wholeTaskWrites++;
    docs[task.id] = {...?docs[task.id], ...task.toMap()};
  }

  @override
  Future<void> credit(
    String taskId, {
    required String day,
    required int seconds,
    String? session,
  }) async {
    final doc = docs[taskId];
    if (doc == null) throw StateError('not-found');
    credits++;
    final days = Map<String, dynamic>.from(doc['secondsByDay'] as Map? ?? {});
    if (seconds > 0) days[day] = ((days[day] as int?) ?? 0) + seconds;
    final seen = [...(doc['creditedSessions'] as List? ?? const [])];
    if (session != null && !seen.contains(session)) seen.add(session);
    docs[taskId] = {...doc, 'secondsByDay': days, 'creditedSessions': seen};
    if (ackGate != null) await ackGate!.future;
  }

  @override
  Future<void> forgetCredits(String taskId, List<String> sessions) async {
    final doc = docs[taskId];
    if (doc == null) return;
    doc['creditedSessions'] = [
      for (final s in doc['creditedSessions'] as List? ?? const [])
        if (!sessions.contains(s)) s,
    ];
  }

  @override
  Future<void> setArchived(String taskId, bool archived) async {
    final doc = docs[taskId];
    if (doc == null) throw StateError('not-found');
    doc['archived'] = archived;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final t0 = DateTime(2026, 10, 20, 9);
  late DateTime now;
  late _Store store;
  late _Server server;
  late _Card card;

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [
        nowProvider.overrideWithValue(() => now),
        sessionStoreProvider.overrideWithValue(store),
        tasksRepositoryProvider.overrideWithValue(server),
        liveActivityProvider.overrideWithValue(card),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<TimerController> sessionOn(ProviderContainer c) async {
    c.read(selectedTaskIdProvider.notifier).select('t1');
    await c.read(tasksProvider.future);
    final timer = c.read(timerControllerProvider.notifier);
    await timer.restored;
    await timer.start();
    return timer;
  }

  setUp(() {
    now = t0;
    store = _Store();
    card = _Card();
    server = _Server([const Task(id: 't1', name: 'Spanish')]);
  });

  group('two phones, one account', () {
    test('T4 time another phone logged the same day is kept', () async {
      final c = container();
      final timer = await sessionOn(c); // this phone read the task at 0s
      // Meanwhile the other phone credits an hour today.
      await server.credit('t1', day: '2026-10-20', seconds: 3600, session: 'x');

      now = t0.add(const Duration(minutes: 30));
      await timer.stop();

      expect(server.tasks.single.totalSeconds, 3600 + 1800);
      expect(server.tasks.single.creditedSessions, contains('x'));
      expect(server.wholeTaskWrites, 0, reason: 'the task was rewritten whole');
    });

    test('a Stop does not undo an archive or a rename made elsewhere',
        () async {
      final c = container();
      final timer = await sessionOn(c);
      await server.rename('t1', 'Español');
      await server.setArchived('t1', true);

      now = t0.add(const Duration(minutes: 30));
      await timer.stop();

      final task = server.tasks.single;
      expect(task.name, 'Español');
      expect(task.archived, isTrue);
      expect(task.totalSeconds, 1800);
    });

    test('archiving writes the flag, not this phone\'s copy of the hours',
        () async {
      final c = container();
      await c.read(tasksProvider.future); // read at 0s
      await server.credit('t1', day: '2026-10-20', seconds: 3600);

      await c.read(tasksProvider.notifier).setArchived('t1', true);

      expect(server.tasks.single.archived, isTrue);
      expect(server.tasks.single.totalSeconds, 3600);
      expect(server.wholeTaskWrites, 0);
    });

    test('a task deleted on the other phone is not brought back', () async {
      final c = container();
      final timer = await sessionOn(c);
      await server.delete('t1');

      now = t0.add(const Duration(minutes: 30));
      // The refused write is caught, not thrown at nobody.
      await timer.stop();
      await Future<void>.delayed(Duration.zero);

      expect(server.docs, isEmpty);
      expect(c.read(tasksProvider).value, isEmpty, reason: 'list re-read');
      expect(c.read(timerControllerProvider).isActive, isFalse);
    });

    test('the task remembers a bounded number of credits, on the server too',
        () async {
      server = _Server([
        Task(
          id: 't1',
          name: 'Spanish',
          creditedSessions: [for (var i = 0; i < 20; i++) 'old$i'],
        ),
      ]);
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      await timer.stop();
      await Future<void>.delayed(Duration.zero);

      final seen = server.tasks.single.creditedSessions;
      expect(seen.length, 20);
      expect(seen, isNot(contains('old0')));
      expect(seen, contains(Task.sessionKey(t0)));
    });
  });

  group('Stop offline', () {
    test('T2 Stop finishes without the server answering', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      server.ackGate = Completer<void>(); // offline: no acknowledgement

      final outcome = await timer.stop().timeout(const Duration(seconds: 2));

      final state = c.read(timerControllerProvider);
      expect(state.stopping, isFalse);
      expect(state.holdsHome, isFalse, reason: 'the tabs are still away');
      expect(state.isActive, isFalse);
      expect(store.saved, isNull);
      expect(outcome.loggedSeconds, 1800);
      expect(outcome.taskId, 't1');
      expect(outcome.totalSeconds, 1800);
      // What the screen reads is credited already.
      expect(c.read(tasksProvider).value!.single.totalSeconds, 1800);
    });

    test('the queued credit counts once when it lands', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      server.ackGate = Completer<void>();
      await timer.stop();

      server.ackGate!.complete(); // back online
      await Future<void>.delayed(Duration.zero);
      c.invalidate(tasksProvider);
      final tasks = await c.read(tasksProvider.future);

      expect(server.credits, 1);
      expect(server.tasks.single.totalSeconds, 1800);
      expect(tasks.single.totalSeconds, 1800);
    });

    test('a milestone crossed offline is still reported', () async {
      server = _Server([
        Task(
          id: 't1',
          name: 'Spanish',
          secondsByDay: {'2026-10-01': 20 * 3600 - 600},
        ),
      ]);
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      server.ackGate = Completer<void>();

      final outcome = await timer.stop();

      expect(outcome.milestoneHours, 20);
      expect(outcome.isFirstMilestone, isTrue);
      expect(outcome.totalSeconds, 20 * 3600 + 1200);
    });

    test('signing out still waits for the server, and can be retried',
        () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(hours: 1));
      server.ackGate = Completer<void>();

      await expectLater(
        timer.commitKeepingSession().timeout(const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()),
      );
      expect(timer.clock, isNotNull, reason: 'the session was thrown away');

      server.ackGate = null; // back online
      await timer.commitKeepingSession();
      expect(server.tasks.single.totalSeconds, 3600, reason: 'added twice');
      expect(server.credits, 2, reason: 'the retry never reached the server');
    });
  });

  group('a session credited and then restored', () {
    test('T8 it is discarded, not resumed', () async {
      // Stop credited 30m; the app was killed before the store was cleared.
      server = _Server([
        const Task(id: 't1', name: 'Spanish')
            .crediting(Task.sessionKey(t0), 1800, t0),
      ]);
      store.saved = SessionClock(
        startedAt: t0,
        taskId: 't1',
        taskName: 'Spanish',
      );
      now = t0.add(const Duration(hours: 1));
      final c = container();
      final timer = c.read(timerControllerProvider.notifier);
      await timer.restored;
      await c.read(tasksProvider.future);
      await Future<void>.delayed(Duration.zero);

      expect(store.saved, isNull, reason: 'the credited session is still stored');
      expect(timer.clock, isNull);
      expect(c.read(timerControllerProvider).isActive, isFalse);
      expect(card.clears, greaterThan(0), reason: 'its card is still up');
    });

    test('and the work done after it is a new session that counts', () async {
      server = _Server([
        const Task(id: 't1', name: 'Spanish')
            .crediting(Task.sessionKey(t0), 1800, t0),
      ]);
      store.saved = SessionClock(startedAt: t0, taskId: 't1');
      now = t0.add(const Duration(hours: 1));
      final c = container();
      final timer = c.read(timerControllerProvider.notifier);
      await timer.restored;
      await c.read(tasksProvider.future);
      await Future<void>.delayed(Duration.zero);

      await timer.start();
      now = now.add(const Duration(hours: 2));
      final outcome = await timer.stop();

      expect(outcome.loggedSeconds, 2 * 3600);
      expect(server.tasks.single.totalSeconds, 1800 + 2 * 3600);
    });

    test('a restored session that was never credited carries on', () async {
      store.saved = SessionClock(startedAt: t0, taskId: 't1');
      now = t0.add(const Duration(hours: 1));
      final c = container();
      final timer = c.read(timerControllerProvider.notifier);
      await timer.restored;
      await c.read(tasksProvider.future);
      await Future<void>.delayed(Duration.zero);

      expect(c.read(timerControllerProvider).isRunning, isTrue);
      expect(store.saved, isNotNull);
    });
  });

  group('Stop before the task list has loaded', () {
    SessionClock twoHours() => SessionClock(
      startedAt: t0.subtract(const Duration(hours: 2)),
      taskId: 't1',
      taskName: 'Spanish',
    );

    test('T1 the credit waits for the list', () async {
      store.saved = twoHours();
      server.fetchGate = Completer<List<Task>>(); // still on its way
      final c = container();
      c.listen(tasksProvider, (_, _) {});
      final timer = c.read(timerControllerProvider.notifier);
      await timer.restored; // all the Lock Screen's Stop waits for

      final stopping = timer.stop();
      await Future<void>.delayed(Duration.zero);
      expect(store.saved, isNotNull, reason: 'cleared before it was credited');

      server.fetchGate!.complete(server.tasks);
      final outcome = await stopping;

      expect(outcome.loggedSeconds, 2 * 3600);
      expect(outcome.taskId, 't1');
      expect(server.tasks.single.totalSeconds, 2 * 3600);
      expect(store.saved, isNull);
    });

    test('with no list to be had, the session is kept', () async {
      store.saved = twoHours();
      server.fetchError = StateError('unavailable');
      final c = container();
      c.listen(tasksProvider, (_, _) {});
      final timer = c.read(timerControllerProvider.notifier);
      await timer.restored;

      await expectLater(timer.stop(), throwsA(isA<Object>()));

      expect(store.saved, isNotNull, reason: 'thrown away uncredited');
      final state = c.read(timerControllerProvider);
      expect(state.isRunning, isTrue);
      expect(state.stopping, isFalse);

      // The list comes back: the same Stop now credits it.
      server.fetchError = null;
      final outcome = await timer.stop();
      expect(outcome.loggedSeconds, 2 * 3600);
      expect(server.tasks.single.totalSeconds, 2 * 3600);
      expect(store.saved, isNull);
    });

    test('a session whose task was deleted can still be stopped', () async {
      store.saved = twoHours();
      server.docs.clear();
      final c = container();
      final timer = c.read(timerControllerProvider.notifier);
      await timer.restored;
      await c.read(tasksProvider.future);

      final outcome = await timer.stop();

      expect(outcome.taskId, isNull);
      expect(store.saved, isNull);
      expect(c.read(timerControllerProvider).isActive, isFalse);
    });
  });
}
