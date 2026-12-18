import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/utils/date.dart';
import 'package:sondr/features/milestone/milestone_celebration.dart';
import 'package:sondr/features/photos/sondr_camera.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/features/timer/live_activity.dart';
import 'package:sondr/features/timer/session_clock.dart';
import 'package:sondr/features/timer/session_store.dart';
import 'package:sondr/features/timer/timer_controller.dart';
import 'package:sondr/features/timer/timer_screen.dart';

/// The four ways a session's time was lost or stranded, found in the timer
/// audit: two phones on one account, Stop offline, a session credited and
/// then restored, and a Lock Screen Stop that beat the task list.
///
/// And the five from the round after: "Set end time" crediting the wrong
/// day and taking off pauses that came after the chosen end, Stop tapped
/// twice, a milestone crossed in under a minute or two at once, and a Lock
/// Screen Stop that left a session on Home with nothing stored behind it.
class _Card implements LiveActivity {
  int clears = 0;

  /// Taking the card down is a platform call, and takes a moment. Set, it
  /// takes until the gate is completed.
  Completer<void>? gate;

  /// Taps on the Lock Screen card, as the app hears them.
  final StreamController<String> taps = StreamController<String>.broadcast();
  @override
  Stream<String> get links => taps.stream;
  @override
  Future<void> show(SessionClock clock) async {}
  @override
  Future<void> clear() async {
    clears++;
    if (gate != null) await gate!.future;
  }

  @override
  Future<void> ready() async {}
}

class _Store implements SessionStore {
  SessionClock? saved;

