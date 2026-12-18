import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../shared/sideways_drag.dart';

import '../../core/backend.dart';
import '../../core/debug_tools.dart';
import '../../core/theme/greyscale_tokens.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/date.dart';
import '../../core/utils/duration_format.dart';
import '../../core/utils/figma_scale.dart';
import '../debug/position_readout.dart';
import 'home_metrics.dart';
import 'home_notice.dart';
import '../../shared/ring/segmented_dial.dart';
import '../../shared/sondr_action.dart';
import '../auth/guest_prompts.dart';
import '../habits/habits_screen.dart';
import '../habits/habits_providers.dart';
import '../history/calendar_screen.dart';
import '../milestone/milestone_celebration.dart';
import '../profile/public_profile.dart';
import '../photos/auto_collage.dart';
import '../photos/collage_selection.dart';
import '../photos/collages_repository.dart';
import '../photos/capture_crop.dart';
import '../../shared/ring/ring_metrics.dart';
import '../photos/capture_flow.dart';
import 'live_activity.dart';
import 'milestone_countdown.dart';
import 'session_store.dart';
import 'still_going_sheet.dart';
import '../photos/capture_review_screen.dart';
import '../presence/friends_in_session.dart';
import '../profile/profile_providers.dart';
import '../shell/main_shell.dart';
import '../tasks/models/task.dart';
import '../tasks/tasks_providers.dart';
import '../auth/account_switch.dart';
import 'centre_period.dart';
import 'timer_controller.dart';
import 'widgets/task_dropdown.dart';

/// The home / timer screen — Sondr's main surface.
///
/// The outer ring is a pie of how today's time is split across tasks; the inner
/// ring is today's habits. The task dropdown drives two modes: collective
/// "Task" overview (centre = total across all tasks, view-only) and a specific
/// task (centre follows it, timer controls appear). Swiping the centre toggles
/// the figure between today and this month. Milestone progress lives only in
/// the dropdown bars, never here.
class TimerScreen extends ConsumerStatefulWidget {
  const TimerScreen({super.key});

  @override
  ConsumerState<TimerScreen> createState() => _TimerScreenState();
}

