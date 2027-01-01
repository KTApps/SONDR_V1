import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/backend.dart';
import '../../core/theme/greyscale_tokens.dart';
import '../../core/utils/figma_scale.dart';
import '../auth/guest_prompts.dart';
import '../friends/friends_repository.dart';
import '../friends/friends_screen.dart';
import '../notifications/notifications_repository.dart';

/// The friends line on Profile: how many, and whether something is new.
///
/// One line under the milestone line, the way into Friends. Quiet when
/// there is nothing to be told; bold, white and dotted when a request or an
/// acceptance has arrived since Friends was last opened.

const String kAddFriends = 'Add friends';
const Key kFriendsLineKey = ValueKey('profile-friends-line');
const Key kFriendsDotKey = ValueKey('profile-friends-dot');

/// The dot beside the line when something is new.
const double kFriendsDot = 6;
const double kFriendsDotGap = 6;

/// "Add friends", "1 friend", "12 friends".
String friendsLineLabel(int count) => switch (count) {
  <= 0 => kAddFriends,
  1 => '1 friend',
  _ => '$count friends',
};

/// When Friends was last opened, on this phone, per account.
abstract interface class FriendsSeenStore {
  Future<DateTime?> read(String uid);
  Future<void> write(String uid, DateTime at);
}

class PrefsFriendsSeenStore implements FriendsSeenStore {
  static String key(String uid) => 'sondr.friendsSeenAt.$uid';

  @override
  Future<DateTime?> read(String uid) async {
    final ms = (await SharedPreferences.getInstance()).getInt(key(uid));
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  @override
  Future<void> write(String uid, DateTime at) async {
    await (await SharedPreferences.getInstance())
        .setInt(key(uid), at.millisecondsSinceEpoch);
  }
}

final friendsSeenStoreProvider =
    Provider<FriendsSeenStore>((ref) => PrefsFriendsSeenStore());

/// When this account last opened Friends here; null for never (or not
/// read yet).
class FriendsSeenAt extends AsyncNotifier<DateTime?> {
  @override
  Future<DateTime?> build() async {
    final uid = ref.watch(currentUidProvider);
    if (uid == null) return null;
    try {
      return await ref.watch(friendsSeenStoreProvider).read(uid);
    } catch (e) {
      debugPrint('SONDR friends seen read error: ${e.runtimeType}');
      return null;
    }
  }

  /// Friends was opened: nothing that has arrived up to now is new.
  Future<void> markSeen([DateTime? at]) async {
    final uid = ref.read(currentUidProvider);
    if (uid == null) return;
    final now = at ?? DateTime.now();
    state = AsyncData(now);
    try {
      await ref.read(friendsSeenStoreProvider).write(uid, now);
    } catch (e) {
      debugPrint('SONDR friends seen write error: ${e.runtimeType}');
    }
  }
}

final friendsSeenAtProvider =
    AsyncNotifierProvider<FriendsSeenAt, DateTime?>(FriendsSeenAt.new);

/// Whether a friend request or an acceptance is unread.
///
/// The notices are the in-app notifications' own — the same stream, so no
/// read is added for this. What is "new" is anything since Friends was last
/// opened; before it ever has been, since the notifications were last
/// looked at, so an account arriving from an older build is not told about
/// a request it dealt with long ago.
bool friendsNews(
  List<AppNotification> items, {
  required DateTime? friendsSeenAt,
  required DateTime? notificationsSeenAt,
}) {
  final since = friendsSeenAt ?? notificationsSeenAt;
  for (final n in items) {
    if (n.type != NotificationType.request &&
        n.type != NotificationType.accepted) {
      continue;
    }
    final at = n.at;
    if (at == null) continue;
    if (since == null || at.isAfter(since)) return true;
  }
  return false;
}

final friendsNewsProvider = Provider<bool>((ref) {
  final seen = ref.watch(friendsSeenAtProvider);
  // Not known yet: say nothing rather than flash a dot that then goes.
  if (!seen.hasValue) return false;
  return friendsNews(
    ref.watch(myNotificationsProvider).value ?? const [],
    friendsSeenAt: seen.value,
    notificationsSeenAt: ref.watch(notificationsSeenAtProvider).value,
  );
});

/// The line itself. Supporting size, centred; opens Friends.
class FriendsLine extends ConsumerWidget {
  const FriendsLine({super.key, this.padding = EdgeInsets.zero});

  /// Air around the words that is still the line's to be tapped on: the
  /// gaps above and below it, so the target is not the height of 13pt type.
  final EdgeInsets padding;

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    // Friends and handles live on a permanent account.
    if (!requireAccount(
      context,
      ref,
      message:
          'Create an account to pick a handle and add friends. Your '
          'friends and progress stay safe if you change phones.',
    )) {
      return;
    }
    final seen = ref.read(friendsSeenAtProvider.notifier);
    seen.markSeen();
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const FriendsScreen()));
    // What arrived while Friends was open was seen there.
    seen.markSeen();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = GreyscaleTokens.of(context);
    final theme = Theme.of(context);
    final scale = figmaScale(context);
    final count = ref.watch(friendCountProvider);
    final news = ref.watch(friendsNewsProvider);

    return GestureDetector(
      key: kFriendsLineKey,
      behavior: HitTestBehavior.opaque,
      onTap: () => _open(context, ref),
      child: Padding(
        padding: padding,
        child: Center(
          heightFactor: 1,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  friendsLineLabel(count),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 13 * scale,
                    fontWeight: news ? FontWeight.w700 : FontWeight.w400,
                    color: news ? tokens.textPrimary : tokens.textSecondary,
                  ),
                ),
              ),
              if (news) ...[
                SizedBox(width: kFriendsDotGap * scale),
                // A mark, not a fill: the one dot the page has.
                Container(
                  key: kFriendsDotKey,
                  width: kFriendsDot,
                  height: kFriendsDot,
                  decoration: BoxDecoration(
                    color: tokens.textPrimary,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
