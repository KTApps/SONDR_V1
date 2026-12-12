import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/duration_format.dart';
import '../../core/utils/figma_scale.dart';
import '../../shared/sondr_action.dart';
import '../../shared/blur_sheet.dart';
import '../../shared/sondr_error.dart';
import '../../shared/sondr_prompt.dart';
import '../photos/auto_collage.dart';
import '../presence/presence_repository.dart';
import '../presence/presence_writer.dart';
import '../push/push_settings.dart';
import '../timer/live_activity.dart';
import '../timer/session_clock.dart';
import '../timer/session_store.dart';
import '../timer/timer_controller.dart';
import 'account_switch.dart';
import 'auth_repository.dart';

/// How long to wait for the server to admit it has the time.
///
/// Firestore's write completes when the server acknowledges it, not when
/// it reaches the local cache — so offline it simply never completes.
/// Ten seconds is long enough for a bad connection and short enough that
/// nobody wonders whether the button worked.
const Duration kSignOutSaveTimeout = Duration(seconds: 10);

/// What is said, where the action was, when the server cannot be reached.
const String kSignOutNeedsConnection = 'Sign out needs a connection.';

/// What the prompt says about a session that is about to be stopped.
///
/// Public for the test, which should be able to pin the words without
/// pumping a dialog.
String signOutPromptBody(SessionClock clock, DateTime now) {
  final task = clock.taskName ?? 'Your session';
  final elapsed = DurationFormat.hm(clock.elapsedAt(now));
  return clock.isPaused
      ? '$task is paused at $elapsed. Signing out will stop it and save '
            'the time to this account.'
      : '$task is still running ($elapsed). Signing out will stop it and '
            'save the time to this account.';
}

/// Sign out — and, if a session is running, stop it first.
///
/// Signing out used to take the Lock Screen card away and leave the
/// session running for whoever signed in next: their first glance at Home
/// showed somebody else's timer, and the hours went to the wrong account.
///
/// So the session is stopped and credited to the account that earned it,
/// and the order matters. The time has to be known to have reached the
/// server BEFORE anything is thrown away, because once signed out there
/// is no retrying it. If it cannot be confirmed, nothing happens at all —
/// not the sign-out, not the clearing — and the owner is told why.
class SignOutAction extends ConsumerStatefulWidget {
  const SignOutAction({super.key});

  @override
  ConsumerState<SignOutAction> createState() => _SignOutActionState();
}

class _SignOutActionState extends ConsumerState<SignOutAction> {
  bool _busy = false;
  String? _error;

  @override
  Widget build(BuildContext context) {
    final scale = figmaScale(context);
    final error = _error;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SondrAction(
          label: _busy ? 'Stopping…' : 'Sign out',
          supporting: true,
          // Null while busy: the save takes as long as the network does,
          // and a second tap would start a second stop.
          onPressed: _busy ? null : _signOut,
        ),
        if (error != null) ...[
          SizedBox(height: kSpacingPair * scale),
          SondrError(error, textAlign: TextAlign.center),
        ],
      ],
    );
  }

  Future<void> _signOut() async {
    final result = await runSignOut(
      context,
      ref,
      busy: (busy) {
        if (!mounted) return;
        setState(() {
          _busy = busy;
          if (busy) _error = null;
        });
      },
    );
    if (!mounted) return;
    setState(() => _error = result.error);
  }

}

/// What a sign-out ended as.
///
/// A declined prompt is neither: nothing happened and there is nothing to
/// say about it.
typedef SignOutResult = ({bool signedOut, String? error});

