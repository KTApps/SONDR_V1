import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/friends/audience_widen.dart';
import 'package:sondr/features/friends/content_prune.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/models/friendship.dart';
import 'package:sondr/features/notifications/notifications_repository.dart';
import 'package:sondr/features/profile/friend_mirror.dart';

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

  /// Audit of build 117, #22 and #24.
  ///
  /// #24: the launch check re-read every post and comment of mine on every
  /// launch. #22: only the one who unfriended pruned; the one who WAS
  /// unfriended never took the other out, so the unfriender kept reading
  /// their old posts. Both are the same fix: remember the friend list the
  /// last finished run saw, and act only on who arrived and who left.
  group('audiences follow the friend list, only when it changes', () {
    late _Content content;
    late _MemoryFriendSets sets;
    late Set<String> server;
    late int serverReads;
    late bool offline;

    AudienceReconciler build([String uid = me]) => AudienceReconciler(
          uid: uid,
          store: sets,
          confirmed: () async {
            serverReads++;
            if (offline) throw StateError('offline');
            return {...server};
          },
          widener: AudienceWidener(
            uid: uid,
            audiences: content,
            blocked: () async => const {},
            former: () => sets.former(uid),
          ),
          pruner: ContentPruner(
            uid: uid,
            audiences: content,
            pending: _MemoryPending(),
          ),
        );

    setUp(() {
      content = _Content(
        posts: {
          'posts/p1': [me, 'a', 'b'],
          'posts/p2': [me, 'a'],
        },
        comments: {
          // Mine, under a's post.
          'posts/x/comments/c': ('posts/x', [me, 'a', 'b']),
        },
        others: {'posts/x': [me, 'a', 'b']},
      );
      sets = _MemoryFriendSets();
      server = {'a', 'b'};
      serverReads = 0;
      offline = false;
    });

    test('nothing changed: not one read, not one write', () async {
      sets.friendsOf[me] = {'a', 'b'};
      await build().reconcile({'a', 'b'});
      expect(serverReads, 0);
      expect(content.reads, 0);
      expect(content.writes, 0);
    });

    test('the first launch with nothing stored runs once, then never again',
        () async {
      // 'gone' unfriended me before this build: still in an old post.
      content.posts['posts/p1']!.add('gone');
      final r = build();
      await r.reconcile({'a', 'b'});
      expect(content.posts['posts/p1'], [me, 'a', 'b'],
          reason: 'not a friend now: taken out');
      expect(content.posts['posts/p2'], [me, 'a', 'b'],
          reason: 'a friend the post predates: let in');
      expect(sets.friendsOf[me], {'a', 'b'});

      final reads = content.reads;
      final writes = content.writes;
      await r.reconcile({'a', 'b'});
      expect(content.reads, reads);
      expect(content.writes, writes);
    });

    test('a friend gained: let in, and nothing else is touched', () async {
      sets.friendsOf[me] = {'a'};
      await build().reconcile({'a', 'b'});
      expect(content.posts['posts/p2'], [me, 'a', 'b']);
      expect(content.removals, isEmpty);
      expect(sets.friendsOf[me], {'a', 'b'});
    });

    test('a friend lost while the app was closed: out of my posts AND comments',
        () async {
      // b unfriended me (or blocked me — the same thing from here). My
      // phone did nothing; all it has is the list it saved last time.
      sets.friendsOf[me] = {'a', 'b'};
      server = {'a'};
      await build().reconcile({'a'});
      expect(content.posts['posts/p1'], [me, 'a']);
      expect(content.comments['posts/x/comments/c']!.$2, [me, 'a']);
      expect(sets.friendsOf[me], {'a'});
      expect(sets.formerOf[me], {'b'});
    });

    test('and the comment does not follow its post back to them', () async {
      sets.friendsOf[me] = {'a', 'b'};
      server = {'a'};
      final r = build();
      await r.reconcile({'a'});
      // Later a new friend arrives; a's post still reaches b.
      server = {'a', 'n'};
      await r.reconcile({'a', 'n'});
      expect(content.comments['posts/x/comments/c']!.$2, [me, 'a']);
      expect(content.posts['posts/p1'], [me, 'a', 'n']);
    });

    test('friends again: they are no longer somebody who left', () async {
      sets.friendsOf[me] = {'a'};
      sets.formerOf[me] = {'b'};
      await build().reconcile({'a', 'b'});
      expect(sets.formerOf[me], isEmpty);
      expect(content.posts['posts/p2'], [me, 'a', 'b']);
    });

    test('a prune that failed is not saved, and is tried again next launch',
        () async {
      sets.friendsOf[me] = {'a', 'b'};
      server = {'a'};
      content.failRemovals = true;
      await build().reconcile({'a'});
      expect(sets.friendsOf[me], {'a', 'b'}, reason: 'still a difference');
      expect(content.posts['posts/p1'], [me, 'a', 'b']);

      content.failRemovals = false;
      await build().reconcile({'a'});
      expect(content.posts['posts/p1'], [me, 'a']);
      expect(sets.friendsOf[me], {'a'});
    });

    test('a widen that failed is not saved either, but the loss beside it is',
        () async {
      sets.friendsOf[me] = {'a', 'b'};
      server = {'a', 'n'};
      content.failAdds = true;
      await build().reconcile({'a', 'n'});
      expect(content.posts['posts/p1'], [me, 'a'], reason: 'b is out');
      expect(sets.friendsOf[me], {'a'}, reason: 'n is still to come');

      content.failAdds = false;
      await build().reconcile({'a', 'n'});
      expect(content.posts['posts/p1'], [me, 'a', 'n']);
      expect(sets.friendsOf[me], {'a', 'n'});
    });

    test('offline shows an empty list: nobody is taken out of anything',
        () async {
      sets.friendsOf[me] = {'a', 'b'};
      offline = true;
      await build().reconcile(const {});
      expect(content.writes, 0);
      expect(sets.friendsOf[me], {'a', 'b'});
    });

    test('a stale list on screen is checked with the server before acting',
        () async {
      sets.friendsOf[me] = {'a', 'b'};
      await build().reconcile({'a'});
      expect(serverReads, 1);
      expect(content.reads, 0);
      expect(content.writes, 0);
    });

    test('a widen the rules refused is not saved as done: tried again next launch',
        () async {
      // Audit before build 122, #7.
      sets.friendsOf[me] = {'a', 'b'};
      server = {'a', 'b', 'n'};
      content.refuseAdds = true;
      await build().reconcile({'a', 'b', 'n'});
      expect(sets.friendsOf[me], {'a', 'b'}, reason: 'n is still to come');

      content.refuseAdds = false;
      await build().reconcile({'a', 'b', 'n'});
      expect(content.posts['posts/p1'], [me, 'a', 'b', 'n']);
      expect(sets.friendsOf[me], {'a', 'b', 'n'});
    });

    test('stored per account: one account never acts on another\'s list',
        () async {
      sets.friendsOf['somebody_else'] = {'a', 'b'};
      await build().reconcile({'a', 'b'});
      expect(serverReads, 1, reason: 'nothing stored for me: a first run');
      expect(sets.friendsOf[me], {'a', 'b'});
      expect(sets.friendsOf['somebody_else'], {'a', 'b'});
      expect(PrefsFriendSetStore.friendsKey('u1'),
          isNot(PrefsFriendSetStore.friendsKey('u2')));
    });
  });

  /// Audit before build 122. A phone with nothing stored — a new one, a
  /// reinstall — knew nobody who had left, so the two proofs below failed:
  /// the list on the phone cannot name them. The server now can
  /// (`endedFriendships`, written by a function when a friendship is
  /// deleted), and the phone acts on that before anything else.
  group('ended friendships: the server remembers who left', () {
    late _Content content;
    late _MemoryFriendSets sets;
    late _MemoryHandled handled;
    late _Ended ended;
    late Set<String> server;
    late int serverReads;

    AudienceReconciler build([String uid = me]) {
      final pruner = ContentPruner(
        uid: uid,
        audiences: content,
        pending: _MemoryPending(),
      );
      Future<Set<String>> confirmed() async {
        serverReads++;
        return {...server};
      }

      return AudienceReconciler(
        uid: uid,
        store: sets,
        confirmed: confirmed,
        widener: AudienceWidener(
          uid: uid,
          audiences: content,
          blocked: () async => const {},
          former: () => sets.former(uid),
        ),
        pruner: pruner,
        ended: EndedFriendships(
          uid: uid,
          source: ended,
          handled: handled,
          friendSets: sets,
          confirmed: confirmed,
          pruner: pruner,
        ),
      );
    }

    setUp(() {
      content = _Content(
        posts: {'posts/p1': [me, 'a']},
        comments: {'posts/x/comments/c': ('posts/x', [me, 'a'])},
        others: {'posts/x': [me, 'a']},
      );
      sets = _MemoryFriendSets();
      handled = _MemoryHandled();
      ended = _Ended();
      server = {'a'};
      serverReads = 0;
    });

    test('audit 122: first run, a comment pruned of an ex-friend does not follow its post back to them', () async {
      // I unfriended 'ex' on another phone, long ago: out of my comment,
      // still in a's post. Nothing is stored on this phone — but the
      // server has the record.
      content.others['posts/x'] = [me, 'a', 'ex'];
      ended.records = {'ex': 1000};
      await build().reconcile({'a'});
      expect(content.comments['posts/x/comments/c']!.$2, [me, 'a']);
      expect(sets.formerOf[me], {'ex'});
    });

    test('audit 122: first run, somebody who unfriended me before leaves my comments too', () async {
      content.others['posts/x'] = [me, 'a', 'gone'];
      content.comments['posts/x/comments/c'] = ('posts/x', [me, 'a', 'gone']);
      ended.records = {'gone': 1000};
      await build().reconcile({'a'});
      expect(content.comments['posts/x/comments/c']!.$2, [me, 'a']);
    });

    test('a phone whose list is already right still acts on a record', () async {
      // Nothing to reconcile — the saved list equals the list on screen —
      // and the comment still carries somebody who left.
      sets.friendsOf[me] = {'a'};
      content.comments['posts/x/comments/c'] = ('posts/x', [me, 'a', 'gone']);
      content.posts['posts/p1'] = [me, 'a', 'gone'];
      ended.records = {'gone': 1000};
      await build().reconcile({'a'});
      expect(content.comments['posts/x/comments/c']!.$2, [me, 'a']);
      expect(content.posts['posts/p1'], [me, 'a']);
    });

    test('handled once: the next launch costs the one query and nothing else',
        () async {
      sets.friendsOf[me] = {'a'};
      ended.records = {'gone': 1000};
      final r = build();
      await r.reconcile({'a'});
      expect(handled.of[me], {'gone': 1000});

      final reads = content.reads;
      final writes = content.writes;
      final asked = serverReads;
      await r.reconcile({'a'});
      await build().reconcile({'a'});
      expect(ended.reads, 3);
      expect(content.reads, reads, reason: 'no post or comment re-read');
      expect(content.writes, writes);
      expect(serverReads, asked, reason: 'not even the friend list');
    });

    test('no records at all: one query, and nothing stored is even opened',
        () async {
      sets.friendsOf[me] = {'a'};
      await build().reconcile({'a'});
      expect(ended.reads, 1);
      expect(handled.reads, 0);
      expect(content.reads, 0);
      expect(serverReads, 0);
    });

    test('friends again while the record lingers: a friend is never pruned',
        () async {
      sets.friendsOf[me] = {'a'};
      ended.records = {'a': 1000};
      await build().reconcile({'a'});
      expect(content.writes, 0);
      expect(content.posts['posts/p1'], [me, 'a']);
      expect(sets.formerOf[me] ?? const <String>{}, isEmpty);
      expect(handled.of[me] ?? const <String, int>{}, isEmpty,
          reason: 'not handled: if it ends again that record is acted on');
    });

    test('ended a second time: the new record is acted on', () async {
      sets.friendsOf[me] = {'a'};
      handled.of[me] = {'b': 1000};
      content.posts['posts/p1'] = [me, 'a', 'b'];
      ended.records = {'b': 2000};
      await build().reconcile({'a'});
      expect(content.posts['posts/p1'], [me, 'a']);
      expect(handled.of[me], {'b': 2000});
    });

    test('a prune that failed is not marked handled, and is tried again',
        () async {
      sets.friendsOf[me] = {'a'};
      content.posts['posts/p1'] = [me, 'a', 'gone'];
      ended.records = {'gone': 1000};
      content.failRemovals = true;
      await build().reconcile({'a'});
      expect(handled.of[me] ?? const <String, int>{}, isEmpty);
      expect(sets.formerOf[me], {'gone'},
          reason: 'already somebody no comment may follow a post back to');

      content.failRemovals = false;
      await build().reconcile({'a'});
      expect(content.posts['posts/p1'], [me, 'a']);
      expect(handled.of[me], {'gone': 1000});
    });

    test('before the function and its rule are deployed: refused, and nothing happens',
        () async {
      sets.friendsOf[me] = {'a', 'b'};
      server = {'a'};
      content.posts['posts/p1'] = [me, 'a', 'b'];
      ended.refused = true;
      await build().reconcile({'a'});
      // The reconcile it runs beside is untouched by the refusal.
      expect(content.posts['posts/p1'], [me, 'a']);
      expect(sets.friendsOf[me], {'a'});
    });

    test('per account: what one account handled says nothing for another',
        () async {
      handled.of['somebody_else'] = {'gone': 1000};
      sets.friendsOf[me] = {'a'};
      content.posts['posts/p1'] = [me, 'a', 'gone'];
      ended.records = {'gone': 1000};
      await build().reconcile({'a'});
      expect(content.posts['posts/p1'], [me, 'a']);
      expect(PrefsEndedHandledStore.keyFor('u1'),
          isNot(PrefsEndedHandledStore.keyFor('u2')));
    });

    test('the query the rules can prove, and only records under the pair\'s own id',
        () async {
      final db = FakeFirebaseFirestore();
      await db.doc('endedFriendships/${Friendship.pairId(me, 'gone')}').set({
        'users': [me, 'gone']..sort(),
        'endedAt': Timestamp.fromMillisecondsSinceEpoch(1000),
      });
      // Somebody else's, and one under a made-up id.
      await db.doc('endedFriendships/${Friendship.pairId('a', 'b')}').set({
        'users': ['a', 'b'],
        'endedAt': Timestamp.fromMillisecondsSinceEpoch(1),
      });
      await db.doc('endedFriendships/whatever').set({
        'users': [me, 'x']..sort(),
        'endedAt': Timestamp.fromMillisecondsSinceEpoch(1),
      });
      expect(
        await FirestoreEndedFriendships(db: db, uid: me).ended(),
        {'gone': 1000},
      );
    });
  });

  group('the one who was unfriended prunes too — against Firestore', () {
    const them = 'them';
    const friend = 'friend';
    late FakeFirebaseFirestore db;
    late _MemoryFriendSets sets;
    late FriendsRepository repo;

    setUp(() async {
      db = FakeFirebaseFirestore();
      sets = _MemoryFriendSets();
      repo = FriendsRepository(
        db: db,
        uid: me,
        friendSets: sets,
        pruner: ContentPruner(
          uid: me,
          audiences: FirestoreAudiences(db: db, uid: me),
          pending: _MemoryPending(),
        ),
      );
      // "them" has ALREADY unfriended me: the friendship is gone.
      await db.doc('friendships/${Friendship.pairId(me, friend)}').set({
        'users': [me, friend]..sort(),
        'status': 'accepted',
        'requestedBy': me,
      });
      await db.doc('posts/mine').set({
        'authorUid': me,
        'audience': [me, them, friend],
        'createdAt': Timestamp.fromMillisecondsSinceEpoch(1000),
      });
      await db.doc('posts/friends').set({
        'authorUid': friend,
        'audience': [friend, me, them],
        'createdAt': Timestamp.fromMillisecondsSinceEpoch(2000),
      });
      await db.doc('posts/friends/comments/c').set({
        'authorUid': me,
        'audience': [friend, me, them],
        'text': 'hi',
      });
    });
    tearDown(() => repo.dispose());

    test('my next launch takes them out of my post and my comment', () async {
      sets.friendsOf[me] = {them, friend};
      await repo.reconciler.reconcile({friend});

      expect((await db.doc('posts/mine').get()).data()?['audience'], [me, friend]);
      expect(
        (await db.doc('posts/friends/comments/c').get()).data()?['audience'],
        [friend, me],
      );
      // Somebody else's post is theirs to prune, not mine.
      expect(
        (await db.doc('posts/friends').get()).data()?['audience'],
        [friend, me, them],
      );
      expect(sets.friendsOf[me], {friend});
    });

    test('a pending request is not a friend', () async {
      await db.doc('friendships/${Friendship.pairId(me, 'asker')}').set({
        'users': [me, 'asker']..sort(),
        'status': 'pending',
        'requestedBy': 'asker',
      });
      expect(await repo.confirmedFriendUids(), {friend});
    });
  });

  group('the friend list repairs itself 19 pairs at a time', () {
    late FakeFirebaseFirestore db;
    List<Friendship> accepted(int n) => [
          for (var i = 0; i < n; i++)
            Friendship(
              id: Friendship.pairId(me, 'f$i'),
              users: [me, 'f$i']..sort(),
              requestedBy: me,
              status: FriendshipStatus.accepted,
              profiles: const {},
            ),
        ];

    setUp(() => db = FakeFirebaseFirestore());

    test('45 missing pairs go in three writes, each under the rules\' limit',
        () async {
      var commits = 0;
      await reconcileFriendMirror(db, me, accepted(45), commit: (b) {
        commits++;
        return b.commit();
      });
      expect(kMirrorPairsPerBatch, lessThan(20));
      expect(commits, 3);
      expect((await db.collection('publicProfiles/$me/friends').get()).size, 45);
      expect((await db.doc('publicProfiles/f44/friends/$me').get()).exists, isTrue);
    });

    test('one write failing does not stop the others, and a rerun finishes',
        () async {
      var commits = 0;
      await expectLater(
        reconcileFriendMirror(db, me, accepted(45), commit: (b) {
          if (commits++ == 0) throw StateError('refused');
          return b.commit();
        }),
        throwsA(isA<StateError>()),
      );
      expect(commits, 3);
      expect((await db.collection('publicProfiles/$me/friends').get()).size, 26);

      // Idempotent: the rerun writes only what is still missing.
      commits = 0;
      await reconcileFriendMirror(db, me, accepted(45), commit: (b) {
        commits++;
        return b.commit();
      });
      expect(commits, 1);
      expect((await db.collection('publicProfiles/$me/friends').get()).size, 45);
    });
  });

  group('two people who ask each other', () {
    const them = 'them';
    late FakeFirebaseFirestore db;
    final pair = Friendship.pairId(me, them);

    Friendship f({required String by, bool accepted = false}) => Friendship(
          id: pair,
          users: [me, them]..sort(),
          requestedBy: by,
          status:
              accepted ? FriendshipStatus.accepted : FriendshipStatus.pending,
          profiles: const {},
        );

    setUp(() async {
      db = FakeFirebaseFirestore();
      await db.doc('users/$me/meta/profile').set({'username': 'me'});
    });

    test('what is said about the pair that was already there', () {
      expect(
        requestOutcome(myUid: me, handle: 'cass', existing: f(by: me)),
        isNull,
        reason: 'my own request, standing: that is "sent"',
      );
      expect(
        requestOutcome(myUid: me, handle: '', existing: f(by: them, accepted: true))
            ?.message,
        "You're already friends.",
      );
      expect(
        requestOutcome(myUid: me, handle: 'cass', existing: f(by: me, accepted: true))
            ?.message,
        "You're already friends with @cass.",
      );
      expect(
        requestOutcome(myUid: me, handle: 'cass', existing: f(by: them))?.message,
        'There’s already a pending request with @cass.',
      );
    });

    test('asking somebody I have already asked is not an error', () async {
      await db.doc('friendships/$pair').set({
        'users': [me, them]..sort(),
        'status': 'pending',
        'requestedBy': me,
      });
      final repo = FriendsRepository(db: db, uid: me, pruner: _NoPrune());
      addTearDown(repo.dispose);
      await repo.sendRequestTo(them, handle: 'them');
      expect((await db.collection('notifications/$them/items').get()).docs, isEmpty,
          reason: 'nothing is written twice');
    });

    /// The race itself: nothing there when I looked, and by the time my
    /// write arrives the rules refuse it because [landed] is.
    Future<Object?> raceWith(Map<String, dynamic>? landed) async {
      final repo = FriendsRepository(
        db: db,
        uid: me,
        pruner: _NoPrune(),
        notifier: _RefusedAfter(() async {
          if (landed != null) await db.doc('friendships/$pair').set(landed);
        }),
      );
      addTearDown(repo.dispose);
      try {
        await repo.sendRequestTo(them, handle: 'them');
        return null;
      } catch (e) {
        return e;
      }
    }

    test('they accepted in that moment: "You\'re already friends"', () async {
      final e = await raceWith({
        'users': [me, them]..sort(),
        'status': 'accepted',
        'requestedBy': me,
      });
      expect((e as FriendException).message, "You're already friends with @them.");
    });

    test('mine landed after all (a retry): sent, and no error', () async {
      expect(
        await raceWith({
          'users': [me, them]..sort(),
          'status': 'pending',
          'requestedBy': me,
        }),
        isNull,
      );
    });

    test('theirs landed first: told there is a request, not "No one found"',
        () async {
      final e = await raceWith({
        'users': [me, them]..sort(),
        'status': 'pending',
        'requestedBy': them,
      });
      expect((e as FriendException).message,
          'There’s already a pending request with @them.');
    });

    test('refused with nothing there is a block, in the same words as ever',
        () async {
      final e = await raceWith(null);
      expect((e as FriendException).message, 'No one found with the handle @them.');
    });
  });
}

