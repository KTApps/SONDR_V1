import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../presence/presence_repository.dart';
import '../tasks/models/task.dart';
import '../tasks/tasks_providers.dart';
import 'live_activity.dart';
import 'session_clock.dart';
import 'session_store.dart';

/// Lifecycle of the manual timer for the current session.
enum TimerStatus { idle, running, paused }

/// Immutable snapshot of the running timer. [sessionElapsed] is the time of the
/// in-progress session only; it is committed to the selected task's history on
/// [TimerController.stop].
class TimerState {
  const TimerState({
    this.status = TimerStatus.idle,
    this.sessionElapsed = Duration.zero,
    this.stopping = false,
    this.sessionKey,
    this.creditedSeconds = 0,
  });

  final TimerStatus status;
  final Duration sessionElapsed;

  /// The key the session will be credited under ([Task.sessionKey] of its
  /// start), or null with no session.
  ///
  /// For a session part of which is already credited (kept after a save
  /// that was not confirmed), the key of the part that is not; see
  /// [SessionClock.creditKey].
  final String? sessionKey;

  /// The seconds of [sessionElapsed] already credited under an earlier
  /// key, and so already in the task's own figures.
  final int creditedSeconds;

  /// Stop has been pressed and the session is being credited; it is gone
  /// once that lands.
  final bool stopping;

  bool get isRunning => status == TimerStatus.running;

  /// Whether the app is held on Home with the tabs away: a running session,
  /// and one being stopped. A paused session lets go.
  bool get holdsHome => isRunning || stopping;

  /// True when a session exists (running or paused) — i.e. there is elapsed
  /// time not yet committed. Used to lock task switching mid-session.
  bool get isActive => status != TimerStatus.idle;

  TimerState copyWith({
    TimerStatus? status,
    Duration? sessionElapsed,
    bool? stopping,
  }) {
    return TimerState(
      status: status ?? this.status,
      sessionElapsed: sessionElapsed ?? this.sessionElapsed,
      stopping: stopping ?? this.stopping,
      sessionKey: sessionKey,
      creditedSeconds: creditedSeconds,
    );
  }

  /// The session's seconds still to be added to [task]'s own figures, for
  /// anything that shows the task with the session folded in.
  ///
  /// Zero once the task carries this session's credit: Stop credits the
  /// task under [sessionKey] before the session is taken away, and in
  /// between the task's totals already hold the time. Asking the task —
  /// rather than watching the clock — is right whenever the credit lands:
  /// at once online, or only when the write is acknowledged offline.
  int pendingSecondsFor(Task? task) {
    final key = sessionKey;
    if (task == null || key == null || task.hasCredited(key)) return 0;
    final pending = sessionElapsed.inSeconds - creditedSeconds;
    return pending < 0 ? 0 : pending;
  }
}

/// Drives the manual timer. Manual by design — no GPS or sensors; the user
/// starts, pauses, and stops to record real effort.
///
/// Elapsed time is DERIVED from wall-clock timestamps, never accumulated by
/// the ticker. The ticker exists only to repaint once a second: it could
/// miss every tick for an hour and the answer would still be right. That is
/// the whole point — a ticker stops firing the moment iOS suspends the app,
/// so the old counter treated a locked phone as time that never happened.
///
/// The session is written to [SessionStore] whenever it changes, so iOS
/// reclaiming the app mid-session loses nothing: the next launch reads the
/// start time back and carries on.
class TimerController extends Notifier<TimerState> {
  Timer? _ticker;
  SessionClock? _clock;
  _Resync? _observer;

  /// Between Stop and the session being gone.
  bool _stopping = false;

  /// The last thing written to the store, so an unchanged clock is not
  /// written again.
  String? _written;

  /// While [discard] is taking the session away, and how many times it has
  /// begun to.
  ///
  /// The stored session outlives the in-memory one for a moment — the card
  /// comes down first, and that is a platform call. A [sync] in that
  /// moment (the app coming forward as a Lock Screen Stop lands) read the
  /// session that was about to be cleared and took it back: Home showed a
  /// session running that was stored nowhere. The count is for the read
  /// that went out before the discard began and came back after it ended.
  bool _discarding = false;
  int _discards = 0;