class _TimerScreenState extends ConsumerState<TimerScreen>
    with WidgetsBindingObserver {
  /// One "Still going?" at a time, and never a second behind the first.
  bool _asking = false;

  /// A Stop is being carried out; another is ignored until it is done.
  bool _stopInFlight = false;

  StreamSubscription<String>? _taps;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // A cold launch that restored a running session: the restore is async,
    // so this catches the case where it had already landed by first build,
    // and the listener in build() catches the case where it had not.
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAskStillGoing());
    unawaited(_armCard());
  }

  @override
  void dispose() {
    unawaited(_taps?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Listen for taps on the Lock Screen card, then say we are ready for
  /// them.
  ///
  /// This screen rather than the app's root because the stop flow — the
  /// celebration, the camera, the review — lives here, and the shell keeps
  /// it mounted behind whichever tab is showing.
  Future<void> _armCard() async {
    final card = ref.read(liveActivityProvider);
    _taps = card.links.listen(_onCardTap);
    // Ready means restored. A tap held from before the app was running is
    // delivered the moment this lands, and not a moment earlier.
    await ref.read(timerControllerProvider.notifier).restored;
    await card.ready();
  }

  /// Act on a tap, whether the app was already running or is only now
  /// finishing its launch because of it.
  Future<void> _onCardTap(String action) {
    final timer = ref.read(timerControllerProvider.notifier);
    return CardTapRouter(
      restored: timer.restored,
      alive: () => mounted,
      onHome: () => ref.read(selectedTabProvider.notifier).set(0),
      onPause: timer.pause,
      onResume: timer.start,
      onStop: () => _onStop(context, ref, ref.read(selectedTaskProvider)),
    ).handle(action);
  }

  /// Coming back to the app is the moment to ask. A session crossing three
  /// hours while someone is watching it is not a forgotten one.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _maybeAskStillGoing();
    // Leaving is the last chance to publish whatever this visit changed.
    if (state == AppLifecycleState.paused) {
      unawaited(ref.read(publishPublicProfileProvider)());
    }
  }

  /// Ask whether a long-running session is real, and act on the answer.
  Future<void> _maybeAskStillGoing() async {
    if (_asking || !mounted) return;
    final timer = ref.read(timerControllerProvider.notifier);
    // Before asking anything: the session may have been paused from the
    // Lock Screen while the app was away, and a paused session is never
    // asked about.
    await timer.sync();
    if (!mounted) return;
    if (!timer.shouldAskStillGoing) return;
    final clock = timer.clock;
    if (clock == null) return;
    final now = ref.read(nowProvider)();
    final task = ref.read(selectedTaskProvider);

    _asking = true;
    try {
      final answer = await showStillGoingSheet(
        context,
        taskName: task?.name ?? 'Your session',
        elapsed: clock.elapsedAt(now),
        startedAt: clock.startedAt,
        now: now,
      );
      if (!mounted) return;
      switch (answer) {
        // Dismissal is impossible from the sheet, but a route can still be
        // popped from under it; treat anything that is not an answer as
        // "leave the session alone", and ask again next time.
        case null:
        case StillGoingAnswer(choice: StillGoing.keepGoing):
          await timer.confirmStillGoing();
        case StillGoingAnswer(endedAt: final DateTime endedAt):
          await _onStopAt(context, ref, endedAt);
        case StillGoingAnswer():
          await _onStop(context, ref, task);
      }
    } finally {
      _asking = false;
    }
  }

  /// Stop a session that ran past its work, logging only up to [endedAt].
  ///
  /// No camera: nobody is standing at the end of this session with
  /// something to photograph — they are remembering one that finished
  /// hours ago. A milestone the CORRECTED time earns is still celebrated.
  Future<void> _onStopAt(
    BuildContext context,
    WidgetRef ref,
    DateTime endedAt,
  ) async {
    final outcome = await _stop(ref, endedAt: endedAt);
    if (outcome == null || !context.mounted) return;
    if (outcome.reachedMilestone && outcome.taskId != null) {
      await _celebrate(context, ref, outcome);
      return;
    }
    _say(
      'Logged ${DurationFormat.hm(Duration(seconds: outcome.loggedSeconds))}',
    );
  }

  /// The screen's one notice line, shown above the controls. Replaces a
  /// SnackBar: it belongs to this screen rather than to a floating Material
  /// surface.
  ///
  /// TRANSIENT, unlike an error. A confirmation has nothing to resolve — the
  /// work is already done and the figures on screen show it — so it says its
  /// piece and goes. An error stays until the user acts on it (see
  /// [SondrError]).
  String? _notice;

  /// Identifies the notice currently owning the line, so a message raised
  /// during another's wait is not cleared early by the older timer.
  int _noticeToken = 0;

  /// The countdown line as it last read, so it can fade out with its words
  /// still on it when the session ends.
  String _countdown = '';

  /// The friends line as it last read, for the same reason: it fades out
  /// with its words, when the count falls to 0 or the session ends.
  String _friends = '';

  void _say(String message) {
    if (!mounted) return;
    final token = ++_noticeToken;
    setState(() => _notice = message);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && _noticeToken == token) setState(() => _notice = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    // The account is changing hands: no task, dial or habit of the old
    // one is drawn, and nothing of the new until its data is in.
    if (ref.watch(accountSwitchingProvider)) return kAccountSwitchBlank;
    final tokens = GreyscaleTokens.of(context);
    final now = DateTime.now();

    // A line raised on another tab — deleting an account is the one that
    // does this. Taken once, after the frame that read it, so saying it
    // does not set state during a build.
    final fromElsewhere = ref.watch(homeNoticeProvider);
    if (fromElsewhere != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(homeNoticeProvider.notifier).taken();
        _say(fromElsewhere);
      });
    }

    final tasks = ref.watch(tasksProvider).value ?? const <Task>[];
    final selectedId = ref.watch(selectedTaskIdProvider);
    final selectedTask = ref.watch(selectedTaskProvider);
    final timer = ref.watch(timerControllerProvider);
    final todayHabits = ref.watch(todayHabitsProvider);
    final habitStates = <bool>[
      for (final t in todayHabits?.ticks ?? const []) t.done,
    ];
    final period = ref.watch(centrePeriodProvider);

    // A restored session arrives after the first frame, so the question has
    // to follow it rather than wait for the next resume.
    ref.listen(timerControllerProvider, (previous, next) {
      if (previous?.isRunning != true && next.isRunning) {
        _maybeAskStillGoing();
      }
    });

    final isCollective = selectedTask == null;
    // Never counted twice: once Stop has credited the task, its own totals
    // hold the session and this is zero.
    final liveSeconds = timer.pendingSecondsFor(selectedTask);

    // The outer ring is always today's split. The in-progress session is folded
    // into the selected task's slice so it grows live while the timer runs.
    final segments = <double>[
      for (final t in tasks)
        (t.todaySeconds(now) + (t.id == selectedId ? liveSeconds : 0))
            .toDouble(),
    ];
    // During a session: how far to the milestone, as the Lock Screen card
    // says it. The task's total before the session is what the card is
    // given; a credit already landed (Stop in flight) is taken back out.
    final inSession = timer.isActive && selectedTask != null;
    if (inSession) {
      final elapsed = timer.sessionElapsed.inSeconds;
      _countdown = milestoneCountdownLine(
        taskSecondsBefore: selectedTask.totalSeconds + liveSeconds - elapsed,
        sessionSeconds: elapsed,
      );
    }
    // How many friends are in a session too. Listened to only while one is
    // active here; nothing at 0.
    final friendsLine = friendsInSessionLine(ref.watch(friendsInSessionProvider));
    if (friendsLine != null) _friends = friendsLine;

    final highlightIndex = selectedTask == null
        ? null
        : _indexOrNull(tasks.indexWhere((t) => t.id == selectedTask.id));

    // Everything below was measured on the Figma reference; one uniform
    // factor scales the positions and the sizes together.
    final scale = figmaScale(context);

    return Scaffold(
      // Figma positions scaled to the screen (no AppBar/SafeArea, so
      // coordinates are screen-global). Dial size/position here is layout
      // only — ring rendering is untouched.
      body: PositionReadout(
        title: 'HOME',
        targets: () => [
          ReadoutTarget('dial     ', probeType('SegmentedDial')),
          ReadoutTarget('last10   ', probeText('Last 10 days')),
          ReadoutTarget('CTA      ', probeText('View your progress')),
        ],
        child: Stack(
          children: [
          // Task selector — nudged down slightly to tighten the gap to the dial.
          Positioned(
            top: 102 * scale,
            left: 0,
            right: 0,
            child: Center(child: TaskDropdown()),
          ),
          // Hero dial. Swipe the centre to toggle today/month. Its top sits
          // below the open dropdown's top (146) and its bottom (412) above the
          // period dots (421), so the open dropdown fully covers it.
          Positioned(
            top: 152 * scale,
            left: 0,
            right: 0,
            child: Center(
              child: SegmentedDial(
                taskTodaySeconds: segments,
                selectedTaskIndex: highlightIndex,
                habitStates: habitStates,
                size: 260 * scale,
                onInnerRingTap: () => showHabitsScreen(context),
                // The centre answers a tap as well as a swipe — the dots
                // that hinted the swipe are gone, and a figure that
                // changes when you touch it is its own affordance. The
                // hit area is the centre column's own bounds, floored at
                // a thumb's width so the smallest text size is still
                // reachable; it comes nowhere near the inner ring's band,
                // which keeps Habits.
                //
                // Its sideways swipe is its own, never a tab swipe — in a
                // paused session too, when the handler below is away.
                center: OwnsSidewaysDrag(child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  // A session's figure has no window to change.
                  onTap: tasks.isEmpty || timer.isActive
                      ? null
                      : () => ref.read(centrePeriodProvider.notifier).toggle(),
                  onHorizontalDragEnd: tasks.isEmpty || timer.isActive
                      ? null
                      : (_) =>
                            ref.read(centrePeriodProvider.notifier).toggle(),
                  child: Padding(
                    // Symmetric, so the column stays exactly where it was
                    // — this only widens what the thumb can hit. A Center
                    // or a minimum-size box would have taken the whole
                    // dial and swallowed the inner ring's tap with it.
                    padding: EdgeInsets.symmetric(
                      vertical: kDialCentrePadY * scale,
                      horizontal: kDialCentrePadX * scale,
                    ),
                    child: _DialCentre(
                      tasks: tasks,
                      selectedTask: selectedTask,
                      isCollective: isCollective,
                      timer: timer,
                      period: period,
                      now: now,
                    ),
                  ),
                )),
              ),
            ),
          ),
          // Control: collective hint, or the running/paused timer controls.
          // 448 rather than the measured 444: the plain-text control is
          // shorter than the filled button the gap was sized for, and this
          // centres it between the period dots and "Last 10 days".
          Positioned(
            top: kHomeActionTop * scale,
            left: 0,
            right: 0,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_notice != null) ...[
                    Text(
                      _notice!,
                      textAlign: TextAlign.center,
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(
                            fontSize: 13 * scale,
                            color: tokens.textSecondary,
                          ),
                    ),
                    SizedBox(height: kSpacingBase * scale),
                  ],
                  isCollective
                  ? _CollectiveHint(hasTasks: tasks.isNotEmpty)
                  : _TimerControls(
                      timer: timer,
                      onStart: () => unawaited(
                        ref.read(timerControllerProvider.notifier).start(),
                      ),
                      onResume: () =>
                          ref.read(timerControllerProvider.notifier).start(),
                      onPause: () =>
                          ref.read(timerControllerProvider.notifier).pause(),
                      onStop: () => _onStop(context, ref, selectedTask),
                    ),
                ],
              ),
            ),
          ),
          // "Last 10 days" block — Figma Y positions, shifted up with the stack.
          Positioned(
            top: kHomeLastTenTop * scale,
            left: 24 * scale,
            right: 24 * scale,
            child: _LastTenDays(
              now: now,
              scale: scale,
              inSession: inSession,
              countdown: _countdown,
              friends: _friends,
              showFriends: inSession && friendsLine != null,
            ),
          ),
          // Dev-only milestone primer: a DEBUG_TOOLS build, and the test
          // account signed in — nobody else sees it.
          if (ref.watch(debugToolsProvider) && selectedTask != null)
            Positioned(
              top: 116 * scale,
              left: 24 * scale,
              right: 24 * scale,
              child: Center(
                child: OutlinedButton(
                  onPressed: () => _primeMilestone(context, ref, selectedTask),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: tokens.textTertiary,
                    side: BorderSide(color: tokens.ringTrack),
                  ),
                  child: const Text('DEBUG · prime to milestone edge'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  int? _indexOrNull(int i) => i < 0 ? null : i;

  /// Stop the session, or say that it could not be stopped.
  ///
  /// Null when the session's task could not be looked up — no task list to
  /// be had. The session is still there, exactly as it was, so the answer
  /// is to try again; the alternative was to throw it away uncredited.
  ///
  /// Null, too, for a Stop that arrives while one is already being carried
  /// out — a double tap, or the button and the Lock Screen card together.
  /// There is one session, so there is one stop flow: no second camera, no
  /// second celebration, and no notice either.
  Future<StopOutcome?> _stop(WidgetRef ref, {DateTime? endedAt}) async {
    if (_stopInFlight) return null;
    _stopInFlight = true;
    try {
      return await ref
          .read(timerControllerProvider.notifier)
          .stop(endedAt: endedAt);
    } catch (e) {
      debugPrint('SONDR stop error: ${e.runtimeType}');
      _say("Couldn't stop your session. Try again.");
      return null;
    } finally {
      _stopInFlight = false;
    }
  }

  /// The celebration for every milestone the session crossed, one after
  /// another, lowest first — each with its own collage, exactly as a
  /// session that crossed only that one would have had.
  ///
  /// Auto-composing the collage is a gift, zero user action. Fired
  /// unawaited so it never delays the celebration; the repo guards against
  /// clobbering a user-edited collage. The celebration drives the whole
  /// share journey internally — camera capture, share-post picker, caption,
  /// create — so there is no separate capture screen after it.
  Future<void> _celebrate(
    BuildContext context,
    WidgetRef ref,
    StopOutcome outcome,
  ) async {
    final taskId = outcome.taskId;
    for (final hours in outcome.milestones) {
      if (!context.mounted) return;
      if (taskId != null) unawaited(autoComposeCollage(ref, taskId, hours));
      await showMilestoneCelebration(
        context,
        taskId: taskId ?? '',
        taskName: outcome.taskName ?? 'task',
        milestoneHours: hours,
        // Each milestone its own figures: one passed on the way to a
        // later one was reached at its own hours, not the session's end.
        totalHours: outcome.totalHoursAt(hours),
        sessionSeconds: outcome.sessionSecondsAt(hours),
        cumulativeSeconds: outcome.totalSecondsAt(hours),
        isFirst: outcome.isFirstMilestone && hours == outcome.milestones.first,
      );
    }
  }

  Future<void> _onStop(BuildContext context, WidgetRef ref, Task? task) async {
    final outcome = await _stop(ref);
    if (outcome == null) return;
    // The hours other people see. Covers the milestone crossing below too —
    // every crossing is logged time first — and writes nothing when the
    // whole-hour figure has not moved.
    unawaited(ref.read(publishPublicProfileProvider)());
    if (!context.mounted || outcome.loggedSeconds <= 0) return;

    // Crossing a 20-hour boundary takes over with the celebration moment,
    // on EVERY crossing (flat bands, no ladder). Asked BEFORE the
    // under-a-minute exit below: the last forty seconds to twenty hours
    // cross the boundary as surely as the last forty minutes, and used to
    // get a "Logged 0m" notice in place of the milestone.
    if (outcome.reachedMilestone) {
      await _celebrate(context, ref, outcome);
      return;
    }

    // Under a minute is not a session worth photographing. The time is
    // logged either way; the camera is what is skipped. See
    // [decideAfterStop], which holds this and the sharing rule together.
    if (outcome.loggedSeconds < kMinimumCaptureSeconds) {
      _say('Logged ${DurationFormat.hm(
        Duration(seconds: outcome.loggedSeconds),
      )}');
      return;
    }

    // Offer the optional end-of-session photo only when a task was actually
    // credited — a photo must never exist without a task to attach to.
    final creditedTaskId = outcome.taskId;

    // A guest whose lifetime tracked time just passed 1 hour gets nudged to
    // create an account once the capture flow finishes.
    final isGuest = ref.read(isGuestProvider);
    final lifetime = ref.read(lifetimeDurationProvider).inSeconds;
    final crossedGuestNudge = isGuest &&
        creditedTaskId != null &&
        lifetime >= kGuestNudgeSeconds &&
        lifetime - outcome.loggedSeconds < kGuestNudgeSeconds;

    // One entrance for every ordinary stop: the camera. Sharing needs an
    // account; without one the review screen is keep-only and says so.
    if (creditedTaskId != null) {
      await runCaptureFlow(
        context,
        ref,
        taskId: creditedTaskId,
        taskName: outcome.taskName ?? 'task',
        sessionLabel: DurationFormat.hm(
          Duration(seconds: outcome.loggedSeconds),
        ),
        sessionSeconds: outcome.loggedSeconds,
        cumulativeSeconds: outcome.totalSeconds,
        ringProgress: shownProgress(
          (outcome.totalSeconds % kMilestoneBandSeconds) /
              kMilestoneBandSeconds,
        ),
          share: decideAfterStop(
          loggedSeconds: outcome.loggedSeconds,
          hasTask: true,
          isGuest: isGuest,
        ).canShare
            ? ShareState.allowed
            : ShareState.guest,
      );
      if (crossedGuestNudge && context.mounted) {
        await showCreateAccountPrompt(
          context,
          title: 'You\'ve tracked your first hour',
          message:
              'Create an account to keep your progress safe. Right now it '
              'would be lost if you delete the app or change phones.',
        );
      }
      return;
    }

    // No task credited (session ran with none selected): just confirm the time.
    final logged = DurationFormat.hm(Duration(seconds: outcome.loggedSeconds));
    // A confirmation, not a failure — supporting grey, on the screen that
    // did the work, cleared by the next thing the user does.
    _say('Logged $logged');
  }

  /// Compose and save the milestone's collage from that milestone's own 20h
  /// band of photos (locked window). Photo-id refs only, so it's cheap. The
  /// repo's [CollagesRepository.saveAuto] guard leaves a user-edited collage
  /// untouched, so re-crossing/re-opening never clobbers curation.
  /// DEBUG_TOOLS only: log enough time to leave [task] ~90s below its first 20h
  /// milestone, so a short live session crosses it and exercises the real
  /// milestone → post → feed loop.
  void _primeMilestone(BuildContext context, WidgetRef ref, Task task) {
    final edgeSeconds = Task.milestoneStepHours * 3600 - 90;
    final needed = edgeSeconds - task.totalSeconds;
    if (needed <= 0) {
      _say('Already at/past the first milestone');
      return;
    }
    ref
        .read(tasksProvider.notifier)
        .logSeconds(task.id, needed, DateTime.now());
    _say('Primed ${task.name} near 20h — run a short session to cross');
  }
}

/// What the dial centre's tap target adds around the column.
///
/// The column is 38 tall at the smallest text size — a figure and a word —
/// which is under a thumb, so the target is padded out to 50. Symmetric,
/// so nothing moves; small, so the target comes nowhere near the inner
/// ring's band at 70 from the centre, which keeps Habits.
const double kDialCentrePadY = 6;
const double kDialCentrePadX = 8;

/// The countdown centred in the heading's line, exactly as a [Center]
/// would put it, and the friends line [gap] below the countdown's box,
/// centred too. The line is laid out but given no space: the box is the
/// heading's, so nothing beneath moves.
class _UnderCountdown extends MultiChildLayoutDelegate {
  _UnderCountdown({required this.gap});

  static const Object countdown = 'countdown';
  static const Object friends = 'friends';

  final double gap;

  @override
  void performLayout(Size size) {
    final line = layoutChild(countdown, BoxConstraints.loose(size));
    final top = (size.height - line.height) / 2;
    positionChild(countdown, Offset((size.width - line.width) / 2, top));
    final below = layoutChild(friends, BoxConstraints(maxWidth: size.width));
    positionChild(
      friends,
      Offset((size.width - below.width) / 2, top + line.height + gap),
    );
  }

  @override
  bool shouldRelayout(_UnderCountdown old) => old.gap != gap;
}

/// What that target is aiming to clear.
const double kDialCentreTarget = 44;

/// How long the Last 10 days block takes to fade away when a session
/// starts, and back when it ends; the countdown fades the other way with it.
const Duration kHomeSessionFade = Duration(milliseconds: 300);

/// The milestone countdown on Home during a session.
const Key kHomeCountdownKey = ValueKey('home-milestone-countdown');

/// "4 friends are in a session", under the countdown.
const Key kHomeFriendsKey = ValueKey('home-friends-in-session');

/// From the countdown's line box to the friends line's. Not scaled to the
/// screen: neither line's type is, so the space between them is not either.
const double kHomeFriendsGap = 22;

/// The friends line's size: Supporting text, one step under the countdown.
const double kHomeFriendsSize = 13;

/// The word under a session's figure, running and paused.
const String kCentreSessionLabel = 'this session';
const String kCentrePausedLabel = 'paused';

/// How long the centre takes to change windows. Both halves of the
/// cross-fade run together, so this is the whole of it.
const Duration kDialCentreFade = Duration(milliseconds: 200);

/// Centre of the dial. While a session runs or is paused, the figure is that
/// session alone — the same reading as the Lock Screen card — ticking, or
/// frozen where it was paused, as "this session" or "paused". Otherwise it is
/// the chosen window (today / this month) — for the selected task, or the
/// total across all tasks in collective mode.
class _DialCentre extends StatelessWidget {
  const _DialCentre({
    required this.tasks,
    required this.selectedTask,
    required this.isCollective,
    required this.timer,
    required this.period,
    required this.now,
  });

  final List<Task> tasks;
  final Task? selectedTask;
  final bool isCollective;
  final TimerState timer;
  final CentrePeriod period;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);

    if (tasks.isEmpty) {
      return _fade(_centreColumn(theme, tokens, '—', 'add a task'), 'empty');
    }

    // The session, and only the session: the time before it today is not
    // part of the figure.
    if (timer.isActive) {
      return _fade(
        _centreColumn(
          theme,
          tokens,
          DurationFormat.stopwatch(timer.sessionElapsed),
          timer.isRunning ? kCentreSessionLabel : kCentrePausedLabel,
        ),
        'session',
      );
    }

    final String label = period == CentrePeriod.today ? 'today' : 'this month';

    // Seconds for the active window.
    final int seconds;
    if (isCollective) {
      seconds = tasks.fold<int>(
        0,
        (sum, t) =>
            sum +
            (period == CentrePeriod.today
                ? t.todaySeconds(now)
                : t.monthSeconds(now)),
      );
    } else {
      seconds = period == CentrePeriod.today
          ? selectedTask!.todaySeconds(now)
          : selectedTask!.monthSeconds(now);
    }

    final value = DurationFormat.hm(Duration(seconds: seconds));

    return _fade(_centreColumn(theme, tokens, value, label), period.name);
  }

  /// A quick cross-fade between the two windows: the old figure and its
  /// word go out as the new ones come in, in place, with nothing moving.
  ///
  /// Keyed by the WINDOW, not the figure, so a running stopwatch keeps
  /// ticking in place — a new second is the same child, not a new one.
  /// Tapping again mid-fade reverses it: the switcher has one child at a
  /// time and the one on its way out is replaced, so nothing stacks.
  static Widget _fade(Widget child, String key) => AnimatedSwitcher(
    duration: kDialCentreFade,
    switchInCurve: Curves.easeInOut,
    switchOutCurve: Curves.easeInOut,
    child: KeyedSubtree(key: ValueKey(key), child: child),
  );

  Widget _centreColumn(
    ThemeData theme,
    GreyscaleTokens tokens,
    String value,
    String label,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: theme.textTheme.titleLarge?.copyWith(
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: tokens.textSecondary,
          ),
        ),
      ],
    );
  }
}



