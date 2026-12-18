import 'package:cloud_firestore/cloud_firestore.dart';

import '../../core/utils/date.dart';
import 'habits_repository.dart';
import 'models/daily_habits.dart';
import 'models/habit.dart';

/// Firestore-backed [HabitsRepository].
///
///  * Live ordered list → `users/{uid}/meta/habitList` = `{ items: [{id,name}] }`.
///  * Per-day records → `users/{uid}/habitDays/{dayKey}` = `{ ticks: [...] }`.
///
/// Immutable history is preserved the same way as the local repository:
/// [_syncToday] only ever writes **today's** day document (rebuilt from the
/// live list, preserving which habits were checked). Past day documents are
/// read but never rewritten, so renaming or removing a habit can't alter the
/// past.
///
/// **The history is read once.** [fetch] reads every day and keeps it; a
/// tick, an add or a remove then reads the live list and the days from the
/// last one this phone looked at onward — today's document, on any
/// ordinary day — and nothing older. Every one of them used to read the
/// whole history again: a year of habits was some 366 documents a tick.
/// What that leaves unread is a past day written by another phone after
/// this one read it; it is seen at the next [fetch] (a launch, an account
/// change), not at the next tick.
class FirestoreHabitsRepository implements HabitsRepository {
  FirestoreHabitsRepository({
    required this.db,
    required this.uid,
    DateTime Function()? now,
    this.onRead,
  }) : _now = now ?? DateTime.now;

  final FirebaseFirestore db;
  final String uid;
  final DateTime Function() _now;

  /// Each read as it is made: what was asked for, and the documents it
  /// returned. For the test that counts them.
  final void Function(String what, int documents)? onRead;

  /// Every day read so far, and the day that was today when it was last
  /// brought up to date. Null until the first [fetch].
  Map<String, DailyHabits>? _days;
  String? _through;

  DocumentReference<Map<String, dynamic>> get _listDoc =>
      db.collection('users').doc(uid).collection('meta').doc('habitList');

  CollectionReference<Map<String, dynamic>> get _daysCol =>
      db.collection('users').doc(uid).collection('habitDays');

  String get _today => DayKey.of(_now());

  Future<List<Habit>> _readLive() async {
    final doc = await _listDoc.get();
    onRead?.call('list', 1);
    final items = (doc.data()?['items'] as List?) ?? const [];
    return [
      for (final i in items)
        if (i is Map) Habit.fromMap(Map<String, dynamic>.from(i)),
    ];
  }

  Future<void> _writeLive(List<Habit> live) async {
    await _listDoc.set({'items': [for (final h in live) h.toMap()]});
  }

  /// The whole history, read and kept.
  Future<Map<String, DailyHabits>> _readAllDays() async {
    final today = _today;
    final snap = await _daysCol.get();
    onRead?.call('history', snap.docs.length);
    final days = {
      for (final d in snap.docs) d.id: DailyHabits.fromMap(d.id, d.data()),
    };
    _days = days;
    _through = today;
    return days;
  }

  /// The history as kept, brought up to date: only the days from the last
  /// one looked at onward are read again. That is today's document while
  /// the day has not changed; after midnight it is the day that has just
  /// ended as well — read once more, since another phone may have ticked
  /// it after this one last looked — and any day since. Day keys are
  /// `YYYY-MM-DD`, so they sort as dates and the range is one query.
  Future<Map<String, DailyHabits>> _readDays() async {
    final kept = _days;
    final through = _through;
    if (kept == null || through == null) return _readAllDays();
    final today = _today;
    // Today is always in the range, even when the clock has gone back —
    // a flight west — and today is a day before the last one looked at.
    final from = today.compareTo(through) < 0 ? today : through;
    final snap = await _daysCol
        .where(FieldPath.documentId, isGreaterThanOrEqualTo: from)
        .get();
    onRead?.call('recent', snap.docs.length);
    for (final d in snap.docs) {
      kept[d.id] = DailyHabits.fromMap(d.id, d.data());
    }
    _through = today;
    return kept;
  }

  /// Rebuild today's record from the live list (preserving checks). Mutates
  /// [days] in place and returns the synced record, with whether it is
  /// what is stored already. Past days are left untouched.
  ({DailyHabits record, bool stored}) _syncedToday(
    List<Habit> live,
    Map<String, DailyHabits> days,
  ) {
    final today = _today;
    final existing = days[today];
    final done = <String>{
      if (existing != null)
        for (final t in existing.ticks)
          if (t.done) t.habitId,
    };
    final synced = DailyHabits(
      dayKey: today,
      ticks: [
        for (final h in live)
          HabitTick(habitId: h.id, name: h.name, done: done.contains(h.id)),
      ],
    );
    days[today] = synced;
    return (record: synced, stored: existing != null && _same(existing, synced));
  }

  static bool _same(DailyHabits a, DailyHabits b) {
    if (a.ticks.length != b.ticks.length) return false;
    for (var i = 0; i < a.ticks.length; i++) {
      final x = a.ticks[i], y = b.ticks[i];
      if (x.habitId != y.habitId || x.name != y.name || x.done != y.done) return false;
    }
    return true;
  }

  /// [_syncedToday], persisted — unless today's document says exactly
  /// that already, which it does at every launch after the day's first.
  Future<DailyHabits> _syncToday(
    List<Habit> live,
    Map<String, DailyHabits> days,
  ) async {
    final synced = _syncedToday(live, days);
    if (!synced.stored) {
      await _daysCol.doc(synced.record.dayKey).set(synced.record.toMap());
    }
    return synced.record;
  }

  /// The state handed out: its own map, so what the screen holds is not
  /// changed under it by the next read.
  HabitsState _stateOf(List<Habit> live, Map<String, DailyHabits> days) =>
      HabitsState(liveList: live, days: Map.of(days));

  /// The launch read, and the refresh: the whole history, afresh.
  @override
  Future<HabitsState> fetch() async {
    final live = await _readLive();
    final days = await _readAllDays();
    await _syncToday(live, days);
    return _stateOf(live, days);
  }

  /// Midnight, with the app open: the day that has just ended is read once
  /// more (another phone may have ticked it), and today's document is
  /// begun. The rest of the history is the one already held.
  @override
  Future<HabitsState> rollOver() async {
    final live = await _readLive();
    final days = await _readDays();
    await _syncToday(live, days);
    return _stateOf(live, days);
  }

  @override
  Future<HabitsState> toggle(String habitId) async {
    final live = await _readLive();
    final days = await _readDays();
    // One write, of the day as ticked: the day as synced, written first,
    // was written over a moment later.
    final toggled = _syncedToday(live, days).record.withToggled(habitId);
    await _daysCol.doc(toggled.dayKey).set(toggled.toMap());
    days[toggled.dayKey] = toggled;
    return _stateOf(live, days);
  }

  @override
  Future<HabitsState> addHabit(String name) async {
    final live = await _readLive();
    // FIRST, not last: the field that creates a habit opens at the top of
    // the list, so the name has to appear where it was typed.
    live.insert(0, Habit(id: _daysCol.doc().id, name: name.trim()));
    await _writeLive(live);
    final days = await _readDays();
    await _syncToday(live, days);
    return _stateOf(live, days);
  }

  @override
  Future<HabitsState> removeHabit(String habitId) async {
    final live = await _readLive()
      ..removeWhere((h) => h.id == habitId);
    await _writeLive(live);
    final days = await _readDays();
    await _syncToday(live, days);
    return _stateOf(live, days);
  }
}
