import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/utils/date.dart';
import 'package:sondr/features/habits/firestore_habits_repository.dart';
import 'package:sondr/features/habits/habits_providers.dart';
import 'package:sondr/features/habits/models/daily_habits.dart';

/// Midnight with the app open (audit before 122, item 13).
///
/// "Today" was worked out from the clock when the habits last changed, and
/// nothing made anything look again when the day did. An app left open
/// over midnight showed yesterday's ticks as today's and yesterday's
/// streak, until a tick or a relaunch.
void main() {
  late FakeFirebaseFirestore db;
  late DateTime now;
  late List<String> reads;

  Future<void> seedDay(DateTime day, {required bool done}) => db
      .doc('users/me/habitDays/${DayKey.of(day)}')
      .set(DailyHabits(
        dayKey: DayKey.of(day),
        ticks: [HabitTick(habitId: 'read', name: 'read', done: done)],
      ).toMap());

  Future<ProviderContainer> open(WidgetTester tester) async {
    final container = ProviderContainer(
      overrides: [
        habitsNowProvider.overrideWithValue(() => now),
        habitsRepositoryProvider.overrideWith(
          (ref) => FirestoreHabitsRepository(
            db: db,
            uid: 'me',
            now: () => now,
            onRead: (what, _) => reads.add(what),
          ),
        ),
      ],
    );
    // Held open, as the timer screen holds them.
    container.listen(todayHabitsProvider, (_, _) {});
    container.listen(habitStreakProvider, (_, _) {});
    container.listen(habitStreakForProvider('read'), (_, _) {});
    await tester.runAsync(() => container.read(habitsProvider.future));
    await tester.pump();
    return container;
  }

  /// Let the clock and the timers run [by], then let the reads land.
  Future<void> pass(WidgetTester tester, Duration by) async {
    now = now.add(by);
    await tester.pump(by);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }

  /// A test with the app open, closed again before the test framework
  /// counts timers — the midnight timer is the thing under test.
  void day(String name, Future<void> Function(WidgetTester, ProviderContainer) body) {
    testWidgets(name, (tester) async {
      final c = await open(tester);
      try {
        await body(tester, c);
      } finally {
        c.dispose();
      }
    });
  }

  setUp(() async {
    db = FakeFirebaseFirestore();
    reads = [];
    // 23:50 on the 20th; done on the 19th, and done today.
    now = DateTime(2026, 10, 20, 23, 50);
    await db.doc('users/me/meta/habitList').set({
      'items': [
        {'id': 'read', 'name': 'read'},
      ],
    });
    await seedDay(DateTime(2026, 10, 19), done: true);
    await seedDay(DateTime(2026, 10, 20), done: true);
  });

  day('before midnight: today is the 20th, ticked, streak 1', (tester, c) async {
    expect(c.read(habitsDayProvider), '2026-10-20');
    expect(c.read(todayHabitsProvider)!.ticks.single.done, isTrue);
    expect(c.read(habitStreakProvider), 1);
  });

  day('past midnight the list is the new day\'s, nothing ticked', (tester, c) async {
    await pass(tester, const Duration(minutes: 11));

    expect(c.read(habitsDayProvider), '2026-10-21');
    final today = c.read(todayHabitsProvider);
    expect(today, isNotNull);
    expect(today!.dayKey, '2026-10-21');
    expect(today.ticks.single.done, isFalse);
    expect(c.read(habitsTodayProgressProvider), 0);
  });

  day('and the day that ended counts: both streaks go to 2', (tester, c) async {
    await pass(tester, const Duration(minutes: 11));
    expect(c.read(habitStreakProvider), 2);
    expect(c.read(habitStreakForProvider('read')), 2);
  });

  day('the new day is written, and yesterday is left as it ended', (tester, c) async {
    await pass(tester, const Duration(minutes: 11));
    final today = await tester.runAsync(() => db.doc('users/me/habitDays/2026-10-21').get());
    final yesterday = await tester.runAsync(() => db.doc('users/me/habitDays/2026-10-20').get());
    expect(today!.exists, isTrue);
    expect(DailyHabits.fromMap('2026-10-20', yesterday!.data()!).ticks.single.done, isTrue);
  });

  day('it does not read the history again, and never goes back to loading', (tester, c) async {
    reads.clear();
    final loading = <bool>[];
    c.listen(habitsProvider, (_, next) => loading.add(next.isLoading));
    await pass(tester, const Duration(minutes: 11));
    expect(reads, isNot(contains('history')));
    expect(loading, isNot(contains(true)));
  });

  day('a clock that jumps a day is caught within the hour', (tester, c) async {
    // Nine in the morning, then the phone lands a day ahead.
    now = DateTime(2026, 10, 20, 9);
    c.read(habitsDayProvider.notifier).check();
    now = DateTime(2026, 10, 21, 9);
    await tester.pump(kHabitsDayCheck);
    expect(c.read(habitsDayProvider), '2026-10-21');
  });

  day('nothing changes while the day has not', (tester, c) async {
    reads.clear();
    await pass(tester, const Duration(minutes: 5));
    expect(c.read(habitsDayProvider), '2026-10-20');
    expect(reads, isEmpty);
  });
}