/// Shown in collective mode, where there is no session to run.
class _CollectiveHint extends StatelessWidget {
  const _CollectiveHint({required this.hasTasks});
  final bool hasTasks;

  @override
  Widget build(BuildContext context) {
    final tokens = GreyscaleTokens.of(context);
    final text = hasTasks
        ? kHomeIdleLine
        : 'Add a task to start tracking';
    return SizedBox(
      height: 56,
      child: Center(
        child: Text(
          text,
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: tokens.textTertiary),
        ),
      ),
    );
  }
}

class _TimerControls extends StatelessWidget {
  const _TimerControls({
    required this.timer,
    required this.onStart,
    required this.onResume,
    required this.onPause,
    required this.onStop,
  });

  final TimerState timer;

  /// Start a session.
  final VoidCallback onStart;

  /// Resume from pause.
  final VoidCallback onResume;
  final VoidCallback onPause;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    switch (timer.status) {
      case TimerStatus.idle:
        return SondrAction(label: 'Start', onPressed: onStart);
      case TimerStatus.running:
        return SondrActionPair(
          firstLabel: 'Pause',
          onFirst: onPause,
          secondLabel: 'Stop',
          onSecond: onStop,
        );
      case TimerStatus.paused:
        return SondrActionPair(
          firstLabel: 'Resume',
          onFirst: onResume,
          secondLabel: 'Stop',
          onSecond: onStop,
        );
    }
  }
}

