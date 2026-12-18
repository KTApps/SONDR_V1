import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/features/auth/models/profile.dart';
import 'package:sondr/features/auth/profile_repository.dart';
import 'package:sondr/features/feed/models/comment.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/feed/single_post_screen.dart';
import 'package:sondr/features/feed/widgets/comments_sheet.dart';
import 'package:sondr/features/feed/widgets/post_card_chrome.dart';
import 'package:sondr/features/feed/widgets/post_chrome.dart';
import 'package:sondr/features/friends/content_prune.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/friends_screen.dart';
import 'package:sondr/features/friends/models/block.dart';
import 'package:sondr/features/friends/models/friendship.dart';
import 'package:sondr/features/notifications/notifications_page.dart';
import 'package:sondr/features/notifications/notifications_repository.dart';
import 'package:sondr/features/profile/public_profile.dart';

/// A handle is copied onto a friendship, a notice, a post and a comment the
/// day each is written, and none of the copies is ever rewritten. So after
/// B changed handle, everything B had already touched went on saying the
/// old one (audit of build 117, finding 23).
///
/// Each row now prints the handle B holds NOW, read from B's public
/// profile, and the stored copy only until that is known — or for good,
/// where there is no public profile to read.
///
/// The repository is the real one over a fake Firestore, so the reads that
/// are counted are the ones the app makes.
class _Profiles extends PublicProfilesRepository {
  _Profiles({required super.db, this.broken = false}) : super(uid: 'me');

  /// Reads that would reach the server, by whose profile they asked for.
  final asked = <String>[];

  /// Every read fails, as it does with no network and nothing cached.
  final bool broken;

  @override
  Future<PublicProfile?> fetch(
    String ofUid, {
    Source source = Source.serverAndCache,
  }) {
    if (broken) throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
    if (source != Source.cache) asked.add(ofUid);
    return super.fetch(ofUid, source: source);
  }
}

/// Prunes nothing; no test here unfriends anybody.
class _NoPrune implements ContentPruner {
  @override
  dynamic noSuchMethod(Invocation invocation) async {}
}

const _old = 'oldb';
const _new = 'newb';

SessionPost _post(String id, String authorUid, String handle) => SessionPost(
  id: id,
  authorUid: authorUid,
  author: PostAuthor(username: handle, displayName: ''),
  createdAt: DateTime(2026, 10, 1, 9),
  caption: null,
  taskName: 'Spanish',
  sessionSeconds: 1800,
);

