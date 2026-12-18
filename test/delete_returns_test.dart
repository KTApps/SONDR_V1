import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/features/feed/feed_days.dart';
import 'package:sondr/features/feed/feed_screen.dart';
import 'package:sondr/features/feed/firebase_share_backend.dart';
import 'package:sondr/features/feed/milestone_hints.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/feed/share_progress.dart';
import 'package:sondr/features/feed/single_post_screen.dart';
import 'package:sondr/features/feed/widgets/day_card.dart';
import 'package:sondr/features/feed/widgets/deletable_post_card.dart';
import 'package:sondr/features/feed/widgets/milestone_card.dart';
import 'package:sondr/shared/blur_sheet.dart';
import 'package:sondr/shared/cached_photo.dart';
import 'package:sondr/shared/hold_to_delete.dart';

import 'tiny_png.dart';

/// Deleting a post puts you back where you were.
///
/// The order is the real one: Firestore takes the post off the feed the
/// moment the delete is written, and only then does the server answer. So
/// the card that asked is gone before its delete has finished, and whatever
/// follows must not need it.
void main() {
  final now = DateTime(2026, 12, 15, 12);
  const me = PostAuthor(username: 'me', displayName: 'Me');

  PostPhoto photo(String id) => PostPhoto(url: 'https://x/$id.jpg', storagePath: id);

  SessionPost shot(String id, {int hoursAgo = 1}) => SessionPost(
    id: id,
    authorUid: 'me',
    author: me,
    createdAt: now.subtract(Duration(hours: hoursAgo)),
    caption: null,
    photos: [photo(id)],
    taskName: 'Golf',
    sessionSeconds: 1800,
    bandSeconds: 1800,
  );

  MilestonePost milestone(String id) => MilestonePost(
    id: id,
    authorUid: 'me',
    author: me,
    createdAt: now.subtract(const Duration(days: 2)),
    caption: null,
    photos: [photo('a'), photo('b')],
    taskName: 'Golf',
    milestoneHours: 20,
    totalHours: 20,
  );

  late _Repo repo;

  setUp(() {
    repo = _Repo();
    final before = photoImageProviderFactory;
    photoImageProviderFactory = (_) => MemoryImage(tinyPng);
    addTearDown(() => photoImageProviderFactory = before);
  });

  /// [page] opened from a page under it, so a pop too many shows.
  Future<void> open(WidgetTester tester, List<Post> posts, {Widget page = const FeedScreen()}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUidProvider.overrideWithValue('me'),
          feedNowProvider.overrideWithValue(() => now),
          feedProvider.overrideWith((ref) => AsyncValue.data(ref.watch(_feed))),
          moreMilestonesProvider.overrideWithValue(false),
          myLikedPostsProvider.overrideWith((ref) => Stream.value(const <String>{})),
          postsRepositoryProvider.overrideWithValue(repo),
          shareJobRunnerProvider.overrideWithValue(null),
          milestoneHintsProvider.overrideWithValue(
            MemoryMilestoneHints(const MilestoneHintState(tapped: true)),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page)),
                  child: const Text('under'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(tester.element(find.text('under')));
    repo.feed = container.read(_feed.notifier)..set(posts);
    // Made here, not in setUp: it has to belong to the test's own clock.
    repo.gate = Completer<void>();
    await tester.tap(find.text('under'));
    await tester.pumpAndSettle();
  }

  Future<void> hold(WidgetTester tester, Finder card) async {
    await tester.longPress(card);
    await tester.pumpAndSettle();
  }

  Finder card(String id) => find.byWidgetPredicate((w) => w is DeletablePostCard && w.post.id == id);
  final question = find.text('Delete this post?');

  Future<void> tapDelete(WidgetTester tester) async {
    await tester.tap(find.text('Delete'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// The server's answer, and the sheet's 160ms out.
  Future<void> answer(WidgetTester tester, {Object? error}) async {
    error == null ? repo.gate.complete() : repo.gate.completeError(error);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> expectBackOnPosts(WidgetTester tester) async {
    expect(find.byType(BlurSheet), findsNothing);
    expect(find.byType(FeedScreen), findsOneWidget);
    expect(find.text(kPostDeletedText), findsOneWidget);
    expect(tester.takeException(), isNull);
    // "Post deleted" goes by itself.
    await tester.pumpAndSettle(const Duration(seconds: 3));
    expect(find.text(kPostDeletedText), findsNothing);
  }

  group('on Posts', () {
    testWidgets('a day of one photo: the post goes, the question closes, "Post deleted"', (tester) async {
      await open(tester, [shot('p1')]);
      await hold(tester, card('p1'));
      expect(question, findsOneWidget);
      await tapDelete(tester);
      expect(card('p1'), findsNothing, reason: 'off the feed before the server has answered');
      await answer(tester);
      expect(repo.deleted, ['p1']);
      await expectBackOnPosts(tester);
    });

    testWidgets('one page of a day of several: that page goes, the others stay', (tester) async {
      await open(tester, [shot('p1'), shot('p2', hoursAgo: 2), shot('p3', hoursAgo: 3)]);
      await hold(tester, card('p1'));
      await tapDelete(tester);
      await answer(tester);
      expect(card('p1'), findsNothing);
      expect(card('p2'), findsOneWidget);
      expect(find.byKey(kDayPagerKey), findsOneWidget);
      await expectBackOnPosts(tester);
    });

    testWidgets('a milestone, held on its cover: the post goes and the question closes', (tester) async {
      await open(tester, [milestone('m1')]);
      await hold(tester, card('m1'));
      expect(question, findsOneWidget);
      await tapDelete(tester);
      expect(card('m1'), findsNothing);
      await answer(tester);
      expect(repo.deleted, ['m1']);
      await expectBackOnPosts(tester);
    });

    testWidgets('refused by the server: the post comes back, the question stays and says so; then it works', (
      tester,
    ) async {
      await open(tester, [shot('p1')]);
      await hold(tester, card('p1'));
      await tapDelete(tester);
      await answer(tester, error: FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'));
      repo.feed.set([shot('p1')]);
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);
      expect(find.text(kDeleteFailed), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
      expect(find.text(kPostDeletedText), findsNothing);
      expect(tester.takeException(), isNull);

      repo.gate = Completer<void>();
      await tapDelete(tester);
      await answer(tester);
      await expectBackOnPosts(tester);
    });

    testWidgets('the card is rebuilt under the question — another photo lands — and Delete still works', (
      tester,
    ) async {
      await open(tester, [shot('p1')]);
      await hold(tester, card('p1'));
      repo.feed.set([shot('p0', hoursAgo: 0), shot('p1')]);
      await tester.pumpAndSettle();
      await tapDelete(tester);
      await answer(tester);
      expect(repo.deleted, ['p1']);
      expect(card('p0'), findsOneWidget);
      await expectBackOnPosts(tester);
    });

    testWidgets('Delete tapped twice deletes once, and leaves Posts where it is', (tester) async {
      await open(tester, [shot('p1')]);
      await hold(tester, card('p1'));
      await tapDelete(tester);
      // The answer says so while it is busy, and is still there to tap.
      await tester.tap(find.text(kDeleting));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await answer(tester);
      expect(repo.deleted, ['p1']);
      await expectBackOnPosts(tester);
    });

    testWidgets('Back while it deletes, answered as the question fades: Posts is not closed too', (tester) async {
      await open(tester, [shot('p1')]);
      await hold(tester, card('p1'));
      await tapDelete(tester);
      await tester.tap(find.text('Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(BlurSheet), findsOneWidget, reason: 'still on its way out');
      await answer(tester);
      await expectBackOnPosts(tester);
    });
  });

  group('a post on its own page', () {
    testWidgets('a photo post offers no delete there, so no page is left over a deleted post', (tester) async {
      await open(tester, const [], page: SinglePostScreen(post: shot('p1')));
      expect(find.byType(DeletablePostCard), findsNothing);
      await hold(tester, find.byType(SinglePostScreen));
      expect(find.byType(BlurSheet), findsNothing);
    });

    testWidgets("a milestone's photo page: the question closes; the post is still there, so its page is", (
      tester,
    ) async {
      await open(tester, const [], page: SinglePostScreen(post: milestone('m1')));
      final r = tester.getRect(find.byType(MilestoneCard));
      await tester.tapAt(Offset(r.left + r.width * 0.9, r.center.dy));
      await tester.pumpAndSettle();
      await tester.longPressAt(r.center);
      await tester.pumpAndSettle();
      expect(find.text(kHidePageTitle), findsOneWidget);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(repo.hidden, ['m1/0']);
      expect(repo.deleted, isEmpty);
      expect(find.byType(BlurSheet), findsNothing);
      expect(find.byType(SinglePostScreen), findsOneWidget);
    });
  });
}

class _Feed extends Notifier<List<Post>> {
  @override
  List<Post> build() => const [];
  void set(List<Post> posts) => state = posts;
}

final _feed = NotifierProvider<_Feed, List<Post>>(_Feed.new);

/// Off the feed at once, done when the server says: as Firestore does it.
class _Repo implements PostsRepository {
  late _Feed feed;
  late Completer<void> gate;
  final List<String> deleted = [];
  final List<String> hidden = [];

  @override
  Future<void> deletePost(Post post) async {
    feed.set([for (final p in feed.state) if (p.id != post.id) p]);
    await gate.future;
    deleted.add(post.id);
  }

  @override
  Future<void> hidePhotoPage(MilestonePost post, int index) async => hidden.add('${post.id}/$index');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