/// The "Last 10 days" module: a label, two rows of five mini dual-rings, and a
/// plain-text "View your progress" CTA, all sitting directly on the background
/// (no border, no panel). Each cell mirrors the hero dial at small scale —
/// outer ring = that day's task split, inner ring = that day's habits — with a
/// days-ago number in the centre. Today is excluded (it's the big dial above):
/// the grid reads 1 (yesterday) at top-left across to 10 (oldest) at
/// bottom-right. The day circles are display-only; only the CTA navigates.
class _LastTenDays extends ConsumerWidget {
  const _LastTenDays({
    required this.now,
    required this.scale,
    required this.inSession,
    required this.countdown,
    required this.friends,
    required this.showFriends,
  });

  final DateTime now;

  /// A session is running or paused: the block fades away (keeping its
  /// space, so nothing moves) and the milestone countdown takes the
  /// heading's line.
  final bool inSession;
  final String countdown;

  /// How many friends are in a session, under the countdown, when any are.
  final String friends;
  final bool showFriends;

  /// Screen-to-Figma-reference factor, so this block grows with the rest of
  /// the screen instead of staying a fixed height and pooling slack beneath it.
  final double scale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final tasks = ref.watch(tasksProvider).value ?? const <Task>[];
    final habitsState = ref.watch(habitsProvider).value;
    final today = DateTime(now.year, now.month, now.day);

