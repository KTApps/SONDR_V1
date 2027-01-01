import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/core/utils/figma_scale.dart';
import 'package:sondr/features/feed/firebase_share_backend.dart' show sharingMilestonesProvider, sharingPhotosProvider;
import 'package:sondr/features/feed/milestone_hints.dart';
import 'package:sondr/features/feed/models/comment.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/feed/widgets/comments_sheet.dart';
import 'package:sondr/features/feed/widgets/milestone_card.dart';
import 'package:sondr/features/feed/widgets/session_card.dart';
import 'package:sondr/features/history/calendar_filter.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/delete_photo.dart';
import 'package:sondr/features/photos/milestone_edit.dart';
import 'package:sondr/features/photos/models/collage.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/photos/work_viewer.dart';
import 'package:sondr/features/photos/your_work.dart';
import 'package:sondr/features/photos/your_work_screen.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/shared/back_chevron.dart';
import 'package:sondr/shared/blur_sheet.dart';
import 'package:sondr/shared/cached_photo.dart';

import 'tiny_png.dart';

/// "Your work": the photos and milestones as one story.
void main() {
  // Golf crossed 20h on 1 October and has an hour in November; Piano has
  // half an hour in November; Chess is archived, with a photo in November.
  final golf = Task(id: 'golf', name: 'Golf', secondsByDay: const {'2026-10-01': 72000, '2026-11-02': 3600});
  final piano = Task(id: 'piano', name: 'Piano', secondsByDay: const {'2026-11-03': 1800});
  final chess = Task(id: 'chess', name: 'Chess', archived: true, secondsByDay: const {'2026-11-04': 600});
  final tasks = [golf, piano, chess];

  Photo photo(String task, DateTime at, {int? milestone, int? shared, String? postId}) => Photo(
    taskId: task,
    taskName: tasks.firstWhere((t) => t.id == task).name,
    dayKey: '${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}',
    timestamp: at.microsecondsSinceEpoch,
    sessionSeconds: 1800,
    photoUrl: 'https://x/$task-${at.millisecondsSinceEpoch}.jpg',
    storagePath: '',
    milestoneHours: milestone,
    cumulativeSeconds: 3600,
    sharedAt: shared,
    postId: postId,
  );

  // October: g1 before the milestone, g2 the crossing photo, g3 after it
  // (shared, linked). November: g4 (linked, but its post deleted), p1
  // (shared, unlinked), c1 (archived Chess, never shared).
  final g1 = photo('golf', DateTime(2026, 10, 1, 10));
  final g2 = photo('golf', DateTime(2026, 10, 1, 18), milestone: 20);
  final g3 = photo('golf', DateTime(2026, 10, 5, 9), shared: 1, postId: 'p3');
  final g4 = photo('golf', DateTime(2026, 11, 2, 9), shared: 1, postId: 'gone');
  final p1 = photo('piano', DateTime(2026, 11, 3, 9), shared: 1);
  final c1 = photo('chess', DateTime(2026, 11, 4, 9));
  final allPhotos = [c1, p1, g4, g3, g2, g1];

  final sharedCollage = Collage(
    taskId: 'golf',
    milestoneHours: 20,
    photoIds: [g1.id, g2.id],
    edited: false,
    postId: 'm1',
    coverUrl: 'https://x/m1/cover.jpg',
    thumbUrl: 'https://x/m1/thumb.jpg',
  );
  final p3 = SessionPost(
    id: 'p3', authorUid: 'me', author: const PostAuthor(username: 'me', displayName: 'Me'),
    createdAt: DateTime(2026, 10, 5, 9, 2), caption: 'Range day', likeCount: 7, commentCount: 3,
    photos: [PostPhoto(url: g3.photoUrl, storagePath: '')], taskName: 'Golf', sessionSeconds: 1800,
  );
  final m1 = MilestonePost(
    id: 'm1', authorUid: 'me', author: const PostAuthor(username: 'me', displayName: 'Me'),
    createdAt: DateTime(2026, 10, 1, 19), caption: null, likeCount: 4, commentCount: 2,
    photos: [PostPhoto(url: g1.photoUrl, storagePath: ''), PostPhoto(url: g2.photoUrl, storagePath: '')],
    taskName: 'Golf', milestoneHours: 20, totalHours: 20,
    coverUrl: 'https://x/m1/cover.jpg', thumbUrl: 'https://x/m1/thumb.jpg',
  );

  WorkData data({Collage? collage, Map<String, Post>? posts}) {
    final c = collage ?? sharedCollage;
    return WorkData(
      photos: allPhotos,
      milestones: workMilestones(tasks: tasks, allPhotos: allPhotos, collages: [c]),
      posts: posts ?? {'p3': p3, 'm1': m1},
    );
  }

  final comments = [
    Comment(id: 'c2', authorUid: 'bea', author: const PostAuthor(username: 'bea', displayName: ''), text: 'Lovely swing', createdAt: DateTime(2026, 10, 5, 12)),
    Comment(id: 'c1', authorUid: 'cass', author: const PostAuthor(username: 'cass', displayName: 'Cass'), text: 'Nice', createdAt: DateTime(2026, 10, 5, 10)),
  ];

  late _Deleter deleter;
  late List<String> haptics;

  setUp(() {
    deleter = _Deleter();
    final before = photoImageProviderFactory;
    photoImageProviderFactory = (_) => MemoryImage(tinyPng);
    addTearDown(() => photoImageProviderFactory = before);
  });

  Future<void> open(
    WidgetTester tester, {
    WorkData? with_,
    String? taskId,
    double textScale = 1.0,
    bool viaButton = false,
    Set<String> sharing = const {},
    ValueNotifier<Set<String>>? sharingPhotos,
    WorkData Function()? live,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    haptics = [];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final d = with_ ?? data();
    await tester.pumpWidget(
      ProviderScope(
        // A fresh scope each time: the data differs between opens.
        key: UniqueKey(),
        overrides: [
          currentUidProvider.overrideWithValue('me'),
          tasksProvider.overrideWith(() => _StubTasks(tasks)),
          workDataProvider.overrideWith((ref) async => live?.call() ?? d),
          workFilterProvider.overrideWith(() => _Chosen(taskId)),
          sharingMilestonesProvider.overrideWithValue(sharing),
          sharingPhotosProvider.overrideWith((ref) {
            final n = sharingPhotos;
            if (n == null) return const {};
            void changed() => ref.invalidateSelf();
            n.addListener(changed);
            ref.onDispose(() => n.removeListener(changed));
            return n.value;
          }),
          latestCommentsProvider.overrideWith((ref, id) async => id == 'p3' ? comments : const <Comment>[]),
          photoDeleterProvider.overrideWithValue(deleter),
          milestoneHintsProvider.overrideWithValue(MemoryMilestoneHints(const MilestoneHintState(tapped: true))),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: viaButton
              ? Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => const _Story()),
                        ),
                        child: const Text('work'),
                      ),
                    ),
                  ),
                )
              : const _Story(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (viaButton) {
      await tester.tap(find.text('work'));
      await tester.pumpAndSettle();
    }
  }

  Text controlText(WidgetTester tester) => tester.widget<Text>(
    find.descendant(of: find.byKey(kCalendarControlKey), matching: find.byType(Text)),
  );
  GreyscaleTokens tokens(WidgetTester tester) => GreyscaleTokens.of(tester.element(find.byType(Scaffold).first));
  Finder tile(Photo p) => find.byKey(ValueKey('work-photo-${p.id}'));
  Finder milestone() => find.byKey(const ValueKey('work-milestone-golf|20'));

  /// No figure for likes or comments anywhere on screen.
  void expectNoCounts(WidgetTester tester) {
    final counted = RegExp(r'\b\d+\s*(like|comment)', caseSensitive: false);
    for (final t in tester.widgetList<Text>(find.byType(Text))) {
      final s = t.data ?? t.textSpan?.toPlainText() ?? '';
      expect(counted.hasMatch(s), isFalse, reason: '"$s"');
    }
    expect(find.text('Like'), findsNothing);
  }

  group('what is on it, in what order', () {
    test('newest first by month; a milestone where it happened among the photos', () {
      final months = workMonths(photos: allPhotos, milestones: data().milestones, tasks: tasks);
      expect([for (final m in months) m.month], [DateTime(2026, 11), DateTime(2026, 10)]);
      String label(WorkItem i) => switch (i) {
        WorkPhotoItem(:final photo) => photo.id,
        WorkMilestoneItem(:final milestone) => 'milestone ${milestone.hours}',
        WorkFinishedItem(:final finished) => 'finished ${finished.taskId}',
      };
      expect(months[0].items.map(label), [c1.id, p1.id, g4.id]);
      // g3 is newer than the milestone (above it); g1 older (below). The
      // crossing photo is the milestone's moment: the milestone above it.
      expect(months[1].items.map(label), [g3.id, 'milestone 20', g2.id, g1.id]);
    });

    test('summaries: all tasks "<n> photos · <m> milestones", singulars, zero parts left out', () {
      final months = workMonths(photos: allPhotos, milestones: data().milestones, tasks: tasks);
      expect(months[0].summary, '3 photos');
      expect(months[1].summary, '3 photos · 1 milestone');
      final onlyMilestone = workMonths(photos: [g3], milestones: data().milestones, tasks: tasks);
      expect(onlyMilestone.last.summary, '1 photo · 1 milestone');
      expect(workMonths(photos: const [], milestones: data().milestones, tasks: tasks).single.summary, '1 milestone');
    });

    test('a task chosen: "<name> · <n> photos · <time>", its months only', () {
      final golfMonths = workMonths(photos: allPhotos, milestones: data().milestones, tasks: tasks, taskId: 'golf');
      expect(golfMonths.map((m) => m.summary), ['Golf · 1 photo · 1h', 'Golf · 3 photos · 20h']);
      final pianoMonths = workMonths(photos: allPhotos, milestones: data().milestones, tasks: tasks, taskId: 'piano');
      expect(pianoMonths.map((m) => m.month), [DateTime(2026, 11)], reason: 'October has nothing of Piano');
      expect(pianoMonths.single.summary, 'Piano · 1 photo · 30m');
      // A month with the milestone and no photo of its own: the photo part goes.
      final noPhotos = workMonths(photos: const [], milestones: data().milestones, tasks: tasks, taskId: 'golf');
      expect(noPhotos.single.summary, 'Golf · 20h');
    });

    test("a milestone's words: \"20 hours on Golf\", \"1 Oct · 2 photos\", \"No photos\"", () {
      final m = data().milestones.single;
      expect(milestoneTitle(m), '20 hours on Golf');
      expect(milestoneLine(m), '1 Oct · 2 photos');
      final bare = WorkMilestone(task: golf, hours: 20, at: DateTime(2026, 10, 1), photos: const []);
      expect(milestoneLine(bare), '1 Oct · No photos');
      final one = WorkMilestone(task: golf, hours: 20, at: DateTime(2026, 10, 1), photos: [g1]);
      expect(milestoneLine(one), '1 Oct · 1 photo');
    });

    test('shared: linked and there; shared but unlinked; linked but the post deleted is not shared', () {
      final posts = {'p3': p3, 'm1': m1};
      expect(photoShare(g3, posts), WorkShare.linked);
      expect(photoShare(p1, posts), WorkShare.unlinked);
      expect(photoShare(g4, posts), WorkShare.none);
      expect(photoShare(g1, posts), WorkShare.none);
      // Before the server has answered, a link is believed.
      expect(photoShare(g4, null), WorkShare.linked);
      final m = data().milestones.single;
      expect(milestoneShare(m, posts), WorkShare.linked);
      expect(milestoneShare(m, const {}), WorkShare.none);
    });
  });

  group('the page', () {
    testWidgets('months under the calendar\'s control; month headings and summaries; labels only on shared', (tester) async {
      await open(tester);
      // Part of Profile now: no page of its own, so no way back out of one.
      expect(find.byKey(kSondrBackKey), findsNothing);
      expect(390 - tester.getRect(find.descendant(of: find.byKey(kCalendarControlKey), matching: find.byType(Text))).right, closeTo(24, 0.5));
      expect(controlText(tester).data, 'All tasks');
      expect(find.text('November 2026'), findsOneWidget);
      expect(find.text('3 photos'), findsOneWidget);
      final heading = tester.widget<Text>(find.text('November 2026'));
      expect(heading.style!.fontSize, 15);
      expect(heading.style!.fontWeight, FontWeight.w700);
      expect(tester.getRect(find.text('November 2026')).left, closeTo(24, 0.5));
      final summary = find.text('3 photos');
      expect(390 - tester.getRect(summary).right, closeTo(24, 0.5));
      expect(tester.widget<Text>(summary).style!.color, tokens(tester).textSecondary);
      // Shared: p1 (unlinked) has the label; c1 (never) and g4 (post gone) do not.
      expect(find.descendant(of: tile(p1), matching: find.byKey(kSharedLabelKey)), findsOneWidget);
      expect(find.descendant(of: tile(c1), matching: find.byKey(kSharedLabelKey)), findsNothing);
      expect(find.descendant(of: tile(g4), matching: find.byKey(kSharedLabelKey)), findsNothing);
      final label = tester.widget<Text>(find.descendant(of: tile(p1), matching: find.byKey(kSharedLabelKey)));
      expect(label.style!.fontWeight, FontWeight.w400);
      expect(label.style!.color, const Color(0xFFFFFFFF));
      // Photos: 3 across, 3:4, 8 apart.
      final a = tester.getRect(tile(c1)), b = tester.getRect(tile(p1));
      expect(a.width / a.height, closeTo(3 / 4, 0.01));
      expect(b.left - a.right, closeTo(8, 0.5));
      expectNoCounts(tester);
    });

    testWidgets('the milestone: a tile the size of a photo\'s, in the same grid, with its ring and its two lines', (tester) async {
      await open(tester);
      await tester.scrollUntilVisible(milestone(), 300, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      final square = tester.getRect(milestone());
      final photo = tester.getRect(tile(g3));
      expect(square.size.width, closeTo(photo.size.width, 0.01));
      expect(square.size.height, closeTo(photo.size.height, 0.01));
      expect(square.width / square.height, closeTo(3 / 4, 0.01));
      // g3 is the first tile of October; the milestone is the second.
      expect(square.top, closeTo(photo.top, 0.01), reason: 'in the photos\' own row');
      expect(square.left - photo.right, closeTo(8, 0.5));
      expect(find.descendant(of: milestone(), matching: find.text('20h')), findsOneWidget);
      expect(find.descendant(of: milestone(), matching: find.text('Golf')), findsOneWidget);
      expect(find.descendant(of: milestone(), matching: find.text('20 hours')), findsOneWidget);
      // Its photos are still there, so its picture is their collage.
      expect(find.descendant(of: milestone(), matching: find.byKey(kWorkCoverCollageKey)), findsOneWidget);
      final ring = tester.getRect(find.descendant(of: milestone(), matching: find.byKey(kWorkRingKey)));
      expect(ring.width, closeTo(kWorkRingSize, 0.5));
      expect(ring.center.dx, closeTo(square.center.dx, 0.5));
      expect(ring.center.dy - square.top, closeTo(square.height * 0.4, 1));
      final name = tester.getRect(find.descendant(of: milestone(), matching: find.text('Golf')));
      expect(name.top, greaterThan(ring.bottom), reason: 'the words clear of the ring');
    });

    testWidgets("a cover never posted: its photos' collage; one photo; none", (tester) async {
      final unposted = Collage(taskId: 'golf', milestoneHours: 20, photoIds: [g1.id, g2.id], edited: false);
      await open(tester, with_: data(collage: unposted));
      await tester.scrollUntilVisible(milestone(), 300, scrollable: find.byType(Scrollable).first);
      expect(find.byKey(kWorkCoverCollageKey), findsOneWidget);
      expect(find.descendant(of: milestone(), matching: find.byKey(kSharedLabelKey)), findsNothing);

      final one = Collage(taskId: 'golf', milestoneHours: 20, photoIds: [g1.id], edited: false);
      await open(tester, with_: WorkData(
        photos: [g1],
        milestones: workMilestones(tasks: tasks, allPhotos: [g1], collages: [one]),
        posts: const {},
      ));
      expect(find.byKey(kWorkCoverSingleKey), findsOneWidget);

      await open(tester, with_: WorkData(
        photos: const [],
        milestones: workMilestones(tasks: tasks, allPhotos: const [], collages: const []),
        posts: const {},
      ));
      expect(find.byKey(kWorkCoverNoneKey), findsOneWidget);
      // No crossing photo and no collage: placed on the day it was crossed,
      // and still a tile with its ring and its words.
      expect(find.text('October 2026'), findsOneWidget);
      expect(find.text('1 milestone'), findsOneWidget);
      expect(find.descendant(of: milestone(), matching: find.text('20h')), findsOneWidget);
      expect(find.descendant(of: milestone(), matching: find.text('20 hours')), findsOneWidget);
    });

    testWidgets('empty: "No photos yet."', (tester) async {
      await open(tester, with_: const WorkData(photos: [], milestones: [], posts: {}));
      expect(find.text('No photos yet.'), findsOneWidget);
    });
  });

  group('choosing a task', () {
    testWidgets('the control opens "Choose a task": active white, archived grey, current bold, retap clears', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(kCalendarControlKey));
      await tester.pumpAndSettle();
      expect(find.text('Choose a task'), findsOneWidget);
      expect(find.byKey(const ValueKey('filter-tab-Tasks')), findsNothing, reason: 'no tabs');
      final answers = tester.widgetList<BlurAnswer>(find.byType(BlurAnswer)).toList();
      expect([for (final a in answers) a.item.label], ['Golf', 'Piano', 'Chess']);
      expect([for (final a in answers) a.item.quiet], [false, false, true]);
      await tester.tap(find.text('Piano').last);
      await tester.pumpAndSettle();
      expect(controlText(tester).data, 'Piano');
      expect(find.text('Piano · 1 photo · 30m'), findsOneWidget);
      expect(find.text('October 2026'), findsNothing);
      await tester.tap(find.byKey(kCalendarControlKey));
      await tester.pumpAndSettle();
      final again = tester.widgetList<BlurAnswer>(find.byType(BlurAnswer)).toList();
      expect([for (final a in again) a.item.weight], [FontWeight.w400, FontWeight.w700, FontWeight.w400]);
      await tester.tap(find.text('Piano').last);
      await tester.pumpAndSettle();
      expect(controlText(tester).data, 'All tasks');
      // Back closes without choosing.
      await tester.tap(find.byKey(kCalendarControlKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      expect(controlText(tester).data, 'All tasks');
    });

    testWidgets('from an in-progress ring: opens with that task chosen', (tester) async {
      await open(tester, taskId: 'golf');
      expect(controlText(tester).data, 'Golf');
      expect(find.text('Golf · 1 photo · 1h'), findsOneWidget);
      expect(tile(p1), findsNothing);
    });

    testWidgets('the choice is the page\'s own: held while Profile is, and what a way in sets', (tester) async {
      await open(tester);
      final container = ProviderScope.containerOf(tester.element(find.byType(_Story)));
      await tester.tap(find.byKey(kCalendarControlKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Golf').last);
      await tester.pumpAndSettle();
      expect(controlText(tester).data, 'Golf');
      expect(container.read(workFilterProvider), 'golf');
      // Set from outside — what used to open the page with a task chosen.
      container.read(workFilterProvider.notifier).set(null);
      await tester.pumpAndSettle();
      expect(controlText(tester).data, 'All tasks');
      expect(tile(p1), findsOneWidget);
    });
  });

  group('opening', () {
    testWidgets('a shared photo: its post\'s card, no Like, the latest two comments, See all comments → the sheet', (tester) async {
      await open(tester);
      await tester.scrollUntilVisible(tile(g3), 300, scrollable: find.byType(Scrollable).first);
      await tester.tap(tile(g3));
      await tester.pumpAndSettle();
      final card = tester.widget<SessionCard>(find.byType(SessionCard).first);
      expect(card.post.id, 'p3');
      expect(card.actions, isFalse);
      // Oldest of the two first, the name bold and without "@".
      final lines = tester.widgetList<Text>(find.descendant(of: find.byKey(kWorkCommentsKey), matching: find.byType(Text)))
          .map((t) => t.textSpan?.toPlainText() ?? t.data).toList();
      expect(lines.take(2), ['Cass  Nice', 'bea  Lovely swing']);
      expect(find.text(kOnlyYou), findsNothing);
      expect(find.text('Share'), findsNothing);
      expect(find.text('Close'), findsOneWidget);
      expect(find.text('Delete'), findsNothing, reason: 'no Delete buttons');
      expectNoCounts(tester);
      // "i of n" over the photos in the view: c1, p1, g4, then g3.
      expect(find.text('4 of 6'), findsOneWidget);
      await tester.tap(find.text(kSeeAllComments));
      await tester.pumpAndSettle();
      expect(tester.widget<CommentsSheet>(find.byType(CommentsSheet)).postId, 'p3');
    });

    testWidgets('shared but unlinked: "Shared", its own card, no comments section', (tester) async {
      await open(tester);
      await tester.tap(tile(p1));
      await tester.pumpAndSettle();
      expect(find.byKey(kWorkCommentsKey), findsNothing);
      expect(find.text(kOnlyYou), findsNothing);
      expect(find.text('Share'), findsNothing);
      expect(tester.widget<SessionCard>(find.byType(SessionCard).first).post.id, 'photo-${p1.id}');
    });

    testWidgets('never shared, or its post deleted: "Only you can see this", Share over Close', (tester) async {
      await open(tester);
      await tester.tap(tile(g4));
      await tester.pumpAndSettle();
      expect(find.text(kOnlyYou), findsOneWidget);
      final share = tester.getRect(find.text('Share'));
      final close = tester.getRect(find.text('Close'));
      expect(share.bottom, lessThan(close.top));
      expect(tester.widget<Text>(find.text('Share')).style!.fontWeight, FontWeight.w700);
      expect(tester.widget<Text>(find.text(kOnlyYou)).style!.color, tokens(tester).textTertiary);
    });

    testWidgets('a photo with a share in hand: "Sharing…" where Share was, and it does nothing', (tester) async {
      final inHand = ValueNotifier<Set<String>>(const {});
      addTearDown(inHand.dispose);
      await open(tester, sharingPhotos: inHand);
      await tester.tap(tile(g4));
      await tester.pumpAndSettle();
      final share = tester.getRect(find.text('Share'));
      final bright = tester.widget<Text>(find.text('Share')).style!;

      // Its share begins: the first post has not landed.
      inHand.value = {g4.id};
      await tester.pumpAndSettle();
      expect(find.text('Share'), findsNothing);
      expect(kSharingLabel, 'Sharing…');
      final sharing = find.text(kSharingLabel);
      expect(sharing, findsOneWidget);
      expect(tester.getRect(sharing).center.dy, share.center.dy, reason: 'in place');
      expect(tester.getRect(sharing).center.dx, share.center.dx);
      final quiet = tester.widget<Text>(sharing).style!;
      expect(quiet.color, tokens(tester).textTertiary, reason: 'inert, and looks it');
      expect(quiet.fontSize, bright.fontSize);
      expect(quiet.fontWeight, bright.fontWeight);
      expect(find.text(kOnlyYou), findsNothing, reason: 'it is on its way to friends');
      // Tapped: no review opens, nothing changes.
      await tester.tap(sharing);
      await tester.pumpAndSettle();
      expect(find.byType(WorkPhotoViewer), findsOneWidget);
      expect(sharing, findsOneWidget);
      expect(find.text('Close'), findsOneWidget);

      // Discarded with no post: Share comes back.
      inHand.value = const {};
      await tester.pumpAndSettle();
      expect(find.text('Share'), findsOneWidget);
      expect(find.text(kOnlyYou), findsOneWidget);
    });

    testWidgets('a share in hand for another photo changes nothing here', (tester) async {
      await open(tester, sharingPhotos: ValueNotifier({'someone_else'}));
      await tester.tap(tile(g4));
      await tester.pumpAndSettle();
      expect(find.text('Share'), findsOneWidget);
      expect(find.text(kSharingLabel), findsNothing);
      expect(find.text(kOnlyYou), findsOneWidget);
    });

    testWidgets('Close on Home\'s action line; a solid background, nothing of the page through it', (tester) async {
      await open(tester);
      await tester.tap(tile(c1));
      await tester.pumpAndSettle();
      final close = tester.getRect(find.text('Close'));
      final scale = figmaScale(tester.element(find.byKey(kWorkViewerKey)));
      expect(close.top, closeTo((kBlurExitTop + 12) * scale, 1), reason: "Home's line: the action's word at 732");
      final viewer = tester.widget<Scaffold>(find.byKey(kWorkViewerKey));
      expect(viewer.backgroundColor, tokens(tester).background);
      expect(find.byKey(kWorkListKey), findsNothing, reason: 'the page beneath is not drawn');
    });

    testWidgets('swipe through the photos in the view, in order; "i of n"', (tester) async {
      await open(tester);
      await tester.tap(tile(c1));
      await tester.pumpAndSettle();
      expect(find.text('1 of 6'), findsOneWidget);
      await tester.drag(find.byKey(kWorkPagesKey), const Offset(-400, 0));
      await tester.pumpAndSettle();
      expect(find.text('2 of 6'), findsOneWidget);
      expect(find.byKey(ValueKey('work-card-${p1.id}')), findsOneWidget);
    });

    testWidgets('a milestone: its post with the big ring, its comments, Edit, See the photos → only its photos', (tester) async {
      await open(tester);
      await tester.scrollUntilVisible(milestone(), 300, scrollable: find.byType(Scrollable).first);
      await tester.tap(milestone());
      await tester.pumpAndSettle();
      final card = tester.widget<MilestoneCard>(find.byType(MilestoneCard));
      expect(card.post.id, 'm1');
      expect(card.actions, isFalse);
      expect(find.byKey(kWorkCommentsKey), findsOneWidget);
      expect(find.text('Share'), findsNothing);
      expectNoCounts(tester);
      // Edit: quiet, on the control's line, 16 in.
      final edit = find.descendant(of: find.byKey(kWorkEditKey), matching: find.text('Edit'));
      expect(tester.widget<Text>(edit).style!.color, tokens(tester).textSecondary);
      expect(390 - tester.getRect(edit).right, closeTo(16, 0.5));
      expect(tester.getRect(find.text(kSeeThePhotos)).bottom, lessThan(tester.getRect(find.text('Close')).top));
      await tester.tap(find.text(kSeeThePhotos));
      await tester.pumpAndSettle();
      expect(find.text('1 of 2'), findsOneWidget);
      expect(find.byKey(ValueKey('work-card-${g1.id}')), findsOneWidget);
    });

    testWidgets('a milestone never shared: "Only you can see this", Share, See the photos, Close', (tester) async {
      final unposted = Collage(taskId: 'golf', milestoneHours: 20, photoIds: [g1.id, g2.id], edited: false);
      await open(tester, with_: data(collage: unposted));
      await tester.scrollUntilVisible(milestone(), 300, scrollable: find.byType(Scrollable).first);
      await tester.tap(milestone());
      await tester.pumpAndSettle();
      expect(find.text(kOnlyYou), findsOneWidget);
      final share = tester.getRect(find.text('Share'));
      final see = tester.getRect(find.text(kSeeThePhotos));
      final close = tester.getRect(find.text('Close'));
      expect(share.bottom, lessThan(see.top));
      expect(see.bottom, lessThan(close.top));
      expect(tester.widget<MilestoneCard>(find.byType(MilestoneCard)).preview, isTrue);
    });

    testWidgets('a milestone with a share in hand: no Share, and not "Only you" — See the photos and Close', (tester) async {
      final unposted = Collage(taskId: 'golf', milestoneHours: 20, photoIds: [g1.id, g2.id], edited: false);
      await open(tester, with_: data(collage: unposted), sharing: {'golf|20'});
      await tester.scrollUntilVisible(milestone(), 300, scrollable: find.byType(Scrollable).first);
      await tester.tap(milestone());
      await tester.pumpAndSettle();
      expect(find.text('Share'), findsNothing);
      expect(find.text(kOnlyYou), findsNothing);
      expect(find.text(kSeeThePhotos), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);
    });

    testWidgets('a share in hand for another milestone hides nothing here', (tester) async {
      final unposted = Collage(taskId: 'golf', milestoneHours: 20, photoIds: [g1.id, g2.id], edited: false);
      await open(tester, with_: data(collage: unposted), sharing: {'golf|40', 'piano|20'});
      await tester.scrollUntilVisible(milestone(), 300, scrollable: find.byType(Scrollable).first);
      await tester.tap(milestone());
      await tester.pumpAndSettle();
      expect(find.text('Share'), findsOneWidget);
      expect(find.text(kOnlyYou), findsOneWidget);
    });

    testWidgets("Edit opens today's Edit, unchanged: remove photos, keep at least one", (tester) async {
      await open(tester);
      await tester.scrollUntilVisible(milestone(), 300, scrollable: find.byType(Scrollable).first);
      await tester.tap(milestone());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(kWorkEditKey));
      await tester.pumpAndSettle();
      expect(find.byType(MilestoneEditScreen), findsOneWidget);
      final entry = tester.widget<BandEntry>(find.byType(BandEntry));
      expect(entry.task.id, 'golf');
      expect(entry.bandHours, 20);
    });

    testWidgets('holding a milestone does nothing', (tester) async {
      await open(tester);
      await tester.scrollUntilVisible(milestone(), 300, scrollable: find.byType(Scrollable).first);
      await tester.longPress(milestone());
      await tester.pumpAndSettle();
      expect(find.byType(BlurSheet), findsNothing);
    });
  });

  group('delete by hold', () {
    testWidgets('holding the card: the haptic, the question worded for a photo, Delete, then the next photo', (tester) async {
      await open(tester);
      await tester.tap(tile(c1));
      await tester.pumpAndSettle();
      expect(find.text('Delete'), findsNothing);
      await tester.longPress(find.byKey(ValueKey('work-card-${c1.id}')));
      await tester.pumpAndSettle();
      expect(haptics, contains('HapticFeedbackType.mediumImpact'));
      expect(find.text('Delete this photo?'), findsOneWidget);
      expect(find.text("It stays in any post you've already shared it in."), findsOneWidget);
      expect(find.text('Back'), findsOneWidget);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(deleter.deleted.map((p) => p.id), [c1.id]);
      expect(find.byType(BlurSheet), findsNothing);
      expect(find.text('1 of 5'), findsOneWidget, reason: 'on to the next');
      expect(find.byKey(ValueKey('work-card-${p1.id}')), findsOneWidget);
    });

    testWidgets('the last photo deleted: the viewer closes', (tester) async {
      await open(tester, with_: WorkData(photos: [c1], milestones: const [], posts: const {}));
      await tester.tap(tile(c1));
      await tester.pumpAndSettle();
      await tester.longPress(find.byKey(ValueKey('work-card-${c1.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.byKey(kWorkViewerKey), findsNothing);
      expect(find.byType(_Story), findsOneWidget);
    });

    testWidgets('holding a tile on the page: the same question; Back changes nothing', (tester) async {
      await open(tester);
      await tester.longPress(tile(p1));
      await tester.pumpAndSettle();
      expect(haptics, contains('HapticFeedbackType.mediumImpact'));
      expect(find.text('Delete this photo?'), findsOneWidget);
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      expect(deleter.deleted, isEmpty);
      await tester.longPress(tile(p1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(deleter.deleted.map((p) => p.id), [p1.id]);
      // Today's behaviour: the photo and its collage place; posts untouched.
      expect(deleter.uncollaged.map((p) => p.id), [p1.id]);
    });

    testWidgets('the page read again mid-delete, the tile already off it: the question still closes', (tester) async {
      // The only photo: the grid that asked goes with it.
      final photos = [c1];
      await open(
        tester,
        live: () => WorkData(photos: List.of(photos), milestones: const [], posts: const {}),
      );
      final container = ProviderScope.containerOf(tester.element(find.byType(_Story)));
      final gate = Completer<void>();
      deleter.onDelete = (p) {
        photos.remove(p);
        container.invalidate(workDataProvider);
        return gate.future;
      };
      await tester.longPress(tile(c1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(tile(c1), findsNothing);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byType(BlurSheet), findsNothing);
      expect(find.byType(_Story), findsOneWidget);
      expect(find.text(kWorkEmpty), findsOneWidget);
    });

    testWidgets('a failed delete keeps the question open with the line', (tester) async {
      deleter.fail = true;
      await open(tester);
      await tester.longPress(tile(p1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't delete. Try again."), findsOneWidget);
      expect(find.text('Delete this photo?'), findsOneWidget);
    });

    // Audit before 122, item 16. The first try takes the photo out of its
    // collage and off the page, then fails on the photo itself. The tile
    // that asked is gone, and the second try went through its `ref` — so
    // it could only fail again, for as long as the question stood there.
    testWidgets('a try that fails with the tile already gone: trying again deletes it and the line clears', (tester) async {
      final photos = [c1];
      await open(
        tester,
        live: () => WorkData(photos: List.of(photos), milestones: const [], posts: const {}),
      );
      final container = ProviderScope.containerOf(tester.element(find.byType(_Story)));
      var tries = 0;
      deleter.onDelete = (p) async {
        tries++;
        photos.remove(p);
        container.invalidate(workDataProvider);
        if (tries == 1) throw StateError('the file would not go');
      };
      await tester.longPress(tile(c1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(tile(c1), findsNothing, reason: 'the tile that asked is off the page');
      expect(find.text("Couldn't delete. Try again."), findsOneWidget);

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(tries, 2, reason: 'the second try reached the delete');
      expect(find.text("Couldn't delete. Try again."), findsNothing);
      expect(find.byType(BlurSheet), findsNothing);
      expect(find.byType(_Story), findsOneWidget);
    });
  });

  group('a link whose post has gone', () {
    test('the server\'s list decides: the photo and the milestone are cleared, quietly', () async {
      final photos = _Photos([g3, g4]);
      final collagesRepo = _Collages();
      final container = ProviderContainer(overrides: [
        tasksProvider.overrideWith(() => _StubTasks(tasks)),
        photosRepositoryProvider.overrideWithValue(photos),
        collagesRepositoryProvider.overrideWithValue(collagesRepo),
        collageRecordsProvider.overrideWith((ref) async => [sharedCollage]),
        postsRepositoryProvider.overrideWithValue(_Posts([p3], fromServer: true)),
      ]);
      addTearDown(container.dispose);
      final d = await container.read(workDataProvider.future);
      await Future<void>.delayed(Duration.zero);
      expect(photoShare(d.photos.firstWhere((p) => p.id == g4.id), d.posts), WorkShare.none);
      expect(photos.cleared, [g4.id]);
      expect(collagesRepo.cleared, ['golf|20'], reason: 'm1 is gone too');
    });

    test('a cached answer clears nothing', () async {
      final photos = _Photos([g4]);
      final collagesRepo = _Collages();
      final container = ProviderContainer(overrides: [
        tasksProvider.overrideWith(() => _StubTasks(tasks)),
        photosRepositoryProvider.overrideWithValue(photos),
        collagesRepositoryProvider.overrideWithValue(collagesRepo),
        collageRecordsProvider.overrideWith((ref) async => [sharedCollage]),
        postsRepositoryProvider.overrideWithValue(_Posts(const [], fromServer: false)),
      ]);
      addTearDown(container.dispose);
      final d = await container.read(workDataProvider.future);
      expect(d.posts, isNull);
      expect(photos.cleared, isEmpty);
      expect(collagesRepo.cleared, isEmpty);
    });
  });

  for (final scale in [0.824, 1.0, 1.235]) {
    testWidgets('at text size $scale: the page, a photo and a milestone fit', (tester) async {
      await open(tester, textScale: scale);
      expect(tester.takeException(), isNull);
      await tester.tap(tile(c1));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(milestone(), 300, scrollable: find.byType(Scrollable).first);
      await tester.tap(milestone());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}

class _StubTasks extends TasksController {
  _StubTasks(this._tasks);
  final List<Task> _tasks;
  @override
  Future<List<Task>> build() async => _tasks;
}

class _Deleter implements PhotoDeleter {
  final List<Photo> deleted = [];
  final List<Photo> uncollaged = [];
  bool fail = false;
  Future<void> Function(Photo)? onDelete;
  @override
  Future<int?> milestoneHoursOf(Photo photo) async => null;
  @override
  Future<void> removeFromCollages(Photo photo) async => uncollaged.add(photo);
  @override
  Future<void> deletePhoto(Photo photo) async {
    if (fail) throw StateError('offline');
    await onDelete?.call(photo);
    deleted.add(photo);
  }
}

class _Photos implements PhotosRepository {
  _Photos(this.photos);
  final List<Photo> photos;
  final List<String> cleared = [];
  @override
  Future<List<Photo>> allPhotosFrom({dynamic source}) async => photos;
  @override
  Future<void> clearPostLink(String id) async => cleared.add(id);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Collages implements CollagesRepository {
  final List<String> cleared = [];
  @override
  Future<void> clearPostLink(String taskId, int milestoneHours) async => cleared.add('$taskId|$milestoneHours');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Posts implements PostsRepository {
  _Posts(this.posts, {required this.fromServer});
  final List<Post> posts;
  final bool fromServer;
  @override
  Future<({List<Post> posts, bool fromServer})> myPosts() async => (posts: posts, fromServer: fromServer);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The story as Profile holds it: the control and the months, in the
/// page's own scroll view. (It was a page of its own before build 123.)
class _Story extends StatelessWidget {
  const _Story();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: SafeArea(
        child: CustomScrollView(slivers: [WorkStory(gutter: kWorkGutter)]),
      ),
    );
  }
}

/// The task chosen on the way in.
class _Chosen extends WorkFilter {
  _Chosen(this.taskId);
  final String? taskId;

  @override
  String? build() => taskId;
}
