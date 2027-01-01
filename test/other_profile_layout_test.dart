import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/utils/figma_scale.dart';
import 'package:sondr/features/auth/models/profile.dart';
import 'package:sondr/features/auth/profile_repository.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/models/block.dart';
import 'package:sondr/features/feed/single_post_screen.dart';
import 'package:sondr/features/friends/models/friendship.dart';
import 'package:sondr/features/history/calendar_filter.dart';
import 'package:sondr/features/photos/your_work_screen.dart';
import 'package:sondr/features/profile/friends_line.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/models/collage.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/profile/milestone_strip.dart';
import 'package:sondr/features/profile/other_profile_screen.dart';
import 'package:sondr/features/profile/profile_action_bar.dart';
import 'package:sondr/features/profile/profile_actions.dart';
import 'package:sondr/features/profile/profile_metrics.dart';
import 'package:sondr/features/timer/home_metrics.dart';
import 'package:sondr/features/profile/profile_screen.dart';
import 'package:sondr/features/profile/public_profile.dart';
import 'package:sondr/features/shell/main_shell.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/shared/cached_photo.dart';
import 'package:sondr/shared/ring/progress_ring.dart';

import 'support/app_viewport.dart';
import 'tiny_png.dart';

/// Their profile is the personal Profile's composition about somebody else,
/// so it is held to the personal Profile's measurements: the same hero, the
/// same section rhythm, and a first screen that ends on the same line.
const String me = 'me';
const String them = 'them';

/// The 13 Pro the page is composed on.
const double w13 = 390;
const double h13 = 844;
const double top13 = 47;

/// The bottom of the SafeArea — past this is below the fold.
const double fold13 = h13 - kRefBottomInset;

Task _task(String name, {int seconds = 45900}) =>
    Task(id: name, name: name, secondsByDay: {'2026-10-01': seconds});

Photo _photo(int i) => Photo(
  taskId: 't',
  taskName: 'Task 0',
  dayKey: '2026-10-01',
  timestamp: 1000 + i,
  sessionSeconds: 60,
  photoUrl: 'https://x/$i.jpg',
  storagePath: 'p',
);

Friendship _friendship({bool accepted = true, String requestedBy = me}) =>
    Friendship(
  id: Friendship.pairId(me, them),
  users: [me, them]..sort(),
  requestedBy: requestedBy,
  status: accepted ? FriendshipStatus.accepted : FriendshipStatus.pending,
  profiles: const {
    them: FriendIdentity(username: 'cass', displayName: 'Cass'),
  },
);

Post _milestone(int i, {bool photo = true}) => MilestonePost(
  id: 'm$i',
  authorUid: them,
  author: const PostAuthor(username: 'cass', displayName: 'Cass'),
  createdAt: DateTime(2026, 10, i + 1),
  caption: null,
  photos: photo
      ? [PostPhoto(url: 'https://x/m$i.jpg', storagePath: 'p')]
      : const [],
  taskName: 'Piano',
  milestoneHours: 20,
  totalHours: 20,
);

Post _session(int i, {bool photo = true}) => SessionPost(
  id: 's$i',
  authorUid: them,
  author: const PostAuthor(username: 'cass', displayName: 'Cass'),
  createdAt: DateTime(2026, 9, i + 1),
  caption: null,
  photos: photo
      ? [PostPhoto(url: 'https://x/s$i.jpg', storagePath: 'p')]
      : const [],
  taskName: 'Piano',
  sessionSeconds: 3600,
);

class _FakeTasks implements TasksRepository {

  @override
  Future<void> rename(String taskId, String name) async {}
  _FakeTasks(this.tasks);
  final List<Task> tasks;
  @override
  Future<List<Task>> fetchAll() async => tasks;
  @override
  Future<void> delete(String taskId) async {}
  @override
  Future<Task> create(String name) async => throw UnimplementedError();
  @override
  Future<void> save(Task task) async {}
}

