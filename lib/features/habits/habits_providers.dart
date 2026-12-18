import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import '../../core/utils/date.dart';
import 'firestore_habits_repository.dart';
import 'habits_repository.dart';
import 'local_habits_repository.dart';
import 'models/daily_habits.dart';

/// The active [HabitsRepository]. Firestore when Firebase is ready and
/// selected, otherwise the local in-memory implementation.
final habitsRepositoryProvider = Provider<HabitsRepository>((ref) {
  final uid = ref.watch(currentUidProvider);
  if (kUseFirebase && ref.watch(firebaseReadyProvider) && uid != null) {
    return FirestoreHabitsRepository(
      db: FirebaseFirestore.instance,
      uid: uid,
      now: ref.watch(habitsNowProvider),
    );
  }
  return LocalHabitsRepository();
});

/// The clock habits go by. A seam, so a test can carry it past midnight.
final habitsNowProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// How long past midnight the day is looked at again. A timer that fires a
/// hair early would find it still yesterday and wait a whole day more.
const Duration kHabitsDayMargin = Duration(seconds: 1);

/// The longest the day goes unchecked. Midnight is the wake-up that
/// matters; this one catches a clock that moved under the app — a flight,
/// a time zone, the clocks changing — which no timer set beforehand knows
/// about.
const Duration kHabitsDayCheck = Duration(hours: 1);

/// Today's day key, and it changes at midnight while the app is open.
///
/// Everything here that says "today" used to work it out from the clock
/// once, when the habits last changed — so an app left open over midnight
/// went on showing yesterday's ticks as today's, and yesterday's streak,
/// until something else made it look again. Whatever means "today"
/// watches this instead.
class HabitsDay extends Notifier<String> {
  Timer? _timer;

  DateTime _now() => ref.read(habitsNowProvider)();

  @override
  String build() {
    ref.onDispose(() => _timer?.cancel());
    final now = _now();
    _wait(now);
    return DayKey.of(now);
  }

  void _wait(DateTime now) {
    final midnight = DateTime(now.year, now.month, now.day + 1);
    final until = midnight.difference(now) + kHabitsDayMargin;
    _timer?.cancel();
    _timer = Timer(until < kHabitsDayCheck ? until : kHabitsDayCheck, check);
  }

  /// Look at the clock again. Called by the timer, and safe to call at any
  /// time: it changes nothing unless the day has.
  void check() {
    final now = _now();
    final today = DayKey.of(now);
    if (today != state) state = today;
    _wait(now);
  }
}

final habitsDayProvider = NotifierProvider<HabitsDay, String>(HabitsDay.new);

/// Owns the habit list and per-day records, exposing the mutations the
/// checklist needs. Async to match the eventual backend; the local repository
/// resolves instantly.
class HabitsController extends AsyncNotifier<HabitsState> {
  @override
  Future<HabitsState> build() {
    // A new day: yesterday as it ended, and today begun. Listened for, not
    // watched — a rebuild would put the whole app behind a loading state
    // at midnight; this swaps the state in when it is ready.
    ref.listen(habitsDayProvider, (_, _) => _rollOver());
    return ref.watch(habitsRepositoryProvider).fetch();
  }

  Future<void> _rollOver() async {
    // Nothing loaded yet: the fetch on its way reads the new day itself.
    if (!state.hasValue) return;
    try {
      final rolled = await _repo.rollOver();
      if (ref.mounted) state = AsyncData(rolled);
    } catch (_) {
      // No network at midnight. The day key has moved on regardless, so
      // the screen already shows today with nothing ticked, and the next
      // tick or launch writes the record.
    }
  }

  HabitsRepository get _repo => ref.read(habitsRepositoryProvider);

  Future<void> toggle(String habitId) async {
    state = AsyncData(await _repo.toggle(habitId));
  }

  Future<void> addHabit(String name) async {
    if (name.trim().isEmpty) return;
    state = AsyncData(await _repo.addHabit(name));
  }

  Future<void> removeHabit(String habitId) async {
    state = AsyncData(await _repo.removeHabit(habitId));
  }
}

final habitsProvider =
    AsyncNotifierProvider<HabitsController, HabitsState>(HabitsController.new);

/// Today's habit record (the editable checklist source), or null while loading.
final todayHabitsProvider = Provider<DailyHabits?>((ref) {
  final state = ref.watch(habitsProvider).value;
  if (state == null) return null;
  return state.days[ref.watch(habitsDayProvider)];
});

/// Inner-ring value: today's habits completed ÷ total. Reads from the real
/// record now (replaces the step-2 placeholder); the timer screen is unchanged.
final habitsTodayProgressProvider = Provider<double>((ref) {
  return ref.watch(todayHabitsProvider)?.progress ?? 0.0;
});

/// Day streak: the number of consecutive **fully-completed** days ending **at
/// yesterday** (a day is complete only if it had at least one habit and every
/// one was checked). It counts up to and including yesterday, so it is stable
/// all day and only changes at midnight — completing today's list does not bump
/// it until the day passes. A missing or incomplete day stops the count; an
/// empty-list day can't extend it. Editing the live list leaves it untouched
/// (it reads only frozen past days). Starts at 0.
final habitStreakProvider = Provider<int>((ref) {
  final state = ref.watch(habitsProvider).value;
  if (state == null) return 0;

  final now = DayKey.parse(ref.watch(habitsDayProvider));
  var cursor = DateTime(now.year, now.month, now.day)
      .subtract(const Duration(days: 1));
  var streak = 0;
  while (true) {
    final record = state.days[DayKey.of(cursor)];
    if (record == null || record.total == 0 || record.completed != record.total) {
      break;
    }
    streak++;
    cursor = DateTime(cursor.year, cursor.month, cursor.day)
        .subtract(const Duration(days: 1));
  }
  return streak;
});

/// Consecutive days ending at YESTERDAY on which one habit was done.
///
/// The same semantics as [habitStreakProvider], read per habit: it looks only
/// at frozen past days, so it is stable all day and ticking a habit now does
/// not bump its streak until the day passes. A day the habit did not exist on,
/// or existed and was not done, stops the count.
///
/// Zero is "nothing to show" — a habit added today has no streak yet, and a
/// bare 0 beside its name would read as a score rather than as a start.
final habitStreakForProvider = Provider.family<int, String>((ref, habitId) {
  final state = ref.watch(habitsProvider).value;
  if (state == null) return 0;

  final now = DayKey.parse(ref.watch(habitsDayProvider));
  var cursor = DateTime(
    now.year,
    now.month,
    now.day,
  ).subtract(const Duration(days: 1));
  var streak = 0;
  while (true) {
    final record = state.days[DayKey.of(cursor)];
    final tick = record?.ticks.where((t) => t.habitId == habitId).firstOrNull;
    if (tick == null || !tick.done) break;
    streak++;
    cursor = DateTime(
      cursor.year,
      cursor.month,
      cursor.day,
    ).subtract(const Duration(days: 1));
  }
  return streak;
});