  /// The sessions this process has ended, by the instant each started.
  /// [PrefsSessionStore] remembers the last one across launches.
  final Set<int> _ended = {};

  /// The write that is on its way, if one is.
  ///
  /// `sync()` waits for it before reading. Setting the state notifies
  /// listeners synchronously, and one of them (Home's "Still going?"
  /// check) reads the store on the running transition — so without this
  /// its read went out before the write, came back with the old paused
  /// session, and `sync()` adopted it: the clock went on running in the
  /// store and stood still on the screen. A read may never see bytes older
  /// than what this process has already decided to write.
  Future<void>? _writing;

  /// Whether the clock is being repainted every second — a running
  /// session, as the screen sees it.
  @visibleForTesting
  bool get isTicking => _ticker?.isActive ?? false;

  final Completer<void> _restored = Completer<void>();

  /// Completes when the first read of the stored session has landed, found
  /// one or not.
  ///
  /// A tap on the Lock Screen card can arrive before this — the card
  /// outlives the process — and acting on it any earlier would be acting on
  /// a session the app has not read yet.
  Future<void> get restored => _restored.future;

  DateTime _now() => ref.read(nowProvider)();
  SessionStore get _store => ref.read(sessionStoreProvider);
  LiveActivity get _card => ref.read(liveActivityProvider);

  @override
  TimerState build() {
    ref.onDispose(() {
      _ticker?.cancel();
      final observer = _observer;
      if (observer != null) {
        WidgetsBinding.instance.removeObserver(observer);
        _observer = null;
      }
    });
    // A session left running by a previous launch. Fire-and-forget: build
    // cannot wait, and an idle timer is the right thing to show until the
    // read lands.
    unawaited(restore());
    return const TimerState();
  }

  /// Pick up a session the last launch left behind.
  ///
  /// Public so the test for it does not have to fake a process death.
  Future<void> restore() async {
    try {
      if (_clock != null) return;
      final found = await _store.read();
      // Start can be pressed while the read is in flight — the restore is
      // fired from build() and nothing waits for it. Whatever was stored is
      // then stale, and clearing the card would take down the one Start had
      // just put up.
      if (_clock != null) return;
      if (found == null) {
        // No session, so no card. One can still be on the Lock Screen from
        // a launch that was killed mid-session: the app is the only thing
        // that can take it away.
        unawaited(_card.clear());
        return;
      }
      _clock = found;
      _written = found.encode();
      // Put the task back too. Selection is not persisted, so a restored
      // session would otherwise be running against nothing and Stop would
      // credit no task — the time would come back and then go nowhere.
      final taskId = found.taskId;
      if (taskId != null) {
        ref.read(selectedTaskIdProvider.notifier).select(taskId);
      }
      if (!found.isPaused) _startTicking();
      // Nothing has changed about the session, so do not write it back.
      _publish(persist: false);
      // A session that outlived its process has no card; one that was only
      // backgrounded has a stale one. Both want the same call.
      unawaited(_card.show(_clock!));
      unawaited(_dropIfCredited(found));
    } finally {
      if (!_restored.isCompleted) _restored.complete();
    }
  }

  /// Throw away a restored session the task has already been credited for.
  ///
  /// Stop credits the task and then clears the stored session. Killed in
  /// between, the next launch found the session still there and carried on
  /// with it — but its key ([Task.sessionKey], the instant it started, which
  /// is the session's id) was already on the task, so everything worked
  /// after that point was refused as a duplicate and lost. A session whose
  /// credit is on the task is over: it goes, and the next Start is a new
  /// session with a new key.
  ///
  /// After the fact rather than before the restore, because the task list
  /// is a network read and the restore must not wait for one.
  Future<void> _dropIfCredited(SessionClock restored) async {
    final taskId = restored.taskId;
    if (taskId == null) return;
    try {
      final tasks = await ref.read(tasksProvider.future);
      if (!ref.mounted) return;
      final task = tasks.where((t) => t.id == taskId).firstOrNull;
      if (task == null) return;
      // The part still owed, which for a session kept after an unconfirmed
      // save is not the part the task already has.
      if (!task.hasCredited(restored.creditKey)) return;
      // Only the session that was restored, and not one being stopped.
      if (_stopping || _clock?.startedAt != restored.startedAt) return;
      await discard();
    } catch (e) {
      debugPrint('SONDR credited-session check error: ${e.runtimeType}');
    }
  }

