import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/features/feed/models/comment.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/feed/widgets/comments_sheet.dart';
import 'package:sondr/features/feed/widgets/post_chrome.dart';
import 'package:sondr/shared/sondr_error.dart';

/// Two writes the app sent only for the rules to refuse, from the audit of
/// build 117: a like (or an unlike) on a post I have been taken out of
/// (test/rules proves the refusal; the audit's T8), and a reply under a
/// comment that is no longer there.
///
/// The fake Firestore evaluates no rules, so what these pin down is that
/// NOTHING IS SENT — the database is read back and is as it was.
const me = 'me';

/// Refuses every like the way the rules do, and counts the attempts.
class _Refusing extends PostsRepository {
  _Refusing({required super.db}) : super(uid: me);

  int attempts = 0;

  @override
  Future<void> setLike(
    String postId,
    bool liked, {
    String? authorUid,
    List<String>? audience,
  }) async {
    attempts++;
    throw FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
  }
}

SessionPost _post({required List<String>? audience}) => SessionPost(
  id: 'p',
  authorUid: 'author',
  author: const PostAuthor(username: 'author', displayName: ''),
  createdAt: DateTime(2026, 10, 1, 9),
  caption: null,
  taskName: 'Spanish',
  sessionSeconds: 1800,
  audience: audience,
);

