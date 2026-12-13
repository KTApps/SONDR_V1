import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/friends/content_prune.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/models/friendship.dart';

/// Two writes the rules refused whole, from the audit of build 117.
///
/// The fake Firestore here evaluates no rules, so these pin down WHAT the
/// app writes; that the rules accept exactly those writes is proved against
/// the emulator, in test/rules ("blocking, from any profile" and "a reply
/// under somebody else's comment").
void main() {
  const me = 'me';

  group('a reply to a comment by somebody who is not my friend', () {
    late FakeFirebaseFirestore db;

    // "author" is my friend; "other" is the author's friend, not mine.
    setUp(() async {
      db = FakeFirebaseFirestore();
      await db.doc('users/$me/meta/profile').set({'username': 'me'});
      await db.doc('friendships/author__me').set({
        'users': ['author', me],
        'status': 'accepted',
        'requestedBy': me,
      });
      await db.doc('posts/p').set({
        'authorUid': 'author',
        'audience': ['author', me, 'other'],
        'commentCount': 1,
      });
      await db.doc('posts/p/comments/c').set({
        'authorUid': 'other',
        'audience': ['author', me, 'other'],
        'text': 'hi',
      });
    });

    test('posts, and carries no notice to the non-friend', () async {
      await PostsRepository(db: db, uid: me).addComment('p', 'reply', parentId: 'c');

      final comments = await db.collection('posts/p/comments').get();
      expect(comments.docs.length, 2, reason: 'the reply is there');
      expect((await db.doc('posts/p').get()).data()?['commentCount'], 2);
      // A notice to a non-friend is refused by the rules, and it was in the
      // reply's own batch — so the reply never posted.
      final toOther = await db.collection('notifications/other/items').get();
      expect(toOther.docs, isEmpty);
      // The post's author is my friend, and still hears of it.
      final toAuthor = await db.collection('notifications/author/items').get();
      expect(toAuthor.docs.single.data()['type'], 'comment');
    });

    test('a pending request is not a friendship: still no notice', () async {
      await db.doc('friendships/me__other').set({
        'users': [me, 'other'],
        'status': 'pending',
        'requestedBy': me,
      });
      await PostsRepository(db: db, uid: me).addComment('p', 'reply', parentId: 'c');
      expect((await db.collection('notifications/other/items').get()).docs, isEmpty);
    });

    test('a reply to a FRIEND\'s comment still tells them', () async {
      await db.doc('friendships/me__other').set({
        'users': [me, 'other'],
        'status': 'accepted',
        'requestedBy': me,
      });
      await PostsRepository(db: db, uid: me).addComment('p', 'reply', parentId: 'c');
      final toOther = await db.collection('notifications/other/items').get();
      expect(toOther.docs.single.data()['type'], 'reply');
    });
  });

  group('blocking somebody who is not a friend', () {
    const them = 'them';
    late FakeFirebaseFirestore db;
    late FriendsRepository repo;

    setUp(() {
      db = FakeFirebaseFirestore();
      repo = FriendsRepository(db: db, uid: me, pruner: _NoPrune());
    });

    Future<void> block() =>
        repo.blockUser(targetUid: them, username: 'them', displayName: 'Them');

    test('a stranger: the block is recorded', () async {
      await block();
      final blockDoc = await db.doc('blocks/${me}__$them').get();
      expect(blockDoc.data()?['blocked'], them);
    });

    test('a friend: the block is recorded and the friendship goes', () async {
      final pair = Friendship.pairId(me, them);
      await db.doc('friendships/$pair').set({
        'users': [me, them]..sort(),
        'status': 'accepted',
        'requestedBy': me,
      });
      await block();
      expect((await db.doc('blocks/${me}__$them').get()).exists, isTrue);
      expect((await db.doc('friendships/$pair').get()).exists, isFalse);
    });

    test('after unfriending: the block is recorded', () async {
      final pair = Friendship.pairId(me, them);
      await db.doc('friendships/$pair').set({
        'users': [me, them]..sort(),
        'status': 'accepted',
        'requestedBy': me,
      });
      await repo.remove(pair);
      await block();
      expect((await db.doc('blocks/${me}__$them').get()).exists, isTrue);
    });
  });
}

class _NoPrune implements ContentPruner {
  @override
  dynamic noSuchMethod(Invocation i) => Future<void>.value();
}
