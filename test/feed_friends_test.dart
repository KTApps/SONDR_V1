import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/features/feed/feed_days.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/models/block.dart';
import 'package:sondr/features/friends/models/friendship.dart';

/// Posts shows my posts and my current friends' — not an ex-friend's.
///
/// Unfriending takes them out of MY posts' audiences, but I stay in
/// theirs, so their old day cards and milestones keep arriving. The feed
/// drops them on my side, as it drops a blocked person's, and lets them
/// back the moment we are friends again.
void main() {
  group('fromMeAndFriends', () {
    final items = ['me', 'cass', 'ex', 'cass'];
    String author(String s) => s;

    test('keeps mine and my friends\', in order', () {
      expect(fromMeAndFriends(items, 'me', {'cass'}, author), ['me', 'cass', 'cass']);
    });

    test('no friends: mine alone', () {
      expect(fromMeAndFriends(items, 'me', <String>{}, author), ['me']);
    });

    test('FAILS OPEN — friends not known yet filters nothing', () {
      expect(fromMeAndFriends(items, 'me', null, author), items);
    });
  });

  group('the feed', () {
    late FakeFirebaseFirestore db;
    late StreamController<List<Friendship>> friendships;
    late StreamController<List<Block>> blocks;

    Map<String, dynamic> post(String author, {String type = 'session'}) => {
      'type': type,
      'authorUid': author,
      'author': {'username': author},
      'audience': ['me', author],
      'createdAt': Timestamp.fromDate(DateTime(2026, 10, 1, 9)),
      'taskName': 'Golf',
      'sessionSeconds': 600,
      if (type == 'milestone') ...{'milestoneHours': 20, 'totalHours': 20},
    };

    Friendship friends(String other) => Friendship(
      id: Friendship.pairId('me', other),
      users: ['me', other]..sort(),
      requestedBy: other,
      status: FriendshipStatus.accepted,
      profiles: const {},
    );

    setUp(() async {
      db = FakeFirebaseFirestore();
      await db.collection('posts').doc('mine').set(post('me'));
      await db.collection('posts').doc('cass-day').set(post('cass'));
      await db.collection('posts').doc('ex-day').set(post('ex'));
      await db.collection('posts').doc('ex-milestone').set(post('ex', type: 'milestone'));
      await db.collection('posts').doc('blocked-day').set(post('bob'));
      friendships = StreamController<List<Friendship>>.broadcast();
      blocks = StreamController<List<Block>>.broadcast();
      addTearDown(friendships.close);
      addTearDown(blocks.close);
    });

    ProviderContainer container() {
      final c = ProviderContainer(
        overrides: [
          currentUidProvider.overrideWithValue('me'),
          postsRepositoryProvider.overrideWithValue(PostsRepository(db: db, uid: 'me')),
          friendsRepositoryProvider.overrideWithValue(_AnyRepo()),
          friendshipsProvider.overrideWith((ref) => friendships.stream),
          blockedAccountsProvider.overrideWith((ref) => blocks.stream),
          feedNowProvider.overrideWithValue(() => DateTime(2026, 10, 1, 12)),
        ],
      );
      addTearDown(c.dispose);
      c.listen(feedProvider, (_, _) {});
      return c;
    }

    Future<Set<String>> ids(ProviderContainer c) async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      return {for (final p in c.read(feedProvider).requireValue) p.id};
    }

    test('an ex-friend\'s day card and milestone are gone at once; re-friended, they are back', () async {
      final c = container();
      blocks.add(const []);
      friendships.add([friends('cass'), friends('ex'), friends('bob')]);
      expect(await ids(c), {'mine', 'cass-day', 'ex-day', 'ex-milestone', 'blocked-day'});

      // Unfriended: the friendship is deleted.
      friendships.add([friends('cass'), friends('bob')]);
      expect(await ids(c), {'mine', 'cass-day', 'blocked-day'});

      // Friends again.
      friendships.add([friends('cass'), friends('ex'), friends('bob')]);
      expect(await ids(c), {'mine', 'cass-day', 'ex-day', 'ex-milestone', 'blocked-day'});
    });

    test('a pending request is not a friendship', () async {
      final c = container();
      blocks.add(const []);
      friendships.add([
        friends('cass'),
        Friendship(
          id: Friendship.pairId('me', 'ex'),
          users: ['ex', 'me'],
          requestedBy: 'ex',
          status: FriendshipStatus.pending,
          profiles: const {},
        ),
      ]);
      expect(await ids(c), {'mine', 'cass-day'});
    });

    test('a blocked person stays hidden, friendship or not', () async {
      final c = container();
      blocks.add(const [Block(blocker: 'me', blocked: 'bob', username: 'bob', displayName: 'Bob')]);
      friendships.add([friends('cass'), friends('bob')]);
      expect(await ids(c), {'mine', 'cass-day'});
      friendships.add([friends('cass')]);
      expect(await ids(c), {'mine', 'cass-day'});
    });
  });
}

/// There is a friends backend; what it holds comes from [friendshipsProvider].
class _AnyRepo implements FriendsRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