  /// Set, the NEXT read answers with what was stored when it was asked,
  /// and not until the gate is completed — a read still on its way back
  /// across the platform channel.
  Completer<void>? holdNextRead;
  @override
  Future<SessionClock?> read() async {
    final found = saved;
    final gate = holdNextRead;
    if (gate != null) {
      holdNextRead = null;
      await gate.future;
    }
    return found;
  }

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
/// Every route pushed over Home, in order.
class _Pushes extends NavigatorObserver {
  final List<Route<dynamic>> routes = [];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) routes.add(route);
  }
}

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
  Future<void> creditDays(
    String taskId, {
    required Map<String, int> days,
    String? session,
  }) async {
    final doc = docs[taskId];
    if (doc == null) throw StateError('not-found');
    credits++;
    final byDay = Map<String, dynamic>.from(doc['secondsByDay'] as Map? ?? {});
    for (final e in days.entries) {
      if (e.value > 0) byDay[e.key] = ((byDay[e.key] as int?) ?? 0) + e.value;
    }
    final seen = [...(doc['creditedSessions'] as List? ?? const [])];
    if (session != null && !seen.contains(session)) seen.add(session);
    docs[taskId] = {...doc, 'secondsByDay': byDay, 'creditedSessions': seen};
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

  // Audit before build 122, listed and not fixed (see the round's report).
  group('audit 122', () {
    test('audit 122: a session kept after a failed sign-out save still counts the time worked after it', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(hours: 1));
      server.ackGate = Completer<void>();
      await expectLater(
        timer.commitKeepingSession().timeout(const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()),
      );
      expect(timer.clock, isNotNull, reason: 'kept, so the owner can go on');
      server.ackGate!.complete();
      server.ackGate = null;

      // They go on for two more hours, and stop.
      now = t0.add(const Duration(hours: 3));
      final outcome = await timer.stop();
      expect(outcome.loggedSeconds, 3 * 3600);
      expect(server.tasks.single.totalSeconds, 3 * 3600);
    });

    test('the kept session says how much of it is still owed', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(hours: 1));
      server.ackGate = Completer<void>();
      await expectLater(
        timer.commitKeepingSession().timeout(const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()),
      );
      server.ackGate!.complete();
      server.ackGate = null;
      expect(store.saved!.creditedUntil, [now], reason: 'survives a relaunch');

      now = t0.add(const Duration(hours: 3));
      timer.resyncForTest();
      final task = c.read(tasksProvider).value!.single;
      expect(task.totalSeconds, 3600);
      expect(
        c.read(timerControllerProvider).pendingSecondsFor(task),
        2 * 3600,
        reason: 'Home shows the task with the two hours since',
      );
    });

    test('a second failed save, then Stop: every hour once', () async {
      final c = container();
      final timer = await sessionOn(c);
      for (final h in [1, 2]) {
        now = t0.add(Duration(hours: h));
        server.ackGate = Completer<void>();
        await expectLater(
          timer.commitKeepingSession().timeout(
            const Duration(milliseconds: 50),
          ),
          throwsA(isA<TimeoutException>()),
        );
        server.ackGate!.complete();
        server.ackGate = null;
      }
      now = t0.add(const Duration(hours: 4));
      final outcome = await timer.stop();
      expect(outcome.loggedSeconds, 4 * 3600);
      expect(server.tasks.single.totalSeconds, 4 * 3600);
      expect(store.saved, isNull);
    });

    test('the save retried at once adds nothing and waits for the server',
        () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(hours: 1));
      server.ackGate = Completer<void>();
      await expectLater(
        timer.commitKeepingSession().timeout(const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()),
      );
      server.ackGate!.complete();
      server.ackGate = null;

      final outcome = await timer.commitKeepingSession();
      expect(outcome.loggedSeconds, 3600);
      expect(server.tasks.single.totalSeconds, 3600);
    });

    test('a kept session restored after a relaunch carries on, not dropped',
        () async {
      server = _Server([
        const Task(id: 't1', name: 'Spanish')
            .crediting(Task.sessionKey(t0), 3600, t0),
      ]);
      final until = t0.add(const Duration(hours: 1));
      store.saved = SessionClock(
        startedAt: t0,
        taskId: 't1',
        creditedUntil: [until],
      );
      now = t0.add(const Duration(hours: 3));
      final c = container();
      final timer = c.read(timerControllerProvider.notifier);
      await timer.restored;
      await c.read(tasksProvider.future);
      await Future<void>.delayed(Duration.zero);
      expect(timer.clock, isNotNull);

      await timer.stop();
      expect(server.tasks.single.totalSeconds, 3 * 3600);
    });

    test('audit 122: a paused session stopped the next day goes on the day it was worked', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(hours: 2));
      await timer.pause();
      now = t0.add(const Duration(days: 1));
      await timer.stop();
      expect(server.tasks.single.secondsByDay.keys.single, DayKey.of(t0));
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
  group('Set end time', () {
    test('T5 the time goes on the day the session ended, not today', () async {
      final c = container();
      final timer = await sessionOn(c); // Oct 20, 09:00
      now = DateTime(2026, 10, 21, 8); // noticed the next morning

      await timer.stop(endedAt: DateTime(2026, 10, 20, 11));

      expect(server.tasks.single.secondsByDay, {
        DayKey.of(DateTime(2026, 10, 20)): 2 * 3600,
      });
    });

    test('a session that ran past midnight is split at midnight', () async {
      final c = container();
      final timer = await sessionOn(c); // Oct 20, 09:00
      now = DateTime(2026, 10, 21, 0, 30);

      final outcome = await timer.stop();

      expect(server.tasks.single.secondsByDay, {
        '2026-10-20': 15 * 3600,
        '2026-10-21': 1800,
      });
      expect(outcome.loggedSeconds, 15 * 3600 + 1800);
      expect(server.credits, 1, reason: 'both days and the key in one write');
      expect(server.tasks.single.creditedSessions, [Task.sessionKey(t0)]);
    });

    test('each running stretch goes on its own day, pauses left out', () async {
      final c = container();
      final timer = await sessionOn(c); // Oct 20, 09:00
      now = DateTime(2026, 10, 20, 23);
      await timer.pause(); // 14h on the 20th
      now = DateTime(2026, 10, 21, 7);
      await timer.start(); // resumed the next morning
      now = DateTime(2026, 10, 22, 1); // 17h on the 21st, 1h on the 22nd
      await timer.stop();

      expect(server.tasks.single.secondsByDay, {
        '2026-10-20': 14 * 3600,
        '2026-10-21': 17 * 3600,
        '2026-10-22': 3600,
      });
    });

    test('the days add up to the session, to the second', () {
      final clock = SessionClock(
        startedAt: DateTime(2026, 10, 20, 23, 59, 59, 600),
        pausedTotal: const Duration(minutes: 5),
        pauses: [
          PauseSpan(DateTime(2026, 10, 21, 0, 10), DateTime(2026, 10, 21, 0, 15)),
        ],
      );
      final end = DateTime(2026, 10, 21, 1, 0, 0, 500);
      final days = clock.secondsByDay(end: end);
      expect(
        days.values.fold<int>(0, (a, b) => a + b),
        clock.loggedUntil(end).inSeconds,
      );
      expect(days.keys.last, '2026-10-21');
    });

    DateTime at(int hour, [int minute = 0]) =>
        DateTime(2026, 10, 20, hour, minute);

    test('T6 a pause after the chosen end is not taken off', () {
      // 09:00 start, worked to 12:00, paused 12:00-13:00, running since.
      final clock = SessionClock(startedAt: t0).pause(at(12)).resume(at(13));

      // "I actually stopped at 11:00" is two hours of work.
      expect(clock.loggedUntil(at(11)), const Duration(hours: 2));
      // And ending now is unchanged: the pause comes off.
      expect(clock.loggedUntil(at(14)), const Duration(hours: 4));
      expect(clock.elapsedAt(at(14)), const Duration(hours: 4));
    });

    test('a pause before the chosen end still comes off', () {
      final clock = SessionClock(
        startedAt: t0,
      ).pause(at(10)).resume(at(10, 30)).pause(at(12)).resume(at(13));

      expect(
        clock.loggedUntil(at(11)),
        const Duration(hours: 1, minutes: 30),
      );
    });

    test('a pause the chosen end falls inside comes off up to the end', () {
      final clock = SessionClock(startedAt: t0).pause(at(10, 30)).resume(at(12));

      expect(
        clock.loggedUntil(at(11)),
        const Duration(hours: 1, minutes: 30),
      );
    });

    test('a pause still open at Stop is capped at the chosen end too', () {
      // Paused at noon and never resumed; ended at 11.
      final after = SessionClock(startedAt: t0).pause(at(12));
      expect(after.loggedUntil(at(11)), const Duration(hours: 2));

      // Paused at 10 and never resumed; ended at 11: an hour of work.
      final before = SessionClock(startedAt: t0).pause(at(10));
      expect(before.loggedUntil(at(11)), const Duration(hours: 1));

      // An earlier finished pause after the end, and an open one after it.
      final both = SessionClock(
        startedAt: t0,
      ).pause(at(12)).resume(at(13)).pause(at(14));
      expect(both.loggedUntil(at(11)), const Duration(hours: 2));
    });

    test('it is never negative, and an end before the start is nothing', () {
      final clock = SessionClock(startedAt: t0).pause(at(12)).resume(at(13));
      expect(clock.loggedUntil(at(8)), Duration.zero);
      expect(clock.loggedUntil(t0), Duration.zero);
    });

    test('paused time with no place on the clock comes off in full', () {
      // Resumed by a build that kept a total and no list.
      final clock = SessionClock(
        startedAt: t0,
        pausedTotal: const Duration(hours: 1),
      );
      expect(clock.loggedUntil(at(11)), const Duration(hours: 1));

      // Half of it placed (after the end), half not.
      final mixed = SessionClock(
        startedAt: t0,
        pausedTotal: const Duration(minutes: 30),
      ).pause(at(12)).resume(at(12, 30));
      expect(mixed.pausedTotal, const Duration(hours: 1));
      expect(
        mixed.loggedUntil(at(11)),
        const Duration(hours: 1, minutes: 30),
      );
    });

    test('the pauses survive the store, a pause and a confirmation', () {
      final clock = SessionClock(
        startedAt: t0,
        taskId: 't1',
      ).pause(at(12)).resume(at(13));

      final back = SessionClock.decode(clock.encode())!;
      expect(back.encode(), clock.encode());
      expect(back.loggedUntil(at(11)), const Duration(hours: 2));

      final later = back.confirmedNow(at(14)).pause(at(15));
      expect(later.pauses, hasLength(1));
      expect(later.loggedUntil(at(11)), const Duration(hours: 2));
    });

    test('a pauses list that is not one is ignored, not fatal', () {
      final clock = SessionClock.fromMap({
        'startedAt': t0.millisecondsSinceEpoch,
        'pausedMs': 3600000,
        'pauses': [
          'soon',
          [1],
          [5, 4],
          ['a', 'b'],
        ],
      })!;
      expect(clock.pauses, isEmpty);
      expect(clock.loggedUntil(at(11)), const Duration(hours: 1));

      final notAList = SessionClock.fromMap({
        'startedAt': t0.millisecondsSinceEpoch,
        'pausedMs': 0,
        'pauses': 'none',
      })!;
      expect(notAList.pauses, isEmpty);
    });

    test('through the timer: paused 12 to 1, ended at 11, logs two hours',
        () async {
      final c = container();
      final timer = await sessionOn(c);
      now = at(12);
      await timer.pause();
      now = at(13);
      await timer.start();
      now = at(16);

      final outcome = await timer.stop(endedAt: at(11));

      expect(outcome.loggedSeconds, 2 * 3600);
      expect(server.tasks.single.totalSeconds, 2 * 3600);
    });

    test('through the timer: still paused at Stop, ended before the pause',
        () async {
      final c = container();
      final timer = await sessionOn(c);
      now = at(12);
      await timer.pause();
      now = at(16);

      final outcome = await timer.stop(endedAt: at(11));

      expect(outcome.loggedSeconds, 2 * 3600);
    });
  });

  group('Stop while a stop is in progress', () {
    test('T3 the second is ignored: one outcome, the time once', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      card.gate = Completer<void>(); // the first is still taking the card down

      final first = timer.stop();
      await Future<void>.delayed(Duration.zero);
      final second = timer.stop();
      await Future<void>.delayed(Duration.zero);
      card.gate!.complete();
      final outcomes = await Future.wait([first, second]);

      expect(server.tasks.single.totalSeconds, 1800, reason: 'time doubled');
      expect(outcomes.where((o) => o.loggedSeconds > 0), hasLength(1));
      expect(outcomes.last.loggedSeconds, 0);
      expect(outcomes.last.taskId, isNull);
      expect(store.saved, isNull);
      expect(c.read(timerControllerProvider).isActive, isFalse);
      expect(c.read(timerControllerProvider).stopping, isFalse);
    });

    test('two in the same breath', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));

      final outcomes = await Future.wait([timer.stop(), timer.stop()]);

      expect(outcomes.where((o) => o.loggedSeconds > 0), hasLength(1));
      expect(server.tasks.single.totalSeconds, 1800);
    });

    test('a milestone is reported once', () async {
      server = _Server([
        Task(id: 't1', name: 'Spanish', secondsByDay: {'2026-10-01': 19 * 3600}),
      ]);
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(hours: 2));
      card.gate = Completer<void>();

      final first = timer.stop();
      await Future<void>.delayed(Duration.zero);
      final second = timer.stop();
      card.gate!.complete();
      final outcomes = await Future.wait([first, second]);

      expect(outcomes.where((o) => o.reachedMilestone), hasLength(1));
    });

    test('and the next session can be stopped as usual', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      await Future.wait([timer.stop(), timer.stop()]);

      await timer.start();
      now = now.add(const Duration(minutes: 10));
      final outcome = await timer.stop();

      expect(outcome.loggedSeconds, 600);
      expect(server.tasks.single.totalSeconds, 1800 + 600);
    });
  });

  group('milestones crossed', () {
    test('two in one session are both reported, lowest first', () async {
      server = _Server([
        Task(id: 't1', name: 'Spanish', secondsByDay: {'2026-10-01': 19 * 3600}),
      ]);
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(hours: 22)); // 19h -> 41h

      final outcome = await timer.stop();

      expect(outcome.milestones, [20, 40]);
      expect(outcome.milestoneHours, 40);
      expect(outcome.isFirstMilestone, isTrue);
      expect(outcome.totalHours, 41);
    });

    test('one, and none', () async {
      server = _Server([
        Task(id: 't1', name: 'Spanish', secondsByDay: {'2026-10-01': 39 * 3600}),
      ]);
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(hours: 2));
      final crossed = await timer.stop();
      expect(crossed.milestones, [40]);
      expect(crossed.isFirstMilestone, isFalse);

      await timer.start();
      now = now.add(const Duration(hours: 1));
      final plain = await timer.stop();
      expect(plain.milestones, isEmpty);
      expect(plain.reachedMilestone, isFalse);
      expect(plain.milestoneHours, isNull);
    });
  });

  group('a Stop from the Lock Screen leaves no ghost', () {
    test('T7 the app coming forward while the session is being taken away',
        () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      card.gate = Completer<void>(); // ActivityKit's end() takes a moment

      final stopping = timer.stop(); // sondr://stop
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await timer.sync(); // the app is foregrounded by the same tap
      card.gate!.complete();
      await stopping;
      await Future<void>.delayed(const Duration(milliseconds: 1100));

      expect(store.saved, isNull);
      expect(timer.clock, isNull, reason: 'the clock came back in memory');
      expect(timer.isTicking, isFalse);
      expect(
        c.read(timerControllerProvider).isActive,
        isFalse,
        reason: 'Home shows a session that is stored nowhere',
      );
      expect(server.tasks.single.totalSeconds, 1800);
    });

    test('a read that went out before the stop and came back after it',
        () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      // Someone else's change to the session, so the read is not a no-op.
      store.saved = store.saved!.confirmedNow(now);

      final held = Completer<void>();
      store.holdNextRead = held;
      final reading = timer.sync(); // the foreground's re-read, in flight
      await Future<void>.delayed(Duration.zero);
      await timer.stop();
      held.complete(); // and only now does the old session arrive
      await reading;

      expect(store.saved, isNull);
      expect(timer.clock, isNull);
      expect(timer.isTicking, isFalse);
      expect(c.read(timerControllerProvider).isActive, isFalse);
    });

    test('a session started afterwards is read as usual', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      await timer.stop();

      await timer.start();
      // Paused from the Lock Screen: only the store knows.
      now = now.add(const Duration(minutes: 5));
      store.saved = store.saved!.pause(now);
      await timer.sync();

      expect(c.read(timerControllerProvider).status, TimerStatus.paused);
    });

    test('a Lock Screen Pause that lands after Stop does not bring it back',
        () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      // The intent read the running session before Stop cleared it...
      final seenByIntent = store.saved!;
      await timer.stop();
      expect(store.saved, isNull);
      // ...and writes it back, paused, after.
      store.saved = seenByIntent.pause(now);

      await timer.sync(); // the app comes forward
      expect(store.saved, isNull, reason: 'the stopped session is stored again');
      expect(timer.clock, isNull);
      expect(c.read(timerControllerProvider).isActive, isFalse);
    });

    test('nor does Start pick the stopped session up', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      final seenByIntent = store.saved!;
      await timer.stop();
      store.saved = seenByIntent.pause(now);

      now = t0.add(const Duration(hours: 2));
      await timer.start();
      expect(timer.clock!.startedAt, now, reason: 'a new session, not the old');
      now = now.add(const Duration(minutes: 10));
      final outcome = await timer.stop();
      expect(outcome.loggedSeconds, 600);
      expect(server.tasks.single.totalSeconds, 1800 + 600);
    });

    test('written over a NEW session, the stopped one is put right', () async {
      final c = container();
      final timer = await sessionOn(c);
      now = t0.add(const Duration(minutes: 30));
      final seenByIntent = store.saved!;
      await timer.stop();
      now = t0.add(const Duration(hours: 2));
      await timer.start();
      final started = now;
      store.saved = seenByIntent.pause(now); // the late write lands now

      await timer.sync();
      expect(timer.clock!.startedAt, started);
      expect(store.saved!.startedAt, started);
      expect(c.read(timerControllerProvider).isRunning, isTrue);
    });
  });

  group('on Home', () {
    late _Pushes pushes;

    Future<ProviderContainer> home(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
      addTearDown(tester.view.reset);
      pushes = _Pushes();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            nowProvider.overrideWithValue(() => now),
            sessionStoreProvider.overrideWithValue(store),
            tasksRepositoryProvider.overrideWithValue(server),
            liveActivityProvider.overrideWithValue(card),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            navigatorObservers: [pushes],
            home: const TimerScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final c = ProviderScope.containerOf(
        tester.element(find.byType(TimerScreen)),
      );
      c.read(selectedTaskIdProvider.notifier).select('t1');
      await tester.pumpAndSettle();
      return c;
    }

    Future<void> after(WidgetTester tester, Duration d) async {
      now = now.add(d);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> done(WidgetTester tester) =>
        tester.pumpWidget(const SizedBox.shrink());

    testWidgets('Stop tapped twice opens one camera', (tester) async {
      final c = await home(tester);
      await tester.tap(find.text('Start'));
      await after(tester, const Duration(minutes: 30));

      await tester.tap(find.text('Stop'));
      await tester.tap(find.text('Stop'), warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(pushes.routes, hasLength(1));
      expect(find.byType(SondrCameraScreen), findsOneWidget);
      expect(server.tasks.single.totalSeconds, 1800);
      expect(c.read(timerControllerProvider).isActive, isFalse);
      await done(tester);
    });

    testWidgets('the button and the Lock Screen card together: one camera',
        (tester) async {
      final c = await home(tester);
      await tester.tap(find.text('Start'));
      await after(tester, const Duration(minutes: 30));

      card.gate = Completer<void>(); // the first stop is held mid-way
      await tester.tap(find.text('Stop'));
      await tester.pump();
      await tester.pump();
      expect(server.tasks.single.totalSeconds, 1800, reason: 'credited');
      card.taps.add('stop');
      await tester.pump();
      await tester.pump();
      card.gate!.complete();
      await tester.pumpAndSettle();

      expect(pushes.routes, hasLength(1));
      expect(server.tasks.single.totalSeconds, 1800);
      expect(store.saved, isNull);
      expect(c.read(timerControllerProvider).isActive, isFalse);
      await done(tester);
    });

    testWidgets('Stop tapped twice on a milestone: one celebration',
        (tester) async {
      server.docs['t1'] = Task(
        id: 't1',
        name: 'Spanish',
        secondsByDay: {'2026-10-01': 19 * 3600 + 1800},
      ).toMap();
      await home(tester);
      await tester.tap(find.text('Start'));
      await after(tester, const Duration(minutes: 40));

      await tester.tap(find.text('Stop'));
      await tester.tap(find.text('Stop'), warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(pushes.routes, hasLength(1));
      expect(find.byType(MilestoneCelebrationScreen), findsOneWidget);
      await done(tester);
    });

    testWidgets('a milestone crossed by a session under a minute is celebrated',
        (tester) async {
      server.docs['t1'] = Task(
        id: 't1',
        name: 'Spanish',
        secondsByDay: {'2026-10-01': 20 * 3600 - 30},
      ).toMap();
      await home(tester);
      await tester.tap(find.text('Start'));
      await after(tester, const Duration(seconds: 40));

      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();

      final shown = tester.widget<MilestoneCelebrationScreen>(
        find.byType(MilestoneCelebrationScreen),
      );
      expect(shown.milestoneHours, 20);
      expect(shown.isFirst, isTrue);
      expect(shown.sessionSeconds, 40);
      expect(find.text('20 hrs'), findsOneWidget);
      await done(tester);
    });

    testWidgets('under a minute and no milestone: logged, and nothing opens',
        (tester) async {
      await home(tester);
      await tester.tap(find.text('Start'));
      await after(tester, const Duration(seconds: 40));

      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();

      expect(pushes.routes, isEmpty);
      expect(server.tasks.single.totalSeconds, 40);
      expect(find.textContaining('Logged'), findsOneWidget);
      // The notice clears itself.
      await tester.pump(const Duration(seconds: 3));
      await done(tester);
    });

    testWidgets('two milestones in one session are celebrated one after another',
        (tester) async {
      server.docs['t1'] = Task(
        id: 't1',
        name: 'Spanish',
        secondsByDay: {'2026-10-01': 19 * 3600},
      ).toMap();
      // A 22-hour session, confirmed as real along the way so nothing
      // asks about it: 19h -> 41h.
      store.saved = SessionClock(
        startedAt: t0,
        taskId: 't1',
        confirmedAt: const Duration(hours: 21),
      );
      now = t0.add(const Duration(hours: 22));
      await home(tester);

      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();

      MilestoneCelebrationScreen shown() => tester.widget(
        find.byType(MilestoneCelebrationScreen),
      );
      expect(shown().milestoneHours, 20, reason: 'lowest first');
      // Its own hours: passed at 20h, one hour into the session — not the
      // 41h and 22h the session ended on.
      expect(shown().totalHours, 20);
      expect(shown().cumulativeSeconds, 20 * 3600);
      expect(shown().sessionSeconds, 3600);
      expect(shown().isFirst, isTrue);
      expect(find.text("You've reached your first milestone"), findsOneWidget);
      expect(pushes.routes, hasLength(1), reason: 'one at a time');

      Navigator.of(tester.element(find.byType(MilestoneCelebrationScreen))).pop();
      await tester.pumpAndSettle();
      expect(shown().milestoneHours, 40);
      expect(shown().totalHours, 41, reason: 'the last one is the real total');
      expect(shown().cumulativeSeconds, 41 * 3600);
      expect(shown().sessionSeconds, 22 * 3600);
      expect(shown().isFirst, isFalse);
      expect(find.text("You've reached another milestone"), findsOneWidget);
      expect(pushes.routes, hasLength(2));

      Navigator.of(tester.element(find.byType(MilestoneCelebrationScreen))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(MilestoneCelebrationScreen), findsNothing);
      expect(pushes.routes, hasLength(2), reason: 'and no camera after');
      await done(tester);
    });

    testWidgets(
        'Stop on the Lock Screen card, the app coming forward as it lands: '
        'nothing stored, nothing on Home', (tester) async {
      final c = await home(tester);
      await tester.tap(find.text('Start'));
      await after(tester, const Duration(minutes: 30));
      expect(store.saved, isNotNull);

      card.gate = Completer<void>();
      card.taps.add('stop'); // sondr://stop
      await tester.pump();
      await tester.pump();
      // The tap is what brought the app forward.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      card.gate!.complete();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));

      final timer = c.read(timerControllerProvider.notifier);
      expect(store.saved, isNull, reason: 'the stored session');
      expect(timer.clock, isNull, reason: 'the in-memory clock');
      expect(timer.isTicking, isFalse);
      expect(c.read(timerControllerProvider).isActive, isFalse);
      expect(server.tasks.single.totalSeconds, 1800);
      expect(pushes.routes, hasLength(1), reason: 'its one camera');
      await done(tester);
    });
  });
}