void _asThirteenPro(WidgetTester tester) {
  tester.view.physicalSize = const Size(w13 * 3, h13 * 3);
  tester.view.devicePixelRatio = 3.0;
  tester.view.padding = const FakeViewPadding(
    top: top13 * 3,
    bottom: kRefBottomInset * 3,
  );
  addTearDown(tester.view.reset);
}

void _ignoreFirebaseAbsence() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exception.toString().contains('No Firebase App')) return;
    previous?.call(details);
  };
  addTearDown(() => FlutterError.onError = previous);
}

void expectNoOverflow(WidgetTester tester) {
  final thrown = <Object>[];
  for (Object? e = tester.takeException(); e != null; e = tester.takeException()) {
    thrown.add(e);
  }
  expect(thrown.where((e) => e.toString().contains('overflowed')), isEmpty);
}

void main() {
  Future<void> pumpTheirs(
    WidgetTester tester, {
    bool friends = true,
    bool requested = false,
    bool incoming = false,
    _FakeActions? actions,
    List<Post> posts = const [],
    List<String> friendUids = const ['a', 'b'],
    List<Block> blocks = const [],
    double textScale = 1.0,
    DateTime? since,
    Size screen = const Size(w13, h13),
    PublicProfile? published = const PublicProfile(
      uid: them,
      handle: 'cass',
      displayName: 'Cass',
      hours: 41,
    ),
  }) async {
    // Unmount anything a previous pump left behind: a ProviderScope
    // cannot change how many overrides it has.
    await tester.pumpWidget(const SizedBox.shrink());
    _asThirteenPro(tester);
    if (screen.width != w13) {
      // An SE: no notch, no home bar.
      tester.view.physicalSize = screen * 3;
      tester.view.padding = const FakeViewPadding(top: 20 * 3);
    }
    final before = photoImageProviderFactory;
    photoImageProviderFactory = (_) => MemoryImage(tinyPng);
    addTearDown(() => photoImageProviderFactory = before);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUidProvider.overrideWithValue(me),
          friendshipsProvider.overrideWith(
            (ref) => Stream.value(
              friends
                  ? [_friendship()]
                  : requested
                  ? [_friendship(accepted: false)]
                  : incoming
                  ? [_friendship(accepted: false, requestedBy: them)]
                  : const [],
            ),
          ),
          blockedAccountsProvider.overrideWith((ref) => Stream.value(blocks)),
          publicProfileProvider.overrideWith((ref, uid) async => published),
          profilePostsProvider.overrideWith((ref, uid) async => posts),
          friendUidsProvider.overrideWith((ref, uid) async => friendUids),
          friendSinceReaderProvider.overrideWithValue((uid) async => since),
          if (actions != null) profileActionsProvider.overrideWithValue(actions),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const OtherProfileScreen(uid: them),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The personal Profile, pinned: one task and a strip, in the shell.
  Future<void> pumpMine(
    WidgetTester tester, {
    double textScale = 1.0,
    int taskSeconds = 45900,
  }) async {
    // Unmount anything a previous pump left behind: a ProviderScope
    // cannot change how many overrides it has.
    await tester.pumpWidget(const SizedBox.shrink());
    _asThirteenPro(tester);
    _ignoreFirebaseAbsence();
    final before = photoImageProviderFactory;
    photoImageProviderFactory = (_) => MemoryImage(tinyPng);
    addTearDown(() => photoImageProviderFactory = before);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUidProvider.overrideWithValue(me),
          tasksRepositoryProvider.overrideWithValue(
            _FakeTasks([_task('Task 0', seconds: taskSeconds)]),
          ),
          currentProfileProvider.overrideWith(
            (ref) async =>
                const Profile(uid: me, username: 'tanaka', displayName: 'T'),
          ),
          galleryPreviewProvider.overrideWith((ref) async => const <Photo>[]),
          collagesListProvider.overrideWith((ref) async => const <Collage>[]),
          milestoneStripProvider.overrideWith(
            (ref) async => [
              for (var i = 0; i < 2; i++)
                MilestoneStripEntry(
                  task: _task('Task 0'),
                  bandHours: 20,
                  photo: _photo(i),
                  crossedAt: 1000 + i,
                  detail: const BandDetail(collage: null, photos: []),
                ),
            ],
          ),
          friendshipsProvider.overrideWith(
            (ref) => Stream.value(const <Friendship>[]),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: const ProfileScreen(),
            bottomNavigationBar: const SizedBox(
              height: kTabBarHeight + kRefBottomInset,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('the first screen', () {
    testWidgets('the hero stands where my own Profile\'s does', (
      tester,
    ) async {
      await pumpMine(tester);
      final mineRing = tester.getRect(find.byType(ProgressRing).first);
      final mineName = tester.getRect(find.text('tanaka'));
      final mineLine = tester.getRect(find.textContaining('to your next milestone'));

      await pumpTheirs(tester, posts: [_milestone(0), _session(0)]);
      final ring = tester.getRect(find.byType(ProgressRing).first);
      final name = tester.getRect(find.text('cass'));
      final line = tester.getRect(find.text('Friends'));
      expect(ring.top, closeTo(mineRing.top, 0.5));
      expect(ring.size, mineRing.size);
      expect(name.top, closeTo(mineName.top, 0.5));
      // "Friends" stands on the line my milestone countdown does.
      expect(line.top, closeTo(mineLine.top, 0.5));
    });

    testWidgets('a friend: the figures, the rule, a month\'s line and its first row are on the first screen', (
      tester,
    ) async {
      await pumpTheirs(
        tester,
        since: DateTime(2026, 11, 9),
        posts: [_milestone(0), _milestone(1), _session(0)],
      );
      // No More, no friends line, no filter: it is somebody else's page.
      expect(find.text('More'), findsNothing);
      expect(find.byKey(kFriendsLineKey), findsNothing);
      expect(find.byKey(kCalendarControlKey), findsNothing);
      expect(find.byType(ProfileHeading), findsNothing);
      // The design's own numbers, on its canvas (390 wide, 47 of inset).
      final since = tester.getRect(find.text('Friends since November'));
      expect(tester.getRect(find.text('cass')).top, closeTo(235, 4));
      expect(since.top, closeTo(262, 5));
      expect(tester.widget<Text>(find.text('Friends since November')).style!.fontSize, closeTo(13, 0.2));
      final figures = tester.getRect(find.byType(ProfileStat).first);
      expect(figures.top, closeTo(293, 8));
      final month = tester.getRect(find.text('October 2026'));
      expect(month.top, closeTo(374, 10));
      expect(month.left, closeTo(24, 0.5));
      final first = tester.getRect(find.byType(WorkMomentTile).first);
      expect(first.top, closeTo(402, 12));
      expect(first.bottom, lessThan(fold13));
      // hours · milestones · finished, left to right.
      final xs = [
        for (final l in ['hours', 'milestones', 'finished'])
          tester.getCenter(find.descendant(of: find.byType(ProfileStat), matching: find.text(l))).dx,
      ];
      expect(xs, [...xs]..sort());
      expectNoOverflow(tester);
    });

    testWidgets('the actions stand on the tab bar\'s own three slots', (
      tester,
    ) async {
      // The real bar, measured, then the profile's.
      tester.view.physicalSize = const Size(w13 * 3, h13 * 3);
      tester.view.devicePixelRatio = 3.0;
      tester.view.padding = const FakeViewPadding(
        top: top13 * 3,
        bottom: kRefBottomInset * 3,
      );
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: const SizedBox.expand(),
            bottomNavigationBar: TextTabBar(currentIndex: 2, onSelect: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final tabBar = tester.getRect(find.byType(TextTabBar));
      final tabs = {
        for (final label in ['Home', 'Posts', 'Profile'])
          label: tester.getRect(find.text(label).hitTestable()).center,
      };

      await pumpTheirs(tester, posts: [_milestone(0)]);
      final bar = tester.getRect(find.byType(ProfileActionBar));
      expect(bar.top, closeTo(tabBar.top, 0.5));
      expect(bar.bottom, closeTo(tabBar.bottom, 0.5));
      expect(bar.height, closeTo(tabBar.height, 0.5));

      for (final (label, tab) in [
        ('Remove', 'Home'),
        ('Back', 'Posts'),
        ('Block', 'Profile'),
      ]) {
        final slot = tester.getRect(find.text(label).hitTestable()).center;
        expect(slot.dx, closeTo(tabs[tab]!.dx, 0.5), reason: '$label x');
        expect(slot.dy, closeTo(tabs[tab]!.dy, 0.5), reason: '$label y');
        final style = tester.widget<Text>(find.text(label).hitTestable()).style;
        expect(style?.fontSize, ProfileActionBar.labelSize);
        expect(style?.fontWeight, FontWeight.w500);
        expect(style?.color, const Color(0xFF6E6E6E));
      }
      // Nothing here is selected, so nothing is underlined.
      expect(
        find.descendant(
          of: find.byType(ProfileActionBar),
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.decoration != null,
          ),
        ),
        findsNothing,
      );
    });

    testWidgets('Back is always the middle slot, whatever the state', (
      tester,
    ) async {
      Offset backCentre() => tester.getRect(find.text('Back').hitTestable()).center;

      await pumpTheirs(tester, posts: [_milestone(0)]);
      final centre = backCentre();
      expect(find.text('Remove'), findsOneWidget);
      expect(find.text('Block'), findsOneWidget);

      // A stranger: no Remove, Block still on the right, Back unmoved.
      await pumpTheirs(tester, friends: false);
      expect(find.text('Remove'), findsNothing);
      expect(find.text('Block'), findsOneWidget);
      expect(backCentre(), centre);

      // Someone I blocked: neither, and Unblock is in the status line.
      await pumpTheirs(
        tester,
        friends: false,
        blocks: const [
          Block(blocker: me, blocked: them, username: 'cass', displayName: 'Cass'),
        ],
      );
      expect(find.text('Remove'), findsNothing);
      expect(find.text('Block'), findsNothing);
      expect(find.text('Unblock'), findsOneWidget);
      expect(backCentre(), centre);
    });

    testWidgets('the status sits in the subtitle\'s slot, at its size', (
      tester,
    ) async {
      await pumpTheirs(tester, posts: [_milestone(0)]);
      final scale = figmaScale(
        tester.element(find.byType(OtherProfileScreen)),
      );
      final handle = tester.getRect(find.text('cass'));
      final status = tester.getRect(find.text('Friends').first);
      expect(
        status.top - handle.bottom,
        closeTo(kProfileHandleToSubline * scale, 0.5),
      );
      final text = tester.widget<Text>(find.text('Friends').first);
      expect(text.style?.fontSize, closeTo(13 * scale, 0.01));
      // A state, not an offer: grey, and nothing happens when it is tapped.
      expect(text.style?.color, const Color(0xFF6E6E6E));
    });

    testWidgets('the line states, and the bar offers', (tester) async {
      await pumpTheirs(tester, friends: false);
      // Nothing to report about a stranger, so the line says nothing —
      // and keeps its height, so nothing below it moves.
      expect(find.text('Add'), findsOneWidget);
      expect(
        tester.getRect(find.text('Add')).center.dy,
        greaterThan(700),
        reason: 'in the bar, not in the hero',
      );
    });

    testWidgets('a stranger gets a compact page, top-anchored', (
      tester,
    ) async {
      await pumpTheirs(tester, friends: false);
      final scale = figmaScale(
        tester.element(find.byType(OtherProfileScreen)),
      );
      // Nothing of theirs, so nothing to reach for: no sections, and the
      // hero at its fixed gap rather than stretched toward a line that
      // has nothing to land on it.
      expect(find.byType(ProfileHeading), findsNothing);
      final handle = tester.getRect(find.text('cass'));
      final emblem = tester.getRect(find.byType(ProgressRing));
      expect(
        handle.top - emblem.bottom,
        closeTo(kProfileHeroGapMin * scale, 0.5),
        reason: 'the hero is fixed, not stretched',
      );
      // The invitation, and then nothing until the fold: the slack is at
      // the foot, not spread through the page.
      expect(
        find.text('Add each other as friends to see posts and milestones.'),
        findsOneWidget,
      );
      // The invitation sits in the top half: the slack is at the foot,
      // not spread through the page.
      expect(
        tester
            .getRect(
              find.text('Add each other as friends to see posts and milestones.'),
            )
            .bottom,
        lessThan(fold13 / 2),
      );
    });
  });

  group('the subtitle', () {
    for (final ts in [0.824, 1.0, 1.235]) {
      testWidgets('the longest realistic line stays one line at $ts', (
        tester,
      ) async {
        // 19h 59m is the longest the figure can be before the next
        // milestone arrives.
        await pumpMine(tester, textScale: ts, taskSeconds: 1 * 60);
        final line = find.textContaining('to your next milestone');
        expect(line, findsOneWidget);
        final rect = tester.getRect(line);
        expect(find.textContaining('19h 59m'), findsOneWidget);
        // One line: its height is a single line box, not two.
        final context = tester.element(find.byType(ProfileScreen));
        final oneLine = lineHeightOf(
          context,
          Theme.of(context).textTheme.bodyMedium,
          13,
        );
        expect(rect.height, lessThan(oneLine * 1.6), reason: 'wrapped at $ts');
        // And it is inside the gutter.
        final scale = figmaScale(context);
        expect(rect.left, greaterThanOrEqualTo(kProfileGutter * scale - 0.5));
      });
    }
  });

  group('the friendship, in the bar', () {
    testWidgets('each state offers and says the right thing', (tester) async {
      Future<void> check(
        String? slot,
        String line, {
        bool friends = false,
        bool requested = false,
        bool incoming = false,
        List<Block> blocks = const [],
      }) async {
        await pumpTheirs(
          tester,
          friends: friends,
          requested: requested,
          incoming: incoming,
          blocks: blocks,
        );
        // The bar's three slots, left to right.
        final bar = find.byType(ProfileActionBar);
        for (final label in ['Add', 'Accept', 'Remove']) {
          expect(
            find.descendant(of: bar, matching: find.text(label).hitTestable()),
            label == slot ? findsOneWidget : findsNothing,
            reason: '$label for "$line"',
          );
        }
        expect(find.text('Back').hitTestable(), findsOneWidget);
        // And the line under the handle.
        final hero = find.byType(ProgressRing);
        expect(hero, findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(OtherProfileScreen),
            matching: find.text(line),
          ),
          findsWidgets,
          reason: 'the line should read "$line"',
        );
      }

      await check('Add', '');
      await check('Remove', 'Friends', friends: true);
      await check(null, 'Requested', requested: true);
      await check('Accept', 'Wants to be friends', incoming: true);
      await check(
        null,
        'Unblock',
        blocks: const [
          Block(blocker: me, blocked: them, username: 'cass', displayName: 'Cass'),
        ],
      );
    });

    testWidgets('Add answers in place, and nothing moves', (tester) async {
      final acts = _FakeActions();
      await pumpTheirs(tester, friends: false, actions: acts);
      final before = {
        'handle': tester.getRect(find.text('cass')),
        'stats': tester.getRect(find.byType(ProfileStat).first),
        'back': tester.getRect(find.text('Back').hitTestable()),
      };

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      // Sent by uid, once, with no confirm in the way.
      expect(acts.added, hasLength(1));
      expect(acts.added.single.uid, them);
      // The slot empties and the line answers, in place.
      expect(find.text('Add'), findsNothing);
      expect(find.text('Requested'), findsOneWidget);
      expect(tester.getRect(find.text('cass')), before['handle']);
      expect(tester.getRect(find.byType(ProfileStat).first), before['stats']);
      expect(tester.getRect(find.text('Back').hitTestable()), before['back']);
    });

    testWidgets('a double tap on Add sends one request', (tester) async {
      final acts = _FakeActions();
      await pumpTheirs(tester, friends: false, actions: acts);
      final slot = tester.getRect(find.text('Add')).center;
      await tester.tapAt(slot);
      await tester.pump();
      await tester.tapAt(slot);
      await tester.pumpAndSettle();
      expect(acts.added, hasLength(1));
    });

    testWidgets('Accept answers in place too', (tester) async {
      final acts = _FakeActions();
      await pumpTheirs(tester, friends: false, incoming: true, actions: acts);
      final handle = tester.getRect(find.text('cass'));
      await tester.tap(find.text('Accept'));
      await tester.pumpAndSettle();
      expect(acts.accepted, hasLength(1));
      expect(find.text('Remove'), findsOneWidget);
      expect(find.text('Friends'), findsWidgets);
      expect(tester.getRect(find.text('cass')), handle);
    });

    testWidgets('Remove still asks first', (tester) async {
      final acts = _FakeActions();
      await pumpTheirs(tester, friends: true, actions: acts);
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(find.text('Remove cass?'), findsOneWidget);
      expect(acts.removed, isEmpty);
      await tester.tap(find.text('Back').hitTestable());
      await tester.pumpAndSettle();
      expect(acts.removed, isEmpty);
    });
  });

  group('their shared work', () {
    testWidgets('three across, 3:4, 8 apart, gutter to gutter — the grid of my own Profile', (tester) async {
      await pumpTheirs(
        tester,
        posts: [
          _milestone(0),
          _milestone(1),
          for (var i = 2; i < 6; i++) _session(i),
        ],
      );
      final scale = figmaScale(tester.element(find.byType(OtherProfileScreen)));
      // October: two milestones, newest first. September: four photos.
      final a = tester.getRect(find.byKey(const ValueKey('friend-tile-m1-0')));
      final b = tester.getRect(find.byKey(const ValueKey('friend-tile-m0-1')));
      expect(a.left, closeTo(kProfileGutter * scale, 0.5));
      expect(b.left - a.right, closeTo(8, 0.5));
      expect(a.width / a.height, closeTo(3 / 4, 0.001));
      expect(b.size.width, closeTo(a.size.width, 0.01));
      // A short row is not stretched to fill.
      expect(b.right, lessThan(w13 - kProfileGutter * scale - a.width));

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('friend-tile-s2-3')),
        150,
        scrollable: find.descendant(of: find.byKey(kOtherProfileScrollKey), matching: find.byType(Scrollable)).first,
      );
      await tester.pumpAndSettle();
      final row = [
        for (final (i, id) in ['s5', 's4', 's3'].indexed)
          tester.getRect(find.byKey(ValueKey('friend-tile-$id-$i'))),
      ];
      expect(row.first.left, closeTo(kProfileGutter * scale, 0.5));
      expect(row.last.right, closeTo(w13 - kProfileGutter * scale, 0.5));
      for (final r in row) {
        expect(r.top, closeTo(row.first.top, 0.01));
        expect(r.size.width, closeTo(a.size.width, 0.01));
        expect(r.size.height, closeTo(a.size.height, 0.01));
      }
      final fourth = tester.getRect(find.byKey(const ValueKey('friend-tile-s2-3')));
      expect(fourth.top - row.first.bottom, closeTo(8, 0.5));
      expect(fourth.left, closeTo(row.first.left, 0.5));
      expect(find.text('4 photos'), findsOneWidget);
      expectNoOverflow(tester);
    });

    testWidgets('a tile opens its post', (tester) async {
      await pumpTheirs(tester, posts: [_session(0)]);
      await tester.tap(find.byKey(const ValueKey('friend-tile-s0-0')));
      await tester.pumpAndSettle();
      expect(find.byType(SinglePostScreen), findsOneWidget);
    });

    testWidgets('a friend who has shared nothing: one quiet line', (tester) async {
      await pumpTheirs(tester);
      expect(find.text(kNothingShared), findsOneWidget);
      expect(find.byKey(kOtherProfileGridKey), findsNothing);
    });

    testWidgets('the last row clears the bar', (tester) async {
      await pumpTheirs(tester, posts: [for (var i = 0; i < 20; i++) _session(i)]);
      final scrollable = find.descendant(of: find.byKey(kOtherProfileScrollKey), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(find.byKey(const ValueKey('friend-tile-s0-19')), 300, scrollable: scrollable);
      await tester.drag(scrollable, const Offset(0, -2000));
      await tester.pumpAndSettle();
      final last = tester.getRect(find.byKey(const ValueKey('friend-tile-s0-19')));
      final bar = tester.getRect(find.byType(ProfileActionBar));
      expect(last.bottom, lessThan(bar.top));
      expectNoOverflow(tester);
    });
  });

  group('two phones, three text sizes: a friend with everything shared', () {
    final finished = FinishedPost(
      id: 'f0',
      authorUid: them,
      author: const PostAuthor(username: 'cass', displayName: 'Cass'),
      createdAt: DateTime(2026, 10, 20),
      caption: null,
      photos: const [
        PostPhoto(url: 'https://x/f0a.jpg', storagePath: 'p'),
        PostPhoto(url: 'https://x/f0b.jpg', storagePath: 'p'),
      ],
      taskName: 'Learning the whole of the Goldberg Variations',
      totalSeconds: 27780,
    );
    for (final (name, screen) in [('SE 1st gen', Size(320, 568)), ('SE 3rd gen', Size(375, 667)), ('13 Pro', Size(w13, h13))]) {
      for (final ts in [0.824, 1.0, 1.235]) {
        testWidgets('$name at $ts', (tester) async {
          await pumpTheirs(
            tester,
            screen: screen,
            textScale: ts,
            since: DateTime(2026, 9, 9),
            posts: [finished, _milestone(0), _milestone(1, photo: false), _session(0), _session(1)],
          );
          expectNoOverflow(tester);
          final order = [
            tester.getRect(find.byType(ProgressRing).first),
            tester.getRect(find.text('cass')),
            tester.getRect(find.text('Friends since September')),
            tester.getRect(find.byType(ProfileStat).first),
          ];
          for (var i = 1; i < order.length; i++) {
            expect(order[i].top, greaterThanOrEqualTo(order[i - 1].bottom - 0.5), reason: 'row $i');
          }
          final labels = [
            for (final l in ['hours', 'milestones', 'finished'])
              tester.getRect(find.descendant(of: find.byType(ProfileStat), matching: find.text(l))),
          ];
          expect(labels[1].left, greaterThan(labels[0].right));
          expect(labels[2].left, greaterThan(labels[1].right));
          expect(labels[2].right, lessThanOrEqualTo(screen.width));

          final scrollable = find.descendant(of: find.byKey(kOtherProfileScrollKey), matching: find.byType(Scrollable)).first;
          final f = find.byKey(const ValueKey('friend-tile-f0-0'));
          await tester.scrollUntilVisible(f, 100, scrollable: scrollable);
          await tester.pumpAndSettle();
          // October: finished, then the two milestones — one row of three.
          final row = [
            tester.getRect(f),
            tester.getRect(find.byKey(const ValueKey('friend-tile-m1-1'))),
            tester.getRect(find.byKey(const ValueKey('friend-tile-m0-2'))),
          ];
          expect(row[2].top, closeTo(row[0].top, 0.01));
          expect(row[2].right, lessThanOrEqualTo(screen.width));
          expect(row[0].width / row[0].height, closeTo(3 / 4, 0.001));
          final summary = tester.getRect(find.text('1 finished · 2 milestones'));
          expect(summary.left, greaterThan(tester.getRect(find.text('October 2026')).right));
          // The finished tile: its ring, its words, inside it.
          expect(find.descendant(of: f, matching: find.text('7h')), findsOneWidget);
          final box = row[0];
          for (final words in ['Finished', 'Learning the whole of the Goldberg Variations']) {
            final r = tester.getRect(find.descendant(of: f, matching: find.text(words)));
            expect(r.left, greaterThanOrEqualTo(box.left));
            expect(r.right, lessThanOrEqualTo(box.right + 0.01));
            expect(r.bottom, lessThanOrEqualTo(box.bottom + 0.01));
          }
          // A milestone post with no photos at all: still its tile.
          final bare = find.byKey(const ValueKey('friend-tile-m1-1'));
          expect(find.descendant(of: bare, matching: find.text('20 hours')), findsOneWidget);
          await tester.scrollUntilVisible(find.byKey(const ValueKey('friend-tile-s0-1')), 100, scrollable: scrollable);
          await tester.pumpAndSettle();
          expect(find.text('2 photos'), findsOneWidget);
          expectNoOverflow(tester);
        });
      }
    }
  });

  group('whatever the text size', () {
    for (final ts in [0.824, 1.0, 1.235]) {
      for (final (name, friends, posts) in [
        ('a friend with posts', true, [0, 1, 2]),
        ('a friend with nothing to show', true, <int>[]),
        ('a stranger', false, <int>[]),
      ]) {
        testWidgets('$name at textScale $ts', (tester) async {
          await pumpTheirs(
            tester,
            friends: friends,
            textScale: ts,
            posts: [
              for (final i in posts)
                if (i.isEven) _milestone(i) else _session(i),
            ],
          );
          expectNoOverflow(tester);
          final scale = figmaScale(
            tester.element(find.byType(OtherProfileScreen)),
          );

          // THE VOID GUARD: every gap the page actually renders, on this
          // data, at this text size.
          final ordered = <(String, Rect)>[
            ('handle', tester.getRect(find.text('cass'))),
            // The line under the handle, which keeps its box even when it
            // has nothing to say.
            ('status', tester.getRect(find.text(friends ? 'Friends' : '').first)),
            // The stats block as one element — the figure and its label
            // are a unit, and the gap being guarded is the hero's.
            ('stats', tester.getRect(find.byType(ProfileStat).first)),
          ];
          for (var i = 0; i < ordered.length - 1; i++) {
            final gap = ordered[i + 1].$2.top - ordered[i].$2.bottom;
            expect(
              gap,
              greaterThan(-0.01),
              reason: '"${ordered[i].$1}" overlaps "${ordered[i + 1].$1}" '
                  '($name, $ts)',
            );
            expect(
              gap,
              lessThanOrEqualTo(kProfileHeroGapMax * scale + 0.01),
              reason: 'a void of $gap after "${ordered[i].$1}" ($name, $ts)',
            );
          }
        });
      }
    }
  });
}

/// What the profile asked for, without a Firestore in the way.
class _FakeActions implements ProfileActions {
  final added = <({String uid, String handle})>[];
  final accepted = <String>[];
  final removed = <String>[];
  final blocked = <String>[];

  @override
  Future<void> addFriend(String uid, {String handle = ''}) async =>
      added.add((uid: uid, handle: handle));
  @override
  Future<void> acceptRequest(String pairId) async => accepted.add(pairId);
  @override
  Future<void> removeFriend(String pairId) async => removed.add(pairId);
  @override
  Future<void> block({
    required String uid,
    required String handle,
    required String displayName,
  }) async => blocked.add(uid);
  @override
  Future<void> unblock(String uid) async {}
}
