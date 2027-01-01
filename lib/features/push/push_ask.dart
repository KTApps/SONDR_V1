import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/backend.dart';
import '../../shared/blur_sheet.dart';
import '../feed/posts_repository.dart';
import '../feed/single_post_screen.dart';
import '../feed/widgets/comments_sheet.dart';
import '../friends/friends_repository.dart';
import '../friends/models/friendship.dart';
import '../profile/other_profile_screen.dart';
import 'push_platform.dart';
import 'push_settings.dart';

/// Asking for push notifications, and what a tapped push opens.
///
/// Never Apple's prompt cold: our own question first, at a moment the
/// answer means something — the first friend, or, for someone who already
/// has friends, the first launch of 115 once What's new (if any) is gone.
/// "Not now" is asked once more after their next share; a second "Not now"
/// is the last. More can always turn it on.

const String kPushAskTitle = 'Know when friends comment or reach a milestone?';
const String kPushAskBody = 'Comments, replies, milestones and friend requests.';
const String kPushTurnOn = 'Turn on';
const String kPushNotNow = 'Not now';

/// When a question may come.
enum PushAskEvent {
  /// A first friend: a request sent, or one accepted.
  friend,

  /// A launch with friends already, once What's new has gone.
  launch,

  /// A post just shared.
  share,
}

/// What this phone has been asked, and said.
@immutable
class PushAskState {
  const PushAskState({this.firstShown = false, this.secondShown = false, this.declines = 0});

  final bool firstShown;
  final bool secondShown;
  final int declines;
}

/// Whether to ask now. Pure, so the whole schedule is tested on its own.
bool shouldAskForPush(
  PushAskEvent event, {
  required PushPermission permission,
  required PushAskState state,
  required bool hasFriend,
}) {
  // Apple has had its answer: only More, and Settings, from here.
  if (permission != PushPermission.notDetermined) return false;
  if (state.declines >= 2) return false;
  return switch (event) {
    PushAskEvent.friend => !state.firstShown,
    PushAskEvent.launch => !state.firstShown && hasFriend,
    PushAskEvent.share => state.firstShown && state.declines == 1 && !state.secondShown,
  };
}

abstract interface class PushAskStore {
  Future<PushAskState> read();
  Future<void> write(PushAskState state);
}

class PrefsPushAskStore implements PushAskStore {
  static const String firstKey = 'sondr.pushAsk.firstShown';
  static const String secondKey = 'sondr.pushAsk.secondShown';
  static const String declinesKey = 'sondr.pushAsk.declines';

  @override
  Future<PushAskState> read() async {
    final p = await SharedPreferences.getInstance();
    return PushAskState(
      firstShown: p.getBool(firstKey) ?? false,
      secondShown: p.getBool(secondKey) ?? false,
      declines: p.getInt(declinesKey) ?? 0,
    );
  }

  @override
  Future<void> write(PushAskState s) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(firstKey, s.firstShown);
    await p.setBool(secondKey, s.secondShown);
    await p.setInt(declinesKey, s.declines);
  }
}

final pushAskStoreProvider = Provider<PushAskStore>((ref) => PrefsPushAskStore());

/// The question, as a view: "Turn on", bold and white, over "Not now",
/// quiet. No Back: "Not now" is the way out (a tap on the blur says the
/// same).
BlurView pushAskView({required VoidCallback onTurnOn, required VoidCallback onNotNow}) => BlurView(
  title: kPushAskTitle,
  explanation: kPushAskBody,
  showExit: false,
  items: [
    BlurItem(label: kPushTurnOn, weight: FontWeight.w700, onTap: onTurnOn),
    BlurItem(label: kPushNotNow, quiet: true, weight: FontWeight.w400, onTap: onNotNow),
  ],
);

/// "Turn on": Apple's prompt, then the account's setting to match.
Future<void> turnOnPush(WidgetRef ref) async {
  final answer = await ref.read(pushPermissionProvider.notifier).request();
  try {
    await ref.read(pushBackendProvider)?.setEnabled(answer == PushPermission.authorized);
  } catch (e) {
    debugPrint('SONDR push setting: $e');
  }
}