/// A notice writer whose batch the rules then refuse: [before] runs first,
/// standing in for whatever landed between the look and the write.
class _RefusedAfter implements NotificationsWriter {
  _RefusedAfter(this.before);
  final Future<void> Function() before;

  @override
  void add(
    WriteBatch batch, {
    required String recipientUid,
    required NotificationType type,
    required String actorHandle,
    String? postId,
    String? commentId,
    String? taskName,
    int? hours,
    String? id,
  }) {
    unawaited(before());
    throw FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
  }
}

class _MemoryFriendSets implements FriendSetStore {
  final Map<String, Set<String>> friendsOf = {};
  final Map<String, Set<String>> formerOf = {};

  @override
  Future<Set<String>?> friends(String uid) async =>
      friendsOf[uid] == null ? null : {...friendsOf[uid]!};
  @override
  Future<void> saveFriends(String uid, Set<String> friends) async =>
      friendsOf[uid] = {...friends};
  @override
  Future<Set<String>> former(String uid) async => {...?formerOf[uid]};
  @override
  Future<void> saveFormer(String uid, Set<String> former) async =>
      formerOf[uid] = {...former};
}

class _MemoryHandled implements EndedHandledStore {
  final Map<String, Map<String, int>> of = {};
  int reads = 0;

  @override
  Future<Map<String, int>> handled(String uid) async {
    reads++;
    return {...?of[uid]};
  }