  /// Take whatever is written down now.
  ///
  /// The Lock Screen's buttons pause and resume the session with the app
  /// suspended or not running at all, so the in-memory clock is only ever
  /// a cache of the stored one. Anything that reads or writes the session
  /// calls this first: otherwise the app would show a session that is no
  /// longer running, or write its own stale copy back over a change it
  /// never saw.
  ///
  /// An empty store is not taken as "no session": a session started a
  /// moment ago has not been written yet, and the read that missed it must
  /// not delete it.
  Future<void> sync() async {
    await _writing;
    final discards = _discards;
    final found = await _store.read();
    // Every way back into the app comes through here: a long session's
    // presence record is written again before friends stop counting it.
    ref.read(presenceTouchProvider.notifier).touch();
    if (found == null) return;
    // A session being thrown away, or thrown away since the read went
    // out, is not one to take back.
    if (_discarding || discards != _discards) return;
    // Stop wins. A Lock Screen Pause or Resume that read the session
    // before Stop cleared it writes it back afterwards, changed: a session
    // that has been stopped is never taken back, it is cleared again.
    if (_ended.contains(found.startedAt.millisecondsSinceEpoch)) {
      final mine = _clock;
      if (mine == null) {
        await _store.clear();
      } else {
        // A new session has started since; it is the one that is stored.
        _written = null;
        _publish();
      }
      return;
    }
    final current = _clock;
    if (current != null && found.encode() == current.encode()) return;
    _clock = found;
    _written = found.encode();
    if (found.isPaused) {
      _ticker?.cancel();
    } else {
      _startTicking();
    }
    _publish(persist: false);
  }

  /// Start a new session, or resume a paused one.
  Future<void> start() async {
    await sync();
    if (state.isRunning) return;
    final now = _now();
    _clock =
        _clock?.resume(now) ??
        SessionClock(
          startedAt: now,
          // The id, not the task: selectedTaskProvider resolves against the
          // loaded list, which is still arriving on a cold start, and a
          // session that began before it landed would record no task.
          taskId: ref.read(selectedTaskIdProvider),
        );
    _startTicking();
    _publish();
    unawaited(_card.show(_clock!));
  }

  /// Pause without committing — the elapsed time is kept.
  Future<void> pause() async {
    await sync();
    if (!state.isRunning) return;
    _ticker?.cancel();
    _clock = _clock?.pause(_now());
    _publish();
    final clock = _clock;
    if (clock != null) unawaited(_card.show(clock));
  }

  void _startTicking() {
    _ticker?.cancel();
    // Repaint, not count: every tick re-reads the clock.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _publish());
    // Once. This used to add the same observer on every start and resume,
    // with nothing taking it away until dispose — so each foreground
    // re-read the store once per session there had ever been.
    if (_observer == null) {
      final observer = _Resync(() => unawaited(sync()));
      _observer = observer;
      WidgetsBinding.instance.addObserver(observer);
    }
  }

  /// The running session, for anything that needs more than its elapsed
  /// time — when it started, what it is for, whether to ask about it.
  SessionClock? get clock => _clock;

  /// Whether to ask "Still going?" right now.
  bool get shouldAskStillGoing => _clock?.shouldAsk(_now()) ?? false;

  /// Record that someone has said the session is real.
  Future<void> confirmStillGoing() async {
    await sync();
    final clock = _clock;
    if (clock == null) return;
    _clock = clock.confirmedNow(_now());
    _publish();
    ref.read(presenceTouchProvider.notifier).touch(force: true);
  }

  /// Move the running session's start back by [by], for testing the
  /// "Still going?" prompt without sitting through three hours.
  ///
  /// DEBUG_TOOLS only — the one caller is behind that gate, so this is
  /// unreachable in a release build.
  Future<void> backdateForDebug(Duration by) async {
    await sync();
    final clock = _clock;
    final now = _now();
    _clock = clock == null
        ? SessionClock(
            startedAt: now.subtract(by),
            taskId: ref.read(selectedTaskIdProvider),
          )
        : SessionClock(
            startedAt: clock.startedAt.subtract(by),
            pausedTotal: clock.pausedTotal,
            pausedAt: clock.pausedAt,
            pauses: clock.pauses,
            creditedUntil: clock.creditedUntil,
            taskId: clock.taskId,
            taskName: clock.taskName,
            taskSecondsBefore: clock.taskSecondsBefore,
            confirmedAt: clock.confirmedAt,
          );
    if (_clock!.isPaused) {
      _publish();
    } else {
      _startTicking();
      _publish();
    }
  }

