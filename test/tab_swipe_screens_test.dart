import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/utils/date.dart';
import 'package:sondr/features/auth/auth_repository.dart';
import 'package:sondr/features/auth/profile_repository.dart';
import 'package:sondr/features/feed/feed_days.dart';
import 'package:sondr/features/feed/milestone_hints.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/widgets/day_card.dart';
import 'package:sondr/features/feed/widgets/feed_view.dart';
import 'package:sondr/features/feed/widgets/session_card.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/models/friendship.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/models/collage.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/profile/milestone_strip.dart';
import 'package:sondr/features/profile/profile_metrics.dart';
import 'package:sondr/features/profile/profile_screen.dart';
import 'package:sondr/features/shell/main_shell.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/features/timer/centre_period.dart';
import 'package:sondr/features/timer/live_activity.dart';
import 'package:sondr/features/timer/session_clock.dart';
import 'package:sondr/features/timer/session_store.dart';
import 'package:sondr/features/timer/timer_controller.dart';
import 'package:sondr/features/timer/timer_screen.dart';
import 'package:sondr/shared/cached_photo.dart';
import 'package:sondr/shared/ring/segmented_dial.dart';

import 'profile_page_test.dart' show ignoreFirebaseAbsence;
import 'tiny_png.dart';

/// The tab swipe against the real screens: Home with its dial, the Posts
/// feed with a day's photo pager, Profile with its milestone strip and its
/// in-progress rings. A sideways drag begun on any of the four is that
/// scroller's — at its first item and its last — and one begun beside them
/// changes the tab.
void main() {
  const w = 390.0, h = 844.0;
  final now = DateTime(2026, 11, 26, 12);
  final today = DayKey.of(DateTime.now());
  late ProviderContainer c;

  late ImageProvider Function(String) factoryBefore;
  setUp(() {
    factoryBefore = photoImageProviderFactory;
    photoImageProviderFactory = (_) => MemoryImage(tinyPng);
  });
  tearDown(() => photoImageProviderFactory = factoryBefore);

  SessionPost shot(String id, int hoursAgo) => SessionPost(
    id: id,
    authorUid: 'cass-uid',
    author: const PostAuthor(username: 'cass', displayName: 'Cass'),
    createdAt: now.subtract(Duration(hours: hoursAgo)),
    caption: null,
    photos: [PostPhoto(url: 'https://x/$id.jpg', storagePath: id)],
    taskName: 'Golf',
    sessionSeconds: 1800,
    bandSeconds: 1800,
    firstSession: false,
  );

  Photo photo(int micros) => Photo(
    taskId: 't',
    taskName: 'Golf',
    dayKey: '2026-10-01',
    timestamp: micros,
    sessionSeconds: 60,
    photoUrl: 'https://example.invalid/$micros.jpg',
    storagePath: 'users/me/photos/$micros.jpg',
  );

  Future<void> pump(
    WidgetTester tester, {
    int tasks = 8,
    int milestones = 8,
    double textScale = 1.0,
    TimerState? session,
  }) async {
    tester.view.physicalSize = const Size(w * 3, h * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    ignoreFirebaseAbsence();
    final strip = [for (var i = 0; i < milestones; i++) photo(i + 1)];
    // A scope, not a container of the test's own: the feed's cutoff holds a
    // timer that has to go when the tree does.
    final overrides = [
      if (session != null) timerControllerProvider.overrideWith(() => _Timer(session)),
      // A test that starts the timer hangs on the real store.
      sessionStoreProvider.overrideWithValue(_NoStore()),
      liveActivityProvider.overrideWithValue(_SilentCard()),
      tasksRepositoryProvider.overrideWithValue(_Tasks([
        for (var i = 0; i < tasks; i++)
          Task(id: 'task$i', name: 'Task $i', secondsByDay: {today: 3600 + i * 60}),
      ])),
      currentUidProvider.overrideWithValue('me'),
      feedNowProvider.overrideWithValue(() => now),
      milestoneHintsProvider.overrideWithValue(MemoryMilestoneHints(const MilestoneHintState(tapped: true))),
      authUserProvider.overrideWith((ref) => const Stream<User?>.empty()),
      authRepositoryProvider.overrideWithValue(_Auth()),
      currentProfileProvider.overrideWith((ref) async => null),
      galleryPreviewProvider.overrideWith((ref) async => const <Photo>[]),
      collagesListProvider.overrideWith((ref) async => const <Collage>[]),
      collagePhotosProvider.overrideWith((ref, key) async => strip),
      milestoneStripProvider.overrideWith(
        (ref) async => [
          for (final p in strip)
            MilestoneStripEntry(
              task: Task(id: 't', name: 't', secondsByDay: const {'2026-10-01': 20 * 3600}),
              bandHours: 20,
              photo: p,
              crossedAt: p.timestamp,
              detail: BandDetail(collage: null, photos: [p]),
            ),
        ],
      ),
      friendshipsProvider.overrideWith((ref) => Stream.value(const <Friendship>[])),
    ];
    await tester.pumpWidget(ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: AppTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: MainShell(tabs: [
          const TimerScreen(),
          // The feed's own view, with one friend's day of three photos; the
          // screen round it only fetches.
          Scaffold(
            key: const ValueKey('posts'),
            body: SafeArea(child: FeedView(posts: [shot('c1', 1), shot('c2', 2), shot('c3', 3)])),
          ),
          const ProfileScreen(),
        ]),
      ),
    ));
    c = ProviderScope.containerOf(tester.element(find.byType(MainShell)));
    await tester.pumpAndSettle();
  }

  Finder tab(int i) => [
    find.byType(TimerScreen),
    find.byKey(const ValueKey('posts')),
    find.byType(ProfileScreen),
  ][i];
  bool drawn(WidgetTester tester, int i) =>
      tester.widget<Visibility>(find.ancestor(of: tab(i), matching: find.byType(Visibility)).first).visible;
  double leftOf(WidgetTester tester, int i) => tester.getRect(tab(i)).left;
  int at(WidgetTester tester) {
    final on = [for (var i = 0; i < 3; i++) if (drawn(tester, i)) i];
    expect(on, hasLength(1), reason: 'at rest on one tab');
    expect(leftOf(tester, on.single), 0);
    expect(c.read(selectedTabProvider), on.single);
    return on.single;
  }

  Future<void> goTo(WidgetTester tester, String label) async {
    await tester.tap(find.descendant(of: find.byType(TextTabBar), matching: find.text(label)));
    await tester.pumpAndSettle();
  }

  /// A level drag from [from], checking at every step that the tab it began
  /// on has not started to move, then let go — slowly, or with a flick.
  Future<void> dragStaysOn(WidgetTester tester, int on, Offset from, double dx, {bool flick = false}) async {
    final g = await tester.startGesture(from);
    const steps = 20;
    for (var i = 0; i < steps; i++) {
      await g.moveBy(Offset(dx / steps, 0), timeStamp: Duration(milliseconds: (flick ? 8 : 40) * (i + 1)));
      await tester.pump();
      expect(leftOf(tester, on), 0, reason: 'the tab moved at step $i');
      for (var t = 0; t < 3; t++) {
        expect(drawn(tester, t), t == on);
      }
    }
    await g.up(timeStamp: Duration(milliseconds: flick ? 8 * steps : 5000));
    await tester.pumpAndSettle();
    expect(at(tester), on);
  }

  Future<void> swipe(WidgetTester tester, Offset from, Offset by) async {
    final g = await tester.startGesture(from);
    for (var i = 0; i < 20; i++) {
      await g.moveBy(by / 20.0, timeStamp: Duration(milliseconds: 40 * (i + 1)));
      await tester.pump();
    }
    await g.up(timeStamp: const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }

  ScrollPosition scrollOf(WidgetTester tester, Finder scroller) => tester
      .state<ScrollableState>(find.descendant(of: scroller, matching: find.byType(Scrollable)).first)
      .position;

  Finder dial() => find.byWidgetPredicate((x) => x is SegmentedDial && x.size > 100);

  // The sideways scrollers on Profile: the strip is the one holding the
  // tiles, the rings the one holding the task rings.
  Finder strip() => find.ancestor(
    of: find.byType(ProfileStripTile).first,
    matching: find.byType(SingleChildScrollView),
  ).first;
  Finder rings() => find.ancestor(
    of: find.text('Task 0'),
    matching: find.byType(SingleChildScrollView),
  ).first;

  group('Home', () {
    testWidgets('the dial\'s centre swipe is the dial\'s: the period changes, the tab does not', (tester) async {
      await pump(tester);
      expect(at(tester), 0);
      final centre = tester.getCenter(dial());
      final before = c.read(centrePeriodProvider);
      await dragStaysOn(tester, 0, centre, -200);
      expect(c.read(centrePeriodProvider), isNot(before), reason: 'the dial took the swipe');
      await dragStaysOn(tester, 0, centre, -200, flick: true);
      await dragStaysOn(tester, 0, centre, 200);
    });

    testWidgets('a drag from beside the dial changes the tab', (tester) async {
      await pump(tester);
      final d = tester.getRect(dial());
      // Below the dial, on the page itself.
      await swipe(tester, Offset(w / 2, d.bottom + 40), const Offset(-250, 0));
      expect(at(tester), 1);
    });

    testWidgets('paused, when the centre has no swipe of its own to give: still not a tab change', (tester) async {
      await pump(tester, session: const TimerState(status: TimerStatus.paused));
      expect(find.byType(TextTabBar), findsOneWidget);
      await dragStaysOn(tester, 0, tester.getCenter(dial()), -200);
      final d = tester.getRect(dial());
      await swipe(tester, Offset(w / 2, d.top - 30), const Offset(-250, 0));
      expect(at(tester), 1, reason: 'paused, beside the dial: the swipe works');
    });

    testWidgets('running: no swipe from anywhere on Home', (tester) async {
      await pump(tester, session: const TimerState(status: TimerStatus.running));
      expect(find.byType(TextTabBar), findsNothing);
      final d = tester.getRect(dial());
      for (final from in [d.center, Offset(w / 2, d.bottom + 40), const Offset(w / 2, 90)]) {
        await dragStaysOn(tester, 0, from, -250);
        await dragStaysOn(tester, 0, from, -150, flick: true);
      }
    });
  });

  group('Posts', () {
    testWidgets('the photo pager keeps its drag at the first photo and at the last', (tester) async {
      await pump(tester);
      await goTo(tester, 'Posts');
      final pager = find.byKey(kDayPagerKey);
      final on = tester.getCenter(pager);
      final row = scrollOf(tester, pager);

      // The first photo, dragged towards Home.
      expect(row.pixels, 0);
      await dragStaysOn(tester, 1, on, 250);
      await dragStaysOn(tester, 1, on, 200, flick: true);
      expect(row.pixels, 0);

      // Through the photos: each drag is the pager's.
      await dragStaysOn(tester, 1, on, -250);
      expect(row.pixels, greaterThan(0));
      await dragStaysOn(tester, 1, on, -250);
      expect(row.pixels, row.maxScrollExtent, reason: 'the last photo');
      expect(tester.getRect(find.byType(SessionCard).at(2)).right, closeTo(w - 16, 0.5));

      // The last photo, dragged towards Profile.
      await dragStaysOn(tester, 1, on, -250);
      await dragStaysOn(tester, 1, on, -200, flick: true);
      expect(row.pixels, row.maxScrollExtent);
    });

    testWidgets('a drag from beside the pager changes the tab, either way', (tester) async {
      await pump(tester);
      await goTo(tester, 'Posts');
      final pager = tester.getRect(find.byKey(kDayPagerKey));
      final below = Offset(w / 2, pager.bottom + 60);
      expect(below.dy, lessThan(tester.getRect(find.byType(TextTabBar)).top));
      await swipe(tester, below, const Offset(-250, 0));
      expect(at(tester), 2);
      await goTo(tester, 'Posts');
      await swipe(tester, below, const Offset(250, 0));
      expect(at(tester), 0);
    });
  });

  group('Profile', () {
    testWidgets('the milestone strip keeps its drag at its first tile and its last', (tester) async {
      await pump(tester);
      await goTo(tester, 'Profile');
      final on = tester.getCenter(strip());
      final row = scrollOf(tester, strip());
      expect(row.maxScrollExtent, greaterThan(0));

      // The first tile, dragged towards Posts.
      await dragStaysOn(tester, 2, on, 250);
      await dragStaysOn(tester, 2, on, 200, flick: true);
      expect(row.pixels, 0);
      // To the last, and on past it.
      await dragStaysOn(tester, 2, on, -2000);
      expect(row.pixels, row.maxScrollExtent);
      await dragStaysOn(tester, 2, on, -250);
      // And back from the end.
      await dragStaysOn(tester, 2, on, 150);
      expect(row.pixels, lessThan(row.maxScrollExtent));
    });

    testWidgets('the in-progress rings keep theirs, at the first ring and the last', (tester) async {
      await pump(tester);
      await goTo(tester, 'Profile');
      final on = tester.getCenter(rings());
      final row = scrollOf(tester, rings());
      expect(row.maxScrollExtent, greaterThan(0));

      await dragStaysOn(tester, 2, on, 250);
      await dragStaysOn(tester, 2, on, 200, flick: true);
      expect(row.pixels, 0);
      await dragStaysOn(tester, 2, on, -2000);
      expect(row.pixels, row.maxScrollExtent);
      await dragStaysOn(tester, 2, on, -250);
    });

    testWidgets('too few to scroll, a row has no drag of its own — and is still not a tab swipe', (tester) async {
      await pump(tester, tasks: 2, milestones: 2);
      await goTo(tester, 'Profile');
      expect(scrollOf(tester, strip()).maxScrollExtent, 0);
      expect(scrollOf(tester, rings()).maxScrollExtent, 0);
      for (final row in [strip(), rings()]) {
        final r = tester.getRect(row);
        // On a tile, and on the empty stretch of the row after the last.
        for (final from in [Offset(r.left + 60, r.center.dy), Offset(r.right - 30, r.center.dy)]) {
          await dragStaysOn(tester, 2, from, 250);
          await dragStaysOn(tester, 2, from, 200, flick: true);
        }
      }
    });

    testWidgets('a drag from beside them changes the tab', (tester) async {
      await pump(tester);
      await goTo(tester, 'Profile');
      // The hero, at the top of the page.
      await swipe(tester, const Offset(w / 2, 150), const Offset(250, 0));
      expect(at(tester), 1);
    });

    testWidgets('the page\'s own scroll is not taken: up and down, and on a diagonal', (tester) async {
      await pump(tester);
      await goTo(tester, 'Profile');
      final page = scrollOf(tester, find.byType(ProfileScreen));
      expect(page.maxScrollExtent, greaterThan(0));
      for (final by in [const Offset(0, -120), const Offset(-110, -120), const Offset(100, 120)]) {
        final was = page.pixels;
        final g = await tester.startGesture(const Offset(w / 2, 150));
        for (var i = 0; i < 20; i++) {
          await g.moveBy(by / 20.0, timeStamp: Duration(milliseconds: 40 * (i + 1)));
          await tester.pump();
          expect(leftOf(tester, 2), 0, reason: '$by moved the pager at step $i');
          expect(drawn(tester, 1), isFalse);
        }
        await g.up(timeStamp: const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(page.pixels, isNot(was), reason: '$by scrolled the page');
        expect(at(tester), 2);
      }
    });
  });

  group('layout', () {
    for (final ts in [0.824, 1.0, 1.235]) {
      testWidgets('at textScaler $ts the three real screens swipe with nothing overflowing', (tester) async {
        await pump(tester, textScale: ts);
        final body = tester.getRect(tab(0));
        expect(body.width, w);
        expect(tester.takeException(), isNull);
        final beside = Offset(w / 2, tester.getRect(dial()).bottom + 40);

        // Mid-drag, two screens are laid out and drawn side by side.
        final g = await tester.startGesture(beside);
        for (var i = 0; i < 10; i++) {
          await g.moveBy(const Offset(-20, 0), timeStamp: Duration(milliseconds: 40 * (i + 1)));
          await tester.pump();
        }
        expect(drawn(tester, 0) && drawn(tester, 1), isTrue);
        expect(leftOf(tester, 1) - leftOf(tester, 0), closeTo(w, 0.01));
        expect(tester.getSize(tab(1)), body.size);
        expect(tester.takeException(), isNull);
        await g.up(timeStamp: const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(at(tester), 1);
        expect(tester.getRect(tab(1)), body);

        await goTo(tester, 'Profile');
        expect(tester.getRect(tab(2)), body);
        expect(tester.takeException(), isNull);
        await goTo(tester, 'Home');
        expect(at(tester), 0);
        expect(tester.takeException(), isNull);
      });
    }
  });
}

class _Timer extends TimerController {
  _Timer(this.initial);
  final TimerState initial;

  @override
  TimerState build() => initial;
}

class _Tasks implements TasksRepository {
  _Tasks(this.tasks);
  List<Task> tasks;
  @override
  Future<List<Task>> fetchAll() async => List.of(tasks);
  @override
  Future<void> save(Task task) async =>
      tasks = [for (final t in tasks) t.id == task.id ? task : t];
  @override
  Future<void> rename(String taskId, String name) async {}
  @override
  Future<void> delete(String id) async {}
  @override
  Future<Task> create(String name) async => throw UnimplementedError();
}

class _NoStore implements SessionStore {
  SessionClock? saved;
  @override
  Future<SessionClock?> read() async => saved;
  @override
  Future<void> write(SessionClock clock) async => saved = clock;
  @override
  Future<void> clear() async => saved = null;
}

class _SilentCard implements LiveActivity {
  @override
  Stream<String> get links => const Stream<String>.empty();
  @override
  Future<void> show(SessionClock clock) async {}
  @override
  Future<void> clear() async {}
  @override
  Future<void> ready() async {}
}

class _Auth implements AuthRepository {
  @override
  User? get currentUser => null;

  @override
  bool get isAnonymous => true;

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}