void main() {
  late FakeFirebaseFirestore db;

  setUp(() async {
    db = FakeFirebaseFirestore();
    await db.doc('users/$me/meta/profile').set({'username': 'me'});
    await db.doc('friendships/author__me').set({
      'users': ['author', me],
      'status': 'accepted',
      'requestedBy': me,
    });
  });

  group('a like on a post I am no longer in', () {
    /// The post as it stands once its author has pruned me, with the like I
    /// left on it before.
    Future<void> seedPruned() async {
      await db.doc('posts/p').set({
        'authorUid': 'author',
        'audience': ['author'],
        'likeCount': 1,
        'commentCount': 0,
      });
      await db.doc('posts/p/likes/$me').set({'at': 1});
      await db.doc('users/$me/likes/p').set({'createdAt': 1});
    }

    Future<void> expectUntouched() async {
      expect((await db.doc('posts/p').get()).data()?['likeCount'], 1);
      expect((await db.doc('posts/p/likes/$me').get()).exists, isTrue);
      expect((await db.doc('users/$me/likes/p').get()).exists, isTrue);
      expect((await db.collection('notifications/author/items').get()).docs, isEmpty);
    }

    test('the post reads its audience, and knows who it still reaches', () async {
      await seedPruned();
      final post = Post.fromMap('p', (await db.doc('posts/p').get()).data()!);
      expect(post.audience, ['author']);
      expect(post.reaches('author'), isTrue);
      expect(post.reaches(me), isFalse);
      // A copy with no audience to read is not a reason to refuse.
      expect(_post(audience: null).reaches(me), isTrue);
    });

    test('the repository sends neither the unlike nor a like', () async {
      await seedPruned();
      final repo = PostsRepository(db: db, uid: me);
      await repo.setLike('p', false, authorUid: 'author', audience: const ['author']);
      await expectUntouched();
      await repo.setLike('p', true, authorUid: 'author', audience: const ['author']);
      await expectUntouched();
    });

    Future<void> pump(WidgetTester tester, PostsRepository repo, Post post) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUidProvider.overrideWithValue(me),
            postsRepositoryProvider.overrideWithValue(repo),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(body: Center(child: PostInteractions(post: post))),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    double opacityOf(WidgetTester tester, String word) {
      final dim = find.ancestor(of: find.text(word), matching: find.byType(Opacity));
      return dim.evaluate().isEmpty ? 1 : tester.widget<Opacity>(dim.first).opacity;
    }

    testWidgets('"Liked" is dimmed and a tap on it writes nothing', (tester) async {
      await seedPruned();
      await pump(tester, PostsRepository(db: db, uid: me), _post(audience: const ['author']));
      // What was true is still said; it is only not something to tap.
      expect(find.text('Liked'), findsOneWidget);
      expect(opacityOf(tester, 'Liked'), 0.4, reason: 'dimmed by opacity, as DESIGN.md has it');
      expect(opacityOf(tester, 'Comments'), 1);

      await tester.tap(find.text('Liked'));
      await tester.pumpAndSettle();
      await expectUntouched();
      expect(find.text('Liked'), findsOneWidget);
      expect(find.byType(SondrError), findsNothing);
    });

    testWidgets('control: in the audience, Like likes and Liked unlikes', (tester) async {
      await db.doc('posts/p').set({
        'authorUid': 'author',
        'audience': ['author', me],
        'likeCount': 0,
        'commentCount': 0,
      });
      await pump(tester, PostsRepository(db: db, uid: me), _post(audience: const ['author', me]));
      expect(opacityOf(tester, 'Like'), 1);

      await tester.tap(find.text('Like'));
      await tester.pumpAndSettle();
      expect((await db.doc('posts/p').get()).data()?['likeCount'], 1);
      expect((await db.doc('posts/p/likes/$me').get()).exists, isTrue);
      expect((await db.doc('users/$me/likes/p').get()).exists, isTrue);
      expect(
        (await db.collection('notifications/author/items').get()).docs.single.data()['type'],
        'like',
      );
      expect(find.text('Liked'), findsOneWidget);

      await tester.tap(find.text('Liked'));
      await tester.pumpAndSettle();
      expect((await db.doc('posts/p').get()).data()?['likeCount'], 0);
      expect((await db.doc('posts/p/likes/$me').get()).exists, isFalse);
      expect(find.text('Like'), findsOneWidget);
    });

    testWidgets('a copy with no audience still likes (a post from a mock)', (tester) async {
      await db.doc('posts/p').set({'authorUid': 'author', 'likeCount': 0});
      await pump(tester, PostsRepository(db: db, uid: me), _post(audience: null));
      await tester.tap(find.text('Like'));
      await tester.pumpAndSettle();
      expect((await db.doc('posts/p').get()).data()?['likeCount'], 1);
    });

    testWidgets('a stale copy costs one refused write, never a second', (tester) async {
      // The copy on screen still names me; the post itself no longer does.
      final repo = _Refusing(db: db);
      await pump(tester, repo, _post(audience: const ['author', me]));
      await tester.tap(find.text('Like'));
      await tester.pumpAndSettle();
      expect(repo.attempts, 1);
      expect(opacityOf(tester, 'Like'), 0.4);
      // Not a failure to retry, so no "Couldn't update like."
      expect(find.byType(SondrError), findsNothing);

      await tester.tap(find.text('Like'));
      await tester.pumpAndSettle();
      expect(repo.attempts, 1);
    });
  });

  group('a reply under a comment that is gone', () {
    // "r1" answered "gone", which has since been deleted. It is still on
    // screen — a reply outlives its parent as a top-level row — with Reply
    // under it, and a reply to a reply names the same parent.
    final orphan = Comment(
      id: 'r1',
      authorUid: 'author',
      author: const PostAuthor(username: 'author', displayName: ''),
      text: 'still here',
      createdAt: DateTime(2026, 10, 1, 10),
      parentId: 'gone',
    );

    setUp(() async {
      await db.doc('posts/p').set({
        'authorUid': 'author',
        'audience': ['author', me],
        'commentCount': 1,
      });
      await db.doc('posts/p/comments/r1').set({
        'authorUid': 'author',
        'audience': ['author', me],
        'text': 'still here',
        'parentId': 'gone',
      });
    });

    Future<void> expectNothingSent() async {
      expect((await db.collection('posts/p/comments').get()).docs.map((d) => d.id), ['r1']);
      expect((await db.doc('posts/p').get()).data()?['commentCount'], 1);
      expect((await db.collection('notifications/author/items').get()).docs, isEmpty);
    }

    test('the repository says so, and writes nothing', () async {
      final repo = PostsRepository(db: db, uid: me);
      await expectLater(
        repo.addComment('p', 'me too', parentId: 'gone'),
        throwsA(isA<CommentGone>()),
      );
      await expectNothingSent();
    });

    test('control: a reply under a comment that is there posts', () async {
      await db.doc('posts/p/comments/top').set({
        'authorUid': 'author',
        'audience': ['author', me],
        'text': 'hi',
      });
      await PostsRepository(db: db, uid: me).addComment('p', 'me too', parentId: 'top');
      expect((await db.collection('posts/p/comments').get()).docs, hasLength(3));
      expect((await db.doc('posts/p').get()).data()?['commentCount'], 2);
    });

    testWidgets('the sheet says "This comment was deleted." and sends nothing', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUidProvider.overrideWithValue(me),
            postsRepositoryProvider.overrideWithValue(PostsRepository(db: db, uid: me)),
            postCommentsProvider.overrideWith((ref, id) => AsyncValue.data([orphan])),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const Scaffold(body: CommentsSheet(postId: 'p')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Reply'));
      await tester.pumpAndSettle();
      // The reply composer is the second field, beneath the row.
      await tester.enterText(find.byType(TextField).last, 'me too');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Post').hitTestable());
      await tester.pumpAndSettle();

      expect(find.text('This comment was deleted.'), findsOneWidget);
      expect(find.text('Couldn’t post comment.'), findsNothing);
      await expectNothingSent();
    });
  });
}