/// Ask, if this is a moment to. Returns whether the question was shown.
Future<bool> maybeAskForPush(BuildContext context, WidgetRef ref, PushAskEvent event) async {
  if (ref.read(pushBackendProvider) == null) return false; // a guest, or no Firebase
  final store = ref.read(pushAskStoreProvider);
  final state = await store.read();
  final permission = await ref.read(pushPermissionProvider.future);
  final hasFriend = ref.read(friendsProvider).isNotEmpty;
  if (!shouldAskForPush(event, permission: permission, state: state, hasFriend: hasFriend)) {
    return false;
  }
  if (!context.mounted) return false;
  final second = event == PushAskEvent.share;
  // Counted as shown before it is: a question cut short is not asked again.
  await store.write(PushAskState(
    firstShown: true,
    secondShown: state.secondShown || second,
    declines: state.declines,
  ));
  if (!context.mounted) return false;
  var turnedOn = false;
  await showBlurSheet(context, (handle) => pushAskView(
    onTurnOn: () {
      turnedOn = true;
      handle.close();
    },
    onNotNow: handle.close,
  ));
  if (turnedOn) {
    await turnOnPush(ref);
  } else {
    final now = await store.read();
    await store.write(PushAskState(
      firstShown: now.firstShown,
      secondShown: now.secondShown,
      declines: now.declines + 1,
    ));
  }
  return true;
}

/// A share landed: the moment for the second question, if there is one.
class PushShareSignal extends Notifier<int> {
  @override
  int build() => 0;
  void shared() => state++;
}

final pushShareSignalProvider = NotifierProvider<PushShareSignal, int>(PushShareSignal.new);

/// Where a tapped push goes.
enum PushDestination { profile, post, comments }

PushDestination? pushDestinationOf(String type) => switch (type) {
  'request' || 'accepted' || 'invite' => PushDestination.profile,
  'comment' || 'reply' => PushDestination.comments,
  'milestone' || 'finished' => PushDestination.post,
  _ => null,
};

/// Open what [tap] is about: the person, the post, or the post with its
/// comments open.
Future<void> routePushTap(BuildContext context, WidgetRef ref, PushTap tap) async {
  final where = pushDestinationOf(tap.type);
  switch (where) {
    case null:
      return;
    case PushDestination.profile:
      final uid = tap.fromUid;
      if (uid != null) openProfile(context, ref, uid);
    case PushDestination.post:
    case PushDestination.comments:
      final id = tap.postId;
      final repo = ref.read(postsRepositoryProvider);
      if (id == null || repo == null) return;
      final post = await repo.fetchPost(id);
      if (post == null || !context.mounted) return;
      unawaited(Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => SinglePostScreen(post: post)),
      ));
      if (where == PushDestination.comments) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        if (context.mounted) await showCommentsSheet(context, id);
      }
  }
}

/// Counts toward "a first friend": a friendship accepted, or a request I
/// sent.
bool _countsAsFriend(Friendship f, String? me) =>
    f.status == FriendshipStatus.accepted ||
    (f.status == FriendshipStatus.pending && f.requestedBy == me);

/// Around the shell: asks at the right moments, and opens tapped pushes —
/// the one that launched the app once the app is ready, and every one
/// after.
class PushHost extends ConsumerStatefulWidget {
  const PushHost({super.key, required this.settled, required this.child});

  /// The launch is over: the shell is up and nothing (onboarding, What's
  /// new) stands over it.
  final bool settled;
  final Widget child;

  @override
  ConsumerState<PushHost> createState() => _PushHostState();
}

class _PushHostState extends ConsumerState<PushHost> {
  StreamSubscription<PushTap>? _taps;
  bool _launched = false;

  @override
  void initState() {
    super.initState();
    final platform = ref.read(pushPlatformProvider);
    if (platform != null) {
      unawaited(platform.showInForeground().catchError((Object _) {}));
      _taps = platform.taps.listen((tap) {
        if (mounted) routePushTap(context, ref, tap);
      });
    }
    if (widget.settled) _settle();
  }

  @override
  void didUpdateWidget(PushHost old) {
    super.didUpdateWidget(old);
    if (widget.settled && !old.settled) _settle();
  }

  void _settle() {
    if (_launched) return;
    _launched = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final platform = ref.read(pushPlatformProvider);
      final tap = await platform?.initialTap();
      if (!mounted) return;
      if (tap != null) {
        await routePushTap(context, ref, tap);
        return;
      }
      await maybeAskForPush(context, ref, PushAskEvent.launch);
    });
  }

  @override
  void dispose() {
    _taps?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<List<Friendship>>>(friendshipsProvider, (previous, next) {
      final before = previous?.value;
      final after = next.value;
      if (before == null || after == null || !widget.settled) return;
      final me = ref.read(currentUidProvider);
      final had = before.any((f) => _countsAsFriend(f, me));
      final has = after.any((f) => _countsAsFriend(f, me));
      if (!had && has) maybeAskForPush(context, ref, PushAskEvent.friend);
    });
    ref.listen<int>(pushShareSignalProvider, (_, _) {
      if (widget.settled) maybeAskForPush(context, ref, PushAskEvent.share);
    });
    return widget.child;
  }
}