void main() {
  late FakeFirebaseFirestore db;
  late _Profiles profiles;

  /// B's public profile as it stands after the change. Nothing else of B's
  /// is touched: the friendship, the notice and the post keep the old copy.
  Future<void> bHolds(String handle) => db.doc('publicProfiles/b').set({
    'handle': handle,
    'displayName': '',
    'hours': 3,
  });

  setUp(() {
    db = FakeFirebaseFirestore();
    profiles = _Profiles(db: db);
  });

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    List<Friendship> friendships = const [],
    List<AppNotification> notices = const [],
    List<Comment> comments = const [],
    _Profiles? using,
    FriendsRepository? friends,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUidProvider.overrideWithValue('me'),
          publicProfilesRepositoryProvider.overrideWithValue(using ?? profiles),
          if (friends != null) friendsRepositoryProvider.overrideWithValue(friends),
          currentProfileProvider.overrideWith(
            (ref) async => const Profile(uid: 'me', username: 'ada', displayName: 'Ada'),
          ),
          blockedAccountsProvider.overrideWith((ref) => Stream.value(const <Block>[])),
          friendshipsProvider.overrideWith((ref) => Stream.value(friendships)),
          myNotificationsProvider.overrideWith((ref) => Stream.value(notices)),
          postCommentsProvider.overrideWith((ref, id) => AsyncValue.data(comments)),
        ],
        child: MaterialApp(theme: AppTheme.dark(), home: home),
      ),
    );
    await tester.pumpAndSettle();
  }

  final friendship = Friendship(
    id: Friendship.pairId('me', 'b'),
    users: const ['b', 'me'],
    requestedBy: 'b',
    status: FriendshipStatus.accepted,
    profiles: const {'b': FriendIdentity(username: _old, displayName: '')},
  );

  final notice = AppNotification(
    id: 'n1',
    type: NotificationType.like,
    actorUid: 'b',
    actorHandle: _old,
    at: DateTime.now(),
    postId: 'p',
  );

  group('after B changes handle', () {
    testWidgets('my friends list says the new one', (tester) async {
      // iOS, as the app is: see accept_notice_test for what Android's
      // selection handle does to this screen.
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await bHolds(_new);
      await pump(tester, const FriendsScreen(), friendships: [friendship]);
      expect(find.text(_new), findsOneWidget);
      expect(find.text(_old), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('searching the new one finds a friend, not somebody to add', (tester) async {
      // Where B stood with me was worked out by comparing the handle found
      // with the handle on the friendship — the old one — so B, found by
      // the new name, was offered "Add".
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await bHolds(_new);
      await db.doc('usernames/$_new').set({'uid': 'b'});
      await pump(
        tester,
        const FriendsScreen(),
        friendships: [friendship],
        friends: FriendsRepository(db: db, uid: 'me', pruner: _NoPrune()),
      );
      await tester.enterText(find.byType(TextField), _new);
      // Past the search's own debounce.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text(_new), findsWidgets);
      expect(find.text('Friends'), findsOneWidget);
      expect(find.text('Add'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a notice from B says the new one', (tester) async {
      await bHolds(_new);
      await pump(tester, const NotificationsPage(), notices: [notice]);
      expect(find.textContaining(_new, findRichText: true), findsOneWidget);
      expect(find.textContaining(_old, findRichText: true), findsNothing);
    });

    testWidgets('the header over B\'s post says the new one, on its own page too', (tester) async {
      await bHolds(_new);
      await pump(tester, SinglePostScreen(post: _post('p', 'b', _old)));
      expect(find.text(_new), findsOneWidget);
      expect(find.text(_old), findsNothing);
    });

    testWidgets('B\'s comment says the new one', (tester) async {
      await bHolds(_new);
      await pump(
        tester,
        const Scaffold(body: CommentsSheet(postId: 'p')),
        comments: [
          Comment(
            id: 'c',
            authorUid: 'b',
            author: const PostAuthor(username: _old, displayName: ''),
            text: 'hello',
            createdAt: DateTime(2026, 10, 1, 9),
          ),
        ],
      );
      expect(find.text('@$_new'), findsOneWidget);
      expect(find.text('@$_old'), findsNothing);
    });
  });

  // Audit before 122, item 10: the NAME was still the day's copy. A name
  // is what a comment and a byline print first, and at sign-up it is the
  // handle itself — so B's old posts went on saying the old handle through
  // the name, live handle or not.
  group('after B changes name', () {
    Future<void> bIs(String name) => db.doc('publicProfiles/b').set({
      'handle': _new,
      'displayName': name,
      'hours': 3,
    });

    Comment said(String name) => Comment(
      id: 'c',
      authorUid: 'b',
      author: PostAuthor(username: _old, displayName: name),
      text: 'hello',
      createdAt: DateTime(2026, 10, 1, 9),
    );

    testWidgets('B\'s comment says the new name', (tester) async {
      await bIs('Bea Now');
      await pump(
        tester,
        const Scaffold(body: CommentsSheet(postId: 'p')),
        comments: [said('Bea Then')],
      );
      expect(find.text('Bea Now'), findsOneWidget);
      expect(find.text('Bea Then'), findsNothing);
    });

    testWidgets('a name B has dropped gives way to the handle they hold', (tester) async {
      await bIs('');
      await pump(
        tester,
        const Scaffold(body: CommentsSheet(postId: 'p')),
        comments: [said(_old)],
      );
      expect(find.text('@$_new'), findsOneWidget);
      expect(find.text(_old), findsNothing);
    });

    testWidgets('the byline on a post says the new name', (tester) async {
      await bIs('Bea Now');
      await pump(
        tester,
        Scaffold(
          body: PostAuthorRow(
            author: const PostAuthor(username: _old, displayName: 'Bea Then'),
            authorUid: 'b',
            createdAt: DateTime(2026, 10, 1, 9),
          ),
        ),
      );
      expect(find.text('Bea Now'), findsOneWidget);
      expect(find.text('Bea Then'), findsNothing);
    });

    testWidgets('no public profile: the stored name stands', (tester) async {
      await pump(
        tester,
        const Scaffold(body: CommentsSheet(postId: 'p')),
        comments: [said('Bea Then')],
      );
      expect(find.text('Bea Then'), findsOneWidget);
    });

    testWidgets('the name costs no read the handle had not made', (tester) async {
      await bIs('Bea Now');
      await pump(
        tester,
        const Scaffold(body: CommentsSheet(postId: 'p')),
        comments: [said('Bea Then')],
      );
      expect(profiles.asked, ['b']);
    });
  });

  group('with nothing to read, the stored handle stands', () {
    testWidgets('no public profile: friends list, notice and post header', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await pump(tester, const FriendsScreen(), friendships: [friendship]);
      expect(find.text(_old), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;

      await pump(tester, const NotificationsPage(), notices: [notice]);
      expect(find.textContaining(_old, findRichText: true), findsOneWidget);

      await pump(tester, SinglePostScreen(post: _post('p', 'b', _old)));
      expect(find.text(_old), findsOneWidget);
    });

    testWidgets('a public profile with an empty handle is not a name', (tester) async {
      await bHolds('');
      await pump(tester, SinglePostScreen(post: _post('p', 'b', _old)));
      expect(find.text(_old), findsOneWidget);
    });

    testWidgets('a read that fails shows the stored handle, not an error', (tester) async {
      final broken = _Profiles(db: db, broken: true);
      await pump(tester, SinglePostScreen(post: _post('p', 'b', _old)), using: broken);
      expect(find.text(_old), findsOneWidget);
      expect(tester.takeException(), isNull);
      // Take the tree down, and with it the provider's own retry timer.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 10));
    });
  });

  group('what it costs', () {
    testWidgets('one read per author, however many posts and rebuilds', (tester) async {
      await bHolds(_new);
      await db.doc('publicProfiles/c').set({'handle': 'cass', 'displayName': '', 'hours': 1});
      Widget feed() => Scaffold(
        body: ListView(
          children: [
            for (var i = 0; i < 6; i++)
              PostHeader(
                key: ValueKey(i),
                author: PostAuthor(username: i.isEven ? _old : 'cass', displayName: ''),
                authorUid: i.isEven ? 'b' : 'c',
                line: 'line $i',
              ),
            // Mine: named from my own profile, never read.
            const PostHeader(
              author: PostAuthor(username: 'ada', displayName: ''),
              authorUid: 'me',
              line: 'mine',
            ),
          ],
        ),
      );
      await pump(tester, feed());
      expect(find.text(_new), findsNWidgets(3));
      expect(find.text('cass'), findsNWidgets(3));
      expect(profiles.asked..sort(), ['b', 'c'], reason: 'six posts, two authors, two reads');

      // The same feed again, and again: nothing more is asked.
      for (var i = 0; i < 3; i++) {
        await pump(tester, feed());
      }
      expect(profiles.asked, hasLength(2));
    });

    testWidgets('my own post is named from my profile as it stands', (tester) async {
      await pump(tester, SinglePostScreen(post: _post('p', 'me', 'adaold')));
      expect(find.text('ada'), findsOneWidget);
      expect(find.text('adaold'), findsNothing);
      expect(profiles.asked, isEmpty);
    });
  });
}
