import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/utils/date.dart';
import 'package:sondr/features/habits/firestore_habits_repository.dart';
import 'package:sondr/features/habits/models/daily_habits.dart';

/// The Firestore habits store: what it reads, and that reading less has
/// changed nothing it answers.
///
/// Every tick used to read the whole history again — a year of habits was
/// some 366 documents a tick. The history is read once now, at [fetch];
/// after it a tick reads the live list and today's document.
void main() {
  late FakeFirebaseFirestore db;
  late DateTime now;
  late List<(String, int)> reads;

  /// Documents billed: one a document, and one for a query that finds none.
  int billed() => reads.fold(0, (sum, r) => sum + (r.$2 == 0 ? 1 : r.$2));

  FirestoreHabitsRepository repo() => FirestoreHabitsRepository(
    db: db,
    uid: 'me',
    now: () => now,
    onRead: (what, n) => reads.add((what, n)),
  );

  String key(DateTime d) => DayKey.of(d);

  Future<void> seedDay(DateTime day, Map<String, bool> ticks) => db
      .doc('users/me/habitDays/${key(day)}')
      .set(DailyHabits(
        dayKey: key(day),
        ticks: [
          for (final e in ticks.entries) HabitTick(habitId: e.key, name: e.key, done: e.value),
        ],
      ).toMap());

  Future<Map<String, bool>> stored(DateTime day) async {
    final doc = await db.doc('users/me/habitDays/${key(day)}').get();
    return {
      for (final t in DailyHabits.fromMap(doc.id, doc.data() ?? const {}).ticks) t.habitId: t.done,
    };
  }

  /// A year of history ending yesterday, every day done, and two habits.
  Future<void> seedYear() async {
    await db.doc('users/me/meta/habitList').set({
      'items': [
        {'id': 'read', 'name': 'read'},
        {'id': 'run', 'name': 'run'},
      ],
    });
    for (var i = 1; i <= 365; i++) {
      await seedDay(now.subtract(Duration(days: i)), {'read': true, 'run': true});
    }
  }

  setUp(() {
    db = FakeFirebaseFirestore();
    now = DateTime(2026, 12, 13, 9);
    reads = [];
  });

  group('what is read', () {
    test('a launch reads the list and the whole history, once', () async {
      await seedYear();
      final state = await repo().fetch();
      expect(reads, [('list', 1), ('history', 365)]);
      expect(state.days, hasLength(366), reason: 'the year, and today');
    });

    test('a tick reads the list and today — not the year again', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      reads.clear();

      final state = await r.toggle('read');
      expect(reads, [('list', 1), ('recent', 1)]);
      expect(billed(), 2, reason: 'it was 366: the list and every day');
      // And nothing of the answer is missing for it.
      expect(state.days, hasLength(366));
      expect(state.days[key(now)]!.ticks.map((t) => (t.habitId, t.done)), [('read', true), ('run', false)]);
      expect(await stored(now), {'read': true, 'run': false});
    });

    test('ten ticks, an add and a remove: two documents each', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      reads.clear();
      for (var i = 0; i < 10; i++) {
        await r.toggle(i.isEven ? 'read' : 'run');
      }
      final added = await r.addHabit('stretch');
      await r.removeHabit(added.liveList.first.id);
      expect(billed(), 24);
      expect(reads.where((x) => x.$1 == 'history'), isEmpty);
    });

    test('a tick before any fetch still has the whole history to answer with', () async {
      await seedYear();
      final state = await repo().toggle('read');
      expect(reads, [('list', 1), ('history', 365)]);
      expect(state.days, hasLength(366));
    });

    test('a fetch always reads afresh: the refresh an account change asks for', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      // Another phone's late write to a day long past.
      final old = now.subtract(const Duration(days: 40));
      await seedDay(old, {'read': false, 'run': true});
      final ticked = await r.toggle('read');
      expect(ticked.days[key(old)]!.completed, 2, reason: 'not seen by a tick any more');
      final fresh = await r.fetch();
      expect(fresh.days[key(old)]!.completed, 1, reason: 'seen at the next fetch');
    });
  });

  group('what is written', () {
    test('a launch that changes nothing writes nothing; a tick writes the day once', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      final first = (await db.doc('users/me/habitDays/${key(now)}').get()).data();
      expect(first, isNotNull, reason: "the day's first launch makes today's record");

      var writes = 0;
      final sub = db.collection('users/me/habitDays').snapshots().skip(1).listen((_) => writes++);
      await repo().fetch();
      await Future<void>.delayed(Duration.zero);
      expect(writes, 0, reason: 'today is as stored already');
      await r.toggle('read');
      await Future<void>.delayed(Duration.zero);
      expect(writes, 1);
      await sub.cancel();
    });
  });

  group('nothing on screen changes', () {
    test('ticks are kept through a fetch, an add and a remove, as before', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      await r.toggle('run');
      final added = await r.addHabit(' stretch ');
      expect(added.liveList.map((h) => h.name), ['stretch', 'read', 'run'], reason: 'first, and trimmed');
      expect(added.days[key(now)]!.ticks.map((t) => (t.name, t.done)), [('stretch', false), ('read', false), ('run', true)]);
      final removed = await r.removeHabit('read');
      expect(removed.days[key(now)]!.ticks.map((t) => (t.name, t.done)), [('stretch', false), ('run', true)]);
      // The past is not rewritten by any of it.
      final yesterday = now.subtract(const Duration(days: 1));
      expect(await stored(yesterday), {'read': true, 'run': true});
      expect(removed.days[key(yesterday)]!.ticks.map((t) => t.habitId), ['read', 'run']);
      // Unticking.
      final off = await r.toggle('run');
      expect(off.days[key(now)]!.completed, 0);
    });

    test('a state handed out is not changed by the next tick', () async {
      await seedYear();
      final r = repo();
      final before = await r.fetch();
      await r.toggle('read');
      expect(before.days[key(now)]!.completed, 0);
    });

    test('midnight: the new day starts unticked, the day just ended is kept as ticked, and the streak has it', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      await r.toggle('read');
      await r.toggle('run');
      final yesterday = now;
      reads.clear();

      now = DateTime(2026, 12, 14, 0, 5);
      final state = await r.toggle('read');
      expect(reads, [('list', 1), ('recent', 1)], reason: 'the day just ended, once more; today has no record yet');
      expect(state.days[key(now)]!.ticks.map((t) => (t.habitId, t.done)), [('read', true), ('run', false)]);
      expect(state.days[key(yesterday)]!.completed, 2);
      expect(await stored(yesterday), {'read': true, 'run': true}, reason: 'the past is not rewritten');
      expect(state.days, hasLength(367));
      // Every day back from yesterday is whole: the streak's chain is unbroken.
      for (var i = 1; i <= 366; i++) {
        final d = state.days[key(DateTime(2026, 12, 14).subtract(Duration(days: i)))];
        expect(d != null && d.total > 0 && d.completed == d.total, isTrue, reason: 'day -$i');
      }

      reads.clear();
      await r.toggle('run');
      expect(reads, [('list', 1), ('recent', 1)], reason: 'and from then on, today alone');
    });

    test('another phone ticked today: a tick here keeps its tick', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      await seedDay(now, {'read': false, 'run': true});
      final state = await r.toggle('read');
      expect(state.days[key(now)]!.completed, 2);
      expect(await stored(now), {'read': true, 'run': true});
    });

    test('another phone ticked late last night, this one left open over midnight: seen at the first tick of the new day', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      final yesterday = now;
      // 23:50 on the other phone, after this one last looked.
      await seedDay(yesterday, {'read': true, 'run': true});
      now = DateTime(2026, 12, 14, 8);
      final state = await r.toggle('read');
      expect(state.days[key(yesterday)]!.completed, 2);
    });

    test('left open for days while another phone was used: every day since is read, and no more', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      await seedDay(DateTime(2026, 12, 14), {'read': true, 'run': true});
      await seedDay(DateTime(2026, 12, 15), {'read': true, 'run': false});
      now = DateTime(2026, 12, 16, 8);
      reads.clear();
      final state = await r.toggle('read');
      expect(reads, [('list', 1), ('recent', 3)], reason: 'the 13th, 14th and 15th');
      expect(state.days[key(DateTime(2026, 12, 14))]!.completed, 2);
      expect(state.days[key(DateTime(2026, 12, 15))]!.completed, 1);
    });

    test('the clock gone back a day: today is still read', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      now = DateTime(2026, 12, 12, 23);
      await seedDay(now, {'read': false, 'run': true});
      final state = await r.toggle('read');
      expect(state.days[key(now)]!.completed, 2);
    });

    test('a past day another phone wrote late, older than the day just ended: not seen until the next fetch', () async {
      await seedYear();
      final r = repo();
      await r.fetch();
      final old = now.subtract(const Duration(days: 3));
      await seedDay(old, {'read': true, 'run': false});
      now = DateTime(2026, 12, 14, 8);
      final state = await r.toggle('read');
      expect(state.days[key(old)]!.completed, 2, reason: 'as this phone read it at launch');
      expect((await r.fetch()).days[key(old)]!.completed, 1);
    });
  });
}