  /// Re-read the clock now, as the app coming back from the background
  /// does. Named for the test, because simulating a lifecycle event is a
  /// worse way to ask the same question.
  @visibleForTesting
  void resyncForTest() => _publish();

  /// Fill in what the Live Activity needs and the app does not.
  ///
  /// A session can start on a cold launch before the task list has arrived,
  /// so the name and the task's prior seconds are picked up the first time
  /// they are there. Prior seconds do not move while a session runs —
  /// nothing is credited to the task until it stops — so reading them late
  /// gives the same answer as reading them at the start.
  SessionClock _withTask(SessionClock clock) {
    if (clock.taskName != null) return clock;
    final task = ref.read(selectedTaskProvider);
    if (task == null || task.id != clock.taskId) return clock;
    return clock.copyWith(
      taskName: task.name,
      taskSecondsBefore: task.totalSeconds,
    );
  }

  /// Push the clock's current answer into state, and keep the stored copy up
  /// to date.
  void _publish({bool persist = true}) {
    final clock = _clock;
    if (clock == null) {
      state = const TimerState();
      _written = null;
      return;
    }
    _clock = _withTask(clock);
    // The write goes out BEFORE the state changes hands: setting the state
    // notifies listeners at once, and a listener that reads the store must
    // find this write ahead of it in the queue, not behind.
    if (persist) {
      // The ticker publishes once a second and the clock does not change
      // on a tick — elapsed is derived from it, not written into it.
      // Writing the same bytes sixty times a minute would be a platform
      // call a second for nothing.
      final encoded = _clock!.encode();
      if (encoded != _written) {
        _written = encoded;
        final write = _store.write(_clock!);
        _writing = write;
        unawaited(write);
      }
    }
    state = TimerState(
      status: _clock!.isPaused ? TimerStatus.paused : TimerStatus.running,
      sessionElapsed: _clock!.elapsedAt(_now()),
      stopping: _stopping,
      sessionKey: _clock!.creditKey,
      creditedSeconds: _clock!.creditedSeconds,
    );
  }

  /// Stop and commit.
  ///
  /// [endedAt] corrects a session that ran past its work — the timer left
  /// on at lunch. Everything downstream, the milestone check included, uses
  /// the LOGGED amount, so a crossing the forgotten hours would have caused
  /// does not happen and one the real work caused still does.
  ///
  /// A Stop while one is already under way is ignored, and answers with
  /// [StopOutcome.nothing]: the second tap of a double tap used to get an
  /// outcome of its own — the same logged time, the same milestone — and
  /// with it a second camera or a second celebration.
  Future<StopOutcome> stop({DateTime? endedAt}) async {
    if (_stopping) return const StopOutcome.nothing();
    _stopping = true;
    state = state.copyWith(stopping: true);
    try {
      // Not waiting for the server: offline the acknowledgement never
      // comes, and a Stop that waited for it left the app held on Home
      // for good. The credit is in the task list and in Firestore's queue
      // by the time this returns; it lands when it can.
      final outcome = await commitKeepingSession(
        endedAt: endedAt,
        confirmed: false,
      );
      await discard();
      return outcome;
    } finally {
      _stopping = false;
      // A credit that could not be made leaves the session where it was —
      // and no longer stopping.
      if (_clock != null) _publish(persist: false);
    }
  }

