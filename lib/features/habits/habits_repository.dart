import 'models/daily_habits.dart';

/// Data-access seam for habits. The app depends only on this interface; the
/// in-memory implementation backs it today and Firebase drops in later. Every
/// mutation returns the resulting [HabitsState] so callers don't re-fetch.
abstract interface class HabitsRepository {
  Future<HabitsState> fetch();

  /// The day has changed with the app open: the same state, brought up to
  /// the new day — yesterday as it ended, and today's record begun from the
  /// live list with nothing ticked. Cheaper than [fetch]: the history
  /// already held is not read again.
  Future<HabitsState> rollOver();

  /// Toggle a habit's completion for *today* only (past days are immutable).
  Future<HabitsState> toggle(String habitId);

  /// Append a new habit to the live list (applies from today forward).
  Future<HabitsState> addHabit(String name);

  /// Remove a habit from the live list. Past days keep it; today drops it.
  Future<HabitsState> removeHabit(String habitId);
}