/// The sign-out flow, in one place.
///
/// Extracted from [SignOutAction] when sign-out moved into the More sheet,
/// where there is no widget to hold a busy label — and deliberately not
/// changed in the move: the order below is the reason this exists at all,
/// and [SignOutAction]'s own tests still drive it through the widget.
///
/// The time has to be known to have reached the server BEFORE anything is
/// thrown away, because once signed out there is no retrying it. If it
/// cannot be confirmed, nothing happens at all — not the sign-out, not the
/// clearing — and the caller is given the line to show.
///
/// [busy] is called with true when the save starts and false if it fails;
/// a caller with a label to change uses it, and one without passes nothing.
Future<SignOutResult> runSignOut(
  BuildContext context,
  WidgetRef ref, {
  void Function(bool busy)? busy,
  BlurSheetHandle? within,
}) async {
  // Taken once, here. The sign-out blanks the page More was opened from,
  // and with it the widget whose [ref] this is: after that the ref throws.
  // The container does not.
  final container = ProviderScope.containerOf(context, listen: false);
  final timer = container.read(timerControllerProvider.notifier);
  // The card may have been paused from the Lock Screen since this
  // process last looked.
  await timer.sync();
  if (!context.mounted) return (signedOut: false, error: null);

  // BEFORE anything is signed out, stopped or thrown away: signing out
  // ends by signing a fresh guest in, and that needs the server. Offline,
  // the sign-out itself still worked — it is local — and the phone was
  // left with nobody signed in.
  final reachable = await container.read(connectionCheckProvider)();
  if (!reachable) return (signedOut: false, error: kSignOutNeedsConnection);
  if (!context.mounted) return (signedOut: false, error: null);

  // Blank from before the sign-out until the guest's own data is in: no
  // frame of this account is drawn after it.
  //
  // This phone's push token comes off the account first, as the account
  // that wrote it — every way out, session or not: signed out, no pushes.
  // Briefly, as the presence record does: offline, it is deleted with the
  // account or replaced on the next sign-in.
  //
  // Never throws. A failure here is the fresh guest not arriving — the
  // connection went between the check and the call — and it has a line of
  // its own; the guest keeper goes on trying behind it.
  Future<SignOutResult> signOutNow() async {
    try {
      await container
          .read(pushRegistrarProvider)
          .unregister()
          .timeout(kPresenceSignOutWait, onTimeout: () {});
      await switchAccountIn(
        container,
        () => container.read(authRepositoryProvider).signOut(),
      );
      return (signedOut: true, error: null);
    } catch (e) {
      debugPrint('SONDR sign-out error: ${e.runtimeType} :: $e');
      return (signedOut: false, error: kSignOutNeedsConnection);
    }
  }

  final clock = timer.clock;
  if (clock == null) {
    // No session — but a card can still be left over from a launch that
    // was killed mid-session, and it names a task belonging to whoever
    // is leaving. Otherwise: sign out exactly as it always did.
    await container.read(liveActivityProvider).clear();
    return signOutNow();
  }

  final now = container.read(nowProvider)();
  final stop = await showSondrConfirm(
    context,
    title: 'Stop your session?',
    body: signOutPromptBody(clock, now),
    confirmLabel: 'Stop and sign out',
    within: within,
  );
  if (!stop || !context.mounted) return (signedOut: false, error: null);
  // Said yes: the blur goes, and the save happens behind it.
  within?.close();

  busy?.call(true);
  try {
    // Credit it to the account that earned it, and wait to be told the
    // server has it. No camera, no celebration, no notice — this is a
    // sign-out, not the end of a session someone is standing over.
    final outcome = await timer
        .commitKeepingSession()
        .timeout(kSignOutSaveTimeout);
    if (outcome.reachedMilestone && outcome.taskId != null) {
      unawaited(
        autoComposeCollage(ref, outcome.taskId!, outcome.milestoneHours!),
      );
    }
    // Only now: the time is safe, so the session can go. discard()
    // takes the card down itself, which is why the card is not cleared
    // again here.
    await timer.discard();
    // The session's presence record goes as the account that wrote it: a
    // delete still queued when the account changes waits for that account
    // to come back, which a guest never does. Briefly — offline, the
    // record ages out on its own.
    await container
        .read(presenceWriterProvider)
        .settle()
        .timeout(kPresenceSignOutWait, onTimeout: () {});
  } catch (e) {
    debugPrint('SONDR sign-out save error: ${e.runtimeType} :: $e');
    busy?.call(false);
    return (
      signedOut: false,
      error: "Couldn't save your session. Check your connection and try again.",
    );
  }
  // Outside the save's own catch: by here the session IS saved, and a
  // failure to sign out must never be reported as a failure to save it.
  final result = await signOutNow();
  if (!result.signedOut) busy?.call(false);
  return result;
}