  @override
  Future<void> saveHandled(String uid, Map<String, int> handled) async =>
      of[uid] = {...handled};
}

/// The server's records, as this account may read them.
class _Ended implements EndedFriendshipsSource {
  Map<String, int> records = {};
  bool refused = false;
  int reads = 0;

  @override
  Future<Map<String, int>> ended() async {
    reads++;
    if (refused) {
      throw FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
    }
    return {...records};
  }
}

class _MemoryPending implements PendingPrunes {
  final List<String> uids = [];
  @override
  Future<List<String>> read() async => [...uids];
  @override
  Future<void> add(String uid) async {
    if (!uids.contains(uid)) uids.add(uid);
  }

  @override
  Future<void> remove(String uid) async => uids.remove(uid);
}

/// Everything of mine with an audience, in memory, counting what it costs.
class _Content implements WidenableAudiences, PrunableAudiences {
  _Content({required this.posts, required this.comments, required this.others});

  final Map<String, List<String>> posts;
  final Map<String, (String postPath, List<String> audience)> comments;
  final Map<String, List<String>> others;

  int reads = 0;
  int writes = 0;
  bool failRemovals = false;
  bool failAdds = false;
  bool refuseAdds = false;
  final List<String> removals = [];

  @override
  Future<List<OwnPost>> myPosts() async {
    reads++;
    return [
      for (final e in posts.entries) OwnPost(path: e.key, audience: [...e.value]),
    ];
  }