  /// Credit the session's time and leave the session exactly where it is.
  ///
  /// The other half of [stop], split out for signing out. That has to know
  /// the time reached the server before it throws the session away,
  /// because the account that earned it is about to stop being the one it
  /// would be retried under. Anything that throws in here — a refused
  /// write, a connection that never answers — leaves the session, the
  /// card and the clock untouched, so the owner can try again.
  ///
  /// The ticker is left running for the same reason: until [discard], the
  /// session is still a session.
  ///
  /// [confirmed] is that wait for the server. [stop] passes false: its
  /// credit is queued and the session goes at once.
  ///
  /// Throws, crediting nothing, when the session names a task and no task
  /// list can be had to find it in — a Stop from the Lock Screen on a cold
  /// launch gets here before the list does, and used to credit nobody and
  /// throw the session away.
  Future<StopOutcome> commitKeepingSession({
    DateTime? endedAt,
    bool confirmed = true,
  }) async {
    // A session paused from the Lock Screen must be logged as paused, not
    // as the running one this process last saw.
    await sync();
    final clock = _clock;
    // The clock, not the last tick: a session stopped straight after the
    // phone was unlocked must count the time the screen was dark, and the
    // ticker has not run since it went off.
    final elapsed = clock == null
        ? state.sessionElapsed
        : (endedAt == null
              ? clock.elapsedAt(_now())
              : clock.loggedUntil(endedAt));
    final seconds = elapsed.inSeconds;
    // The session's own task, waited for. Null from here means there is
    // none to credit: a session with no task, or a task since deleted.
    final taskId = clock?.taskId ?? ref.read(selectedTaskIdProvider);
    final task = taskId != null && seconds > 0
        ? await ref.read(tasksProvider.notifier).find(taskId)
        : ref.read(selectedTaskProvider);

    var milestones = const <int>[];
    var wasFirst = false;
    var totalHours = 0;
    var totalSeconds = 0;
    if (task != null && seconds > 0) {
      final before = task.milestonesReached;
      final tasks = ref.read(tasksProvider.notifier);
      // The moment the work ended. A session corrected the next morning
      // to "I stopped at 11 last night" ends last night.
      final end = endedAt ?? _now();
      if (clock == null) {
        await tasks.logSeconds(task.id, seconds, end, confirmed: confirmed);
      } else {
        // Each running stretch goes on the day it ran on, split at
        // midnight — not all on the day of the Stop, which put a session
        // paused overnight on the wrong day.
        //
        // Keyed, so a credit that was queued offline and retried after
        // the app re-read the list is written again rather than added
        // again. A session kept after a save nobody confirmed has part of
        // itself credited already: those parts are skipped (or made good,
        // if the server refused one), and what was worked since is
        // credited as a part of its own, under its own key.
        Task? held() => ref
            .read(tasksProvider)
            .value
            ?.where((t) => t.id == task.id)
            .firstOrNull;
        DateTime? from;
        DateTime? before;
        for (final until in clock.creditedUntil) {
          if (!until.isBefore(end)) break;
          final key = clock.creditKeyFrom(from);
          if (held()?.hasCredited(key) != true) {
            await tasks.logSeconds(
              task.id,
              0,
              until,
              days: clock.secondsByDay(from: from, end: until),
              session: key,
              confirmed: confirmed,
            );
          }
          before = from;
          from = until;
        }
        var days = clock.secondsByDay(from: from, end: end);
        var key = clock.creditKeyFrom(from);
        if (days.isEmpty && from != null) {
          // Nothing worked since the last credit: this is that credit
          // again, which adds nothing and waits for the server to have it.
          days = clock.secondsByDay(from: before, end: from);
          key = clock.creditKeyFrom(before);
        }
        await tasks.logSeconds(
          task.id,
          0,
          end,
          days: days,
          session: key,
          confirmed: confirmed,
          // Remembered the moment the credit is made, not when it is
          // confirmed: the wait for the server may never end, and the
          // credit is in the list and the queue either way.
          applied: confirmed ? () => _creditedUntil(end) : null,
        );
      }
      final updated = ref
          .read(tasksProvider)
          .value
          ?.where((t) => t.id == task.id)
          .firstOrNull;
      final after = updated?.milestonesReached ?? before;
      totalSeconds = updated?.totalSeconds ?? 0;
      // FLOORED, like every other hours figure in the app. Rounded, a
      // milestone post written at 19h 59m recorded 20 hours on the task —
      // an hour that had not been logged. Posts already written keep what
      // they were given; nothing reads the field back to correct it.
      totalHours = totalSeconds ~/ 3600;
      if (after > before) {
        // Every boundary crossed, not just the last: one long session can
        // pass two, and each is a milestone somebody reached.
        milestones = [
          for (var m = before + 1; m <= after; m++) m * Task.milestoneStepHours,
        ];
        wasFirst = before == 0;
      }
    }

    return StopOutcome(
      loggedSeconds: seconds,
      taskId: task?.id,
      taskName: task?.name,
      milestones: milestones,
      isFirstMilestone: wasFirst,
      totalHours: totalHours,
      totalSeconds: totalSeconds,
    );
  }

