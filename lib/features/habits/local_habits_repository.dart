import '../../core/utils/date.dart';
import 'habits_repository.dart';
import 'models/daily_habits.dart';
import 'models/habit.dart';

/// In-memory [HabitsRepository] for local-first development.
///
/// Source of truth is the live ordered list plus a per-day record map. The
/// immutable-history rule lives here: [_syncToday] rebuilds *only* today's
/// record from the live list (preserving which habits were already checked);
/// past days are never touched once written, so editing the list applies
/// forward only.
class LocalHabitsRepository implements HabitsRepository {
  LocalHabitsRepository() {
    _seed();
  }

  final List<Habit> _live = [];
  final Map<String, DailyHabits> _days = {};
  int _idCounter = 0;

  String _nextId() => 'habit_${_idCounter++}';

  void _seed() {
    _live.addAll([
      Habit(id: _nextId(), name: '6AM wake'),
      Habit(id: _nextId(), name: 'Make bed'),
      Habit(id: _nextId(), name: 'Cold shower'),
      Habit(id: _nextId(), name: 'Morning run'),
      Habit(id: _nextId(), name: '50 press ups'),
    ]);

    // Seed the previous three days as fully-completed frozen snapshots, so the
    // streak (consecutive complete days up to yesterday) reads 3. These stay
    // put when the live list later changes (immutable history).
    // Counted on the calendar, not in hours: the night after the clocks go
    // back, now minus 24 hours is still today, and the seed wrote one day
    // twice and the streak read 2.
    final now = DateTime.now();
    for (var ago = 1; ago <= 3; ago++) {
      final key = DayKey.of(DateTime(now.year, now.month, now.day - ago));
      _days[key] = DailyHabits(
        dayKey: key,
        ticks: [
          for (final h in _live)
            HabitTick(habitId: h.id, name: h.name, done: true),
        ],
      );
    }

    // Today starts with the first two checked.
    _syncToday();
    final today = DayKey.of(DateTime.now());
    _days[today] = _days[today]!
        .withToggled(_live[0].id)
        .withToggled(_live[1].id);
  }

  /// Rebuild today's record from the live list, preserving done flags. New
  /// habits arrive unchecked; removed habits drop off; past days are untouched.
  void _syncToday() {
    final today = DayKey.of(DateTime.now());
    final existing = _days[today];
    final done = <String>{
      if (existing != null)
        for (final t in existing.ticks)
          if (t.done) t.habitId,
    };
    _days[today] = DailyHabits(
      dayKey: today,
      ticks: [
        for (final h in _live)
          HabitTick(habitId: h.id, name: h.name, done: done.contains(h.id)),
      ],
    );
  }

  HabitsState _snapshot() {
    _syncToday();
    return HabitsState(
      liveList: List.unmodifiable(_live),
      days: Map.unmodifiable(_days),
    );
  }

  @override
  Future<HabitsState> fetch() async => _snapshot();

  @override
  Future<HabitsState> rollOver() async => _snapshot();

  @override
  Future<HabitsState> toggle(String habitId) async {
    _syncToday();
    final today = DayKey.of(DateTime.now());
    _days[today] = _days[today]!.withToggled(habitId);
    return _snapshot();
  }

  @override
  Future<HabitsState> addHabit(String name) async {
    // FIRST, not last: the field that creates a habit opens at the top of
    // the list, so the name has to appear where it was typed.
    _live.insert(0, Habit(id: _nextId(), name: name.trim()));
    return _snapshot();
  }

  @override
  Future<HabitsState> removeHabit(String habitId) async {
    _live.removeWhere((h) => h.id == habitId);
    return _snapshot();
  }
}