  @override
  Future<List<OwnComment>> myComments() async {
    reads++;
    return [
      for (final e in comments.entries)
        OwnComment(path: e.key, postPath: e.value.$1, audience: [...e.value.$2]),
    ];
  }

  @override
  Future<List<String>?> audienceOf(String postPath) async {
    reads++;
    return posts[postPath] ?? others[postPath];
  }

  @override
  Future<void> addToPosts(List<(String, List<String>)> updates) async {
    if (failAdds) throw StateError('dropped');
    if (refuseAdds) {
      throw FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
    }
    writes++;
    for (final (path, add) in updates) {
      for (final u in add) {
        if (!posts[path]!.contains(u)) posts[path]!.add(u);
      }
    }
  }

  @override
  Future<void> setComments(List<(String, List<String>)> updates) async {
    writes++;
    for (final (path, audience) in updates) {
      comments[path] = (comments[path]!.$1, [...audience]);
    }
  }

  @override
  Future<List<String>> mine() async {
    reads++;
    return [...posts.keys, ...comments.keys];
  }

  @override
  Future<void> removeFrom(List<String> paths, String targetUid) async {
    if (failRemovals) throw StateError('dropped');
    writes++;
    removals.add(targetUid);
    for (final path in paths) {
      posts[path]?.remove(targetUid);
      comments[path]?.$2.remove(targetUid);
    }
  }
}

class _NoPrune implements ContentPruner {
  @override
  dynamic noSuchMethod(Invocation i) => Future<void>.value();
}