  /// Note that the session is credited as far as [end], and is still here.
  void _creditedUntil(DateTime end) {
    final clock = _clock;
    if (clock == null) return;
    _clock = clock.copyWith(creditedUntil: [...clock.creditedUntil, end]);
    _publish();
  }

  /// Take the session away.
  ///
  /// The card first, then the stored copy, then this process's memory of
  /// it — in that order, because the card is the one a stranger can see.
  /// Every way out of a session reaches here: Stop, Stop now, Set end
  /// time, a session too short to photograph, and signing out.
  Future<void> discard() async {
    _discards++;
    _discarding = true;
    try {
      _ticker?.cancel();
      final ending = _clock?.startedAt.millisecondsSinceEpoch;
      if (ending != null) _ended.add(ending);
      _clock = null;
      _written = null;
      await _card.clear();
      await _store.clear();
      state = const TimerState();
    } finally {
      _discarding = false;
    }
  }
}

/// Result of stopping the timer: what was committed and, if the session pushed
/// the task past a 20-hour boundary, the milestone just reached.
class StopOutcome {
  const StopOutcome({
    required this.loggedSeconds,
    required this.taskId,
    required this.taskName,
    required this.milestones,
    required this.isFirstMilestone,
    required this.totalHours,
    required this.totalSeconds,
  });

  /// What a Stop that was ignored reports: nothing logged, nobody
  /// credited, nothing to show.
  const StopOutcome.nothing()
    : loggedSeconds = 0,
      taskId = null,
      taskName = null,
      milestones = const [],
      isFirstMilestone = false,
      totalHours = 0,
      totalSeconds = 0;

  final int loggedSeconds;

  /// The id of the task this session was credited to — null when no task was
  /// selected (so nothing was logged). Carried so a photo can attach to exactly
  /// the task that received the seconds, not a re-read of the selection.
  final String? taskId;

  final String? taskName;

  /// Every milestone this session crossed, in hours, lowest first — almost
  /// always one, two when a single session spans two boundaries. Empty if
  /// none.
  final List<int> milestones;

  /// The highest milestone just crossed (20, 40, …), or null if none.
  int? get milestoneHours => milestones.isEmpty ? null : milestones.last;

  /// True when the first of [milestones] is the task's very first (20h).
  final bool isFirstMilestone;

  /// The task's lifetime hours after this session was committed — carried so a
  /// milestone post can show the real total.
  final int totalHours;

  /// The task's precise cumulative seconds after this session — snapshotted onto
  /// a kept photo as its [Photo.cumulativeSeconds] (the collage band key). 0 when
  /// no task was credited.
  final int totalSeconds;

  /// The task's cumulative seconds as [hours]' milestone was crossed.
  ///
  /// One session can cross two. The last one is where the session ended,
  /// so it carries the real total; an earlier one was passed on the way,
  /// at exactly its own hours — it used to be celebrated and posted with
  /// the later one's total.
  int totalSecondsAt(int hours) => milestones.isEmpty || hours == milestones.last
      ? totalSeconds
      : hours * 3600;

  /// [totalSecondsAt] in whole hours, floored like [totalHours].
  int totalHoursAt(int hours) => totalSecondsAt(hours) ~/ 3600;

  /// How much of this session had been worked when [hours] was crossed.
  int sessionSecondsAt(int hours) {
    final at = loggedSeconds - (totalSeconds - totalSecondsAt(hours));
    return at < 0 ? 0 : at;
  }

  bool get reachedMilestone => milestones.isNotEmpty;
}

final timerControllerProvider =
    NotifierProvider<TimerController, TimerState>(TimerController.new);

/// Re-reads the session the instant the app comes back.
///
/// Not just to stop the display waiting a second to admit how long the
/// phone was locked — the session may have been paused or resumed from the
/// Lock Screen while the app was away, and the stored copy is the only
/// place that happened.
class _Resync extends WidgetsBindingObserver {
  _Resync(this.onResumed);

  final VoidCallback onResumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResumed();
  }
}