    Widget cell(int daysAgo) {
      final date = today.subtract(Duration(days: daysAgo));
      final key = DayKey.of(date);
      final segments = <double>[
        for (final t in tasks) (t.secondsByDay[key] ?? 0).toDouble(),
      ];
      // That day's habits as per-habit done/not-done segments (empty list →
      // solid empty inner ring), matching the main dial.
      final habitStates = <bool>[
        for (final tick in habitsState?.days[key]?.ticks ?? const []) tick.done,
      ];
      return SegmentedDial(
        size: kHomeDayCell * scale,
        compact: true,
        taskTodaySeconds: segments,
        habitStates: habitStates,
        center: Text(
          '${date.day}',
          style: theme.textTheme.bodyMedium?.copyWith(
            fontSize: 12 * scale,
            fontWeight: FontWeight.w700,
            color: tokens.textSecondary,
          ),
        ),
      );
    }

    Widget row(Iterable<int> daysAgo) => Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [for (final d in daysAgo) cell(d)],
    );

    return SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The heading's line, shared with the countdown: centred on the
          // page, its centre on the heading's. Laid over the heading rather
          // than beside it, so the heading alone sets the line's height.
          SizedBox(
            width: double.infinity,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                _away(
                  Text(
                    'Last 10 days',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontSize: kHomeHeadingSize * scale,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                // The countdown centred on the line as before; the friends
                // line hangs below it without taking any height, over the
                // faded rows.
                Positioned.fill(
                  child: CustomMultiChildLayout(
                    delegate: _UnderCountdown(gap: kHomeFriendsGap),
                    children: [
                      LayoutId(
                        id: _UnderCountdown.countdown,
                        child: AnimatedOpacity(
                          opacity: inSession ? 1 : 0,
                          duration: kHomeSessionFade,
                          curve: Curves.easeOut,
                          child: Text(
                            countdown,
                            key: kHomeCountdownKey,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.visible,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: tokens.textSecondary,
                            ),
                          ),
                        ),
                      ),
                      LayoutId(
                        id: _UnderCountdown.friends,
                        child: AnimatedOpacity(
                          opacity: showFriends ? 1 : 0,
                          duration: kHomeSessionFade,
                          curve: Curves.easeOut,
                          child: Text(
                            friends,
                            key: kHomeFriendsKey,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.visible,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontSize: kHomeFriendsSize,
                              color: tokens.textTertiary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // label→row1 30, row1→row2 25; the CTA gap is larger so "View your
          // progress" sits toward the midpoint between row 2 and the tab bar.
          SizedBox(height: kHomeHeadingToRow * scale),
          _away(row(const [1, 2, 3, 4, 5])),
          SizedBox(height: kHomeRowGap * scale),
          _away(row(const [6, 7, 8, 9, 10])),
          // Centres "View your progress" in the gap between row 2 and the tab
          // bar (CTA ~18px tall in a ~74px gap → ~28 above).
          SizedBox(height: kHomeRowToCta * scale),

          // Plain-text CTA; opens the calendar/progress screen (same
          // destination the standalone button used to). The day circles
          // themselves stay display-only.
          _away(GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const CalendarScreen())),
            child: SizedBox(
              width: double.infinity,
              child: Text(
                'View your progress',
                textAlign: TextAlign.center,
                // Bold 15 — deliberately smaller than the Bold 20 section
                // label. Same tone and weight as the timer controls: actions
                // are uniform white text (see DESIGN.md).
                style: theme.textTheme.titleLarge?.copyWith(
                  fontSize: kHomeCtaSize * scale,
                  fontWeight: FontWeight.w700,
                  color: tokens.textPrimary,
                ),
              ),
            ),
          )),
        ],
      ),
    );
  }

  /// Faded out and out of reach during a session, its space kept.
  Widget _away(Widget child) => IgnorePointer(
    ignoring: inSession,
    child: AnimatedOpacity(
      opacity: inSession ? 0 : 1,
      duration: kHomeSessionFade,
      curve: Curves.easeOut,
      child: child,
    ),
  );
}
