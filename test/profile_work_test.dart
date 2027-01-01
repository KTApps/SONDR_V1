import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/features/auth/account_screen.dart';
import 'package:sondr/features/auth/auth_repository.dart';
import 'package:sondr/features/auth/legal_lines.dart';
import 'package:sondr/features/auth/models/profile.dart';
import 'package:sondr/features/auth/profile_repository.dart';
import 'package:sondr/features/feed/firebase_share_backend.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/widgets/milestone_card.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/friends_screen.dart';
import 'package:sondr/features/friends/models/friendship.dart';
import 'package:sondr/features/history/calendar_filter.dart';
import 'package:sondr/features/notifications/notifications_repository.dart';
import 'package:sondr/features/photos/models/collage.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/photos/work_viewer.dart';
import 'package:sondr/features/photos/your_work.dart';
import 'package:sondr/features/photos/your_work_screen.dart';
import 'package:sondr/features/profile/friends_line.dart';
import 'package:sondr/features/profile/profile_screen.dart';
import 'package:sondr/features/shell/main_shell.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/shared/cached_photo.dart';
import 'package:sondr/shared/ring/progress_ring.dart';

import 'tiny_png.dart';

/// Build 123: Profile is your work.
///
/// The Friends, Milestones and In progress sections are gone. Under the
/// milestone line there is a friends line; the figures are hours,
/// milestones and finished; More is a word in the top corner; and under a
/// hairline is everything made, as one grid — what "Your work" was a page
/// for. A guest's account block sits under the figures.
///
/// Every record here is in a shape that exists today, old ones included:
/// nothing is migrated for this page, it only reads.

typedef _Phone = ({String name, Size size, double top, double bottom});

const _Phone _se1 = (name: 'SE 1st gen', size: Size(320, 568), top: 20, bottom: 0);
const _Phone _se3 = (name: 'SE 2nd/3rd gen', size: Size(375, 667), top: 20, bottom: 0);
const _Phone _pro13 = (name: '13 Pro', size: Size(390, 844), top: 47, bottom: 34);
const _phones = [_se1, _se3, _pro13];
const _textSizes = [0.824, 1.0, 1.235];

/// The shell's tab bar, as the page sees it: its own height and the inset.
const double _tabBar = 40;

class _Tasks implements TasksRepository {
  _Tasks(this.tasks);
  final List<Task> tasks;

  @override
  Future<List<Task>> fetchAll() async => List.of(tasks);

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _Auth implements AuthRepository {
  _Auth(this.user);
  final User? user;

  @override
  User? get currentUser => user;

  @override
  bool get isAnonymous => user?.isAnonymous ?? true;

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _Account implements User {
  @override
  bool get isAnonymous => false;

  @override
  String? get email => 'someone@example.com';

  @override
  String get uid => 'me';

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _Seen implements FriendsSeenStore {
  _Seen([this.at]);
  DateTime? at;
  int writes = 0;

  @override
  Future<DateTime?> read(String uid) async => at;

  @override
  Future<void> write(String uid, DateTime at) async {
    writes++;
    this.at = at;
  }
}

AppNotification _notice(NotificationType type, DateTime at, {String id = 'n'}) =>
    AppNotification(id: '$id-${type.name}', type: type, actorUid: 'bea', actorHandle: 'bea', at: at);

Friendship _friend(String uid) => Friendship(
  id: Friendship.pairId('me', uid),
  users: ['me', uid]..sort(),
  requestedBy: uid,
  status: FriendshipStatus.accepted,
  profiles: {uid: FriendIdentity(username: uid, displayName: '')},
);

void main() {
  // ---- the fixtures: records as they are stored today --------------------

  final hobbit = Task(
    id: 'hobbit',
    name: 'The Hobbit',
    secondsByDay: const {'2026-12-01': 14400, '2026-12-14': 13380},
    finishedAt: DateTime(2026, 12, 14, 21),
  );
  final guitar = Task(
    id: 'guitar',
    name: 'Guitar',
    secondsByDay: const {'2026-11-03': 72000, '2026-12-20': 75600},
  );
  final tasks = [hobbit, guitar];

  Photo photo(String task, DateTime at, {int? milestone, int? shared, String? postId}) => Photo(
    taskId: task,
    taskName: task == 'hobbit' ? 'The Hobbit' : 'Guitar',
    dayKey: '${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}',
    timestamp: at.microsecondsSinceEpoch,
    sessionSeconds: 1800,
    photoUrl: 'https://example.invalid/$task-${at.microsecondsSinceEpoch}.jpg',
    storagePath: 'users/me/photos/$task-${at.microsecondsSinceEpoch}.jpg',
    milestoneHours: milestone,
    sharedAt: shared,
    postId: postId,
  );

  final h1 = photo('hobbit', DateTime(2026, 12, 1, 20));
  final h2 = photo('hobbit', DateTime(2026, 12, 14, 20));
  final g1 = photo('guitar', DateTime(2026, 11, 3, 10), milestone: 20);
  final g2 = photo('guitar', DateTime(2026, 12, 20, 10), milestone: 40);
  // Shared before photos carried a link to their post: a time, and no id.
  final g3 = photo('guitar', DateTime(2027, 1, 2, 10), shared: 1);
  final g4 = photo('guitar', DateTime(2027, 1, 3, 10));
  final photos = [g4, g3, g2, h2, h1, g1];

  final finishedRecord = Collage(
    taskId: 'hobbit',
    milestoneHours: Collage.finishedHours,
    photoIds: [h1.id, h2.id],
    edited: false,
    createdAt: DateTime(2026, 12, 14, 21),
    kind: Collage.kindFinished,
    taskName: 'The Hobbit',
    totalSeconds: 27780,
    days: 14,
    sessions: 9,
  );

  WorkData work({
    List<Photo>? withPhotos,
    List<Collage> collages = const [],
    List<Task>? withTasks,
    Map<String, Post>? posts = const {},
  }) {
    final p = withPhotos ?? photos;
    final t = withTasks ?? tasks;
    return WorkData(
      photos: p,
      milestones: workMilestones(tasks: t, allPhotos: p, collages: collages),
      finished: workFinished(tasks: t, allPhotos: p, collages: collages),
      posts: posts,
    );
  }

  setUp(() {
    final before = photoImageProviderFactory;
    photoImageProviderFactory = (_) => MemoryImage(tinyPng);
    addTearDown(() => photoImageProviderFactory = before);
  });

  late _Seen seen;

  Future<void> pump(
    WidgetTester tester, {
    _Phone phone = _pro13,
    double textScale = 1.0,
    bool guest = false,
    WorkData? data,
    List<Task>? withTasks,
    Profile? profile = const Profile(uid: 'me', username: 'tansilver', displayName: ''),
    int friends = 0,
    List<AppNotification> notices = const [],
    DateTime? notificationsSeenAt,
    DateTime? friendsSeenAt,
    bool inShell = false,
    String? chosen,
  }) async {
    tester.view.physicalSize = phone.size * 3;
    tester.view.devicePixelRatio = 3;
    tester.view.padding = FakeViewPadding(top: phone.top * 3, bottom: phone.bottom * 3);
    addTearDown(tester.view.reset);
    seen = _Seen(friendsSeenAt);
    final page = inShell
        ? const MainShell()
        // A tab screen's body is the screen less the tab bar and the inset.
        : Scaffold(
            body: const ProfileScreen(),
            bottomNavigationBar: SizedBox(height: _tabBar + phone.bottom),
          );
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          currentUidProvider.overrideWithValue('me'),
          isGuestProvider.overrideWithValue(guest),
          authUserProvider.overrideWith((ref) => const Stream<User?>.empty()),
          authRepositoryProvider.overrideWithValue(_Auth(guest ? null : _Account())),
          tasksRepositoryProvider.overrideWithValue(_Tasks(withTasks ?? tasks)),
          currentProfileProvider.overrideWith((ref) async => guest ? null : profile),
          galleryPreviewProvider.overrideWith((ref) async => const <Photo>[]),
          workDataProvider.overrideWith((ref) async => data ?? work(collages: [finishedRecord])),
          if (chosen != null) workFilterProvider.overrideWith(() => _Chosen(chosen)),
          friendshipsProvider.overrideWith(
            (ref) => Stream.value([for (var i = 0; i < friends; i++) _friend('f$i')]),
          ),
          myNotificationsProvider.overrideWith((ref) => Stream.value(notices)),
          notificationsSeenAtProvider.overrideWith((ref) => Stream.value(notificationsSeenAt)),
          friendsSeenStoreProvider.overrideWithValue(seen),
          sharingMilestonesProvider.overrideWithValue(const {}),
          sharingPhotosProvider.overrideWithValue(const {}),
          latestCommentsProvider.overrideWith((ref, id) async => const []),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: page,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  GreyscaleTokens tokens(WidgetTester tester) =>
      GreyscaleTokens.of(tester.element(find.byType(ProfileScreen)));
  Finder tile(Photo p) => find.byKey(ValueKey('work-photo-${p.id}'));
  final finishedTile = find.byKey(const ValueKey('work-finished-hobbit'));
  Finder milestoneTile(int hours) => find.byKey(ValueKey('work-milestone-guitar|$hours'));
  final page = find.byKey(kProfileScrollKey);
  ScrollPosition scroll(WidgetTester tester) =>
      tester.state<ScrollableState>(find.descendant(of: page, matching: find.byType(Scrollable)).first).position;

  void expectNoOverflow(WidgetTester tester) {
    final thrown = <Object>[];
    for (Object? e = tester.takeException(); e != null; e = tester.takeException()) {
      thrown.add(e);
    }
    expect(thrown, isEmpty);
  }

  group('the page, top to bottom', () {
    testWidgets('the three old sections are gone, and so is the page "Your work" was', (tester) async {
      await pump(tester, friends: 2);
      expect(find.text('Friends'), findsNothing);
      expect(find.text('Milestones'), findsNothing);
      expect(find.text('In progress'), findsNothing);
      expect(find.text('day streak'), findsNothing);
      // The account block was the foot of a signed-in page; More is a word
      // in the corner now.
      expect(find.byType(AccountBody), findsNothing);
      expect(find.text('Signed in'), findsNothing);
      expect(find.text('Scroll down to create your account'), findsNothing);
      expectNoOverflow(tester);
    });

    testWidgets('hero, name, milestone line, friends line, figures, hairline, control, months: in that order', (tester) async {
      await pump(tester, friends: 1);
      final emblem = tester.getRect(find.byType(ProgressRing).first);
      final name = tester.getRect(find.text('tansilver'));
      final subline = tester.getRect(find.textContaining('to your next milestone'));
      final friends = tester.getRect(find.text('1 friend'));
      final figures = tester.getRect(find.text('hours'));
      final control = tester.getRect(
        find.descendant(of: find.byKey(kCalendarControlKey), matching: find.byType(Text)),
      );
      final month = tester.getRect(find.text('January 2027'));
      final first = tester.getRect(tile(g4));
      final tops = [emblem.top, name.top, subline.top, friends.top, figures.top, control.top, month.top, first.top];
      expect(tops, [...tops]..sort(), reason: 'each below the last');
      expect(name.top, greaterThanOrEqualTo(emblem.bottom));
      expect(subline.top, greaterThanOrEqualTo(name.bottom));
      expect(friends.top - subline.bottom, closeTo(kProfileSublineToFriends, 0.6));
      expect(friends.center.dx, closeTo(195, 0.6), reason: 'centred');
      // The design's numbers on its own canvas (390 wide, 47 of inset).
      expect(emblem.top, closeTo(93, 0.6));
      expect(name.top, closeTo(235, 4));
      expect(subline.top, closeTo(262, 5));
      expect(friends.top, closeTo(284, 6));
      expect(month.left, closeTo(24, 0.5));
      expectNoOverflow(tester);
    });

    testWidgets('the figures are hours · milestones · finished, from the records there already', (tester) async {
      await pump(tester);
      final labels = ['hours', 'milestones', 'finished'];
      final xs = [for (final l in labels) tester.getCenter(find.text(l)).dx];
      expect(xs, [...xs]..sort());
      final y = tester.getCenter(find.text('hours')).dy;
      for (final l in labels) {
        expect(tester.getCenter(find.text(l)).dy, closeTo(y, 0.5));
        expect(tester.widget<Text>(find.text(l)).style!.color, tokens(tester).textTertiary);
      }
      // The Hobbit: 4h + 3h 43m. Guitar: 20h + 21h. Floored: 48.
      expect(find.text('48'), findsOneWidget);
      // Guitar has crossed 20 and 40.
      expect(find.text('2'), findsOneWidget);
      // One task has a finishedAt.
      expect(find.text('1'), findsOneWidget);
    });

    testWidgets('no task finished: "0 finished" — the field is new, and its absence is not an error', (tester) async {
      final old = [Task(id: 'guitar', name: 'Guitar', secondsByDay: const {'2026-11-03': 3600})];
      await pump(tester, withTasks: old, data: work(withTasks: old, withPhotos: const []));
      expect(find.text('1'), findsOneWidget, reason: 'the hour');
      expect(find.text('hour'), findsOneWidget);
      expect(find.text('0'), findsNWidgets(2), reason: 'milestones and finished');
      expect(find.text(kWorkEmpty), findsOneWidget);
    });

    testWidgets('More: top right, Supporting, textSecondary; the only one on the page', (tester) async {
      await pump(tester);
      final more = find.text(kProfileMore);
      expect(more, findsOneWidget);
      final style = tester.widget<Text>(more).style!;
      // Supporting, on the page's own scale (this canvas is a hair under
      // the reference one).
      expect(style.fontSize, closeTo(13, 0.2));
      expect(style.color, tokens(tester).textSecondary);
      final r = tester.getRect(more);
      expect(390 - r.right, closeTo(24, 0.5));
      expect(r.top, closeTo(47 + kProfileMoreTop, 0.5));
      // Clear of the emblem, and big enough to hit.
      expect(r.bottom, lessThan(tester.getRect(find.byType(ProgressRing).first).top));
      final target = tester.getSize(find.byKey(kProfileMoreKey));
      expect(target.height, greaterThanOrEqualTo(40));
      expect(target.width, greaterThanOrEqualTo(44));
    });

    testWidgets('signed in with no handle yet: the way to set one is still here', (tester) async {
      await pump(tester, profile: const Profile(uid: 'me', username: '', displayName: ''));
      expect(find.byKey(kProfileSetHandleKey), findsOneWidget);
      await pump(tester);
      expect(find.byKey(kProfileSetHandleKey), findsNothing);
    });
  });

  group('the friends line', () {
    test('its words', () {
      expect(friendsLineLabel(0), 'Add friends');
      expect(friendsLineLabel(1), '1 friend');
      expect(friendsLineLabel(2), '2 friends');
      expect(friendsLineLabel(12), '12 friends');
    });

    final t0 = DateTime(2027, 1, 1, 12);
    test('new is a request or an acceptance since Friends was opened; nothing else', () {
      final before = t0.subtract(const Duration(hours: 1));
      final after = t0.add(const Duration(hours: 1));
      bool news(List<AppNotification> items, {DateTime? friends, DateTime? notifications}) =>
          friendsNews(items, friendsSeenAt: friends, notificationsSeenAt: notifications);
      expect(news([_notice(NotificationType.request, after)], friends: t0), isTrue);
      expect(news([_notice(NotificationType.accepted, after)], friends: t0), isTrue);
      expect(news([_notice(NotificationType.request, before)], friends: t0), isFalse);
      for (final other in [
        NotificationType.like,
        NotificationType.comment,
        NotificationType.reply,
        NotificationType.milestone,
        NotificationType.invite,
      ]) {
        expect(news([_notice(other, after)], friends: t0), isFalse, reason: other.name);
      }
      // Looking at the notifications does not clear it: Friends does.
      expect(news([_notice(NotificationType.request, after)], friends: t0, notifications: after.add(const Duration(hours: 1))), isTrue);
      // Never opened Friends on this phone (every account, on the day it
      // updates): what the notifications page had already shown is not new.
      expect(news([_notice(NotificationType.request, before)], notifications: t0), isFalse);
      expect(news([_notice(NotificationType.request, after)], notifications: t0), isTrue);
      expect(news([_notice(NotificationType.request, after)]), isTrue);
      expect(news(const []), isFalse);
      // A notice whose time has not landed is not counted yet.
      expect(
        news([const AppNotification(id: 'x', type: NotificationType.request, actorUid: 'b', actorHandle: 'b', at: null)]),
        isFalse,
      );
    });

    for (final (count, words) in [(0, 'Add friends'), (1, '1 friend'), (12, '12 friends')]) {
      testWidgets('$count: "$words", quiet, no dot', (tester) async {
        await pump(tester, friends: count);
        final line = find.descendant(of: find.byKey(kFriendsLineKey), matching: find.text(words));
        expect(line, findsOneWidget);
        final style = tester.widget<Text>(line).style!;
        // Supporting, on the page's own scale (this canvas is a hair under
      // the reference one).
      expect(style.fontSize, closeTo(13, 0.2));
        expect(style.fontWeight, FontWeight.w400);
        expect(style.color, tokens(tester).textSecondary);
        expect(find.byKey(kFriendsDotKey), findsNothing);
        expect(tester.getCenter(line).dx, closeTo(195, 0.6));
      });
    }

    testWidgets('a request unread: bold, white, a 6pt white dot; the words stay centred with it', (tester) async {
      await pump(
        tester,
        friends: 1,
        notices: [_notice(NotificationType.request, t0.add(const Duration(minutes: 5)))],
        friendsSeenAt: t0,
      );
      final line = find.text('1 friend');
      final style = tester.widget<Text>(line).style!;
      expect(style.fontWeight, FontWeight.w700);
      expect(style.color, tokens(tester).textPrimary);
      final dot = find.byKey(kFriendsDotKey);
      expect(tester.getSize(dot), const Size(6, 6));
      final box = tester.widget<Container>(dot).decoration! as BoxDecoration;
      expect(box.color, tokens(tester).textPrimary);
      expect(box.shape, BoxShape.circle);
      expect(tester.getRect(dot).left - tester.getRect(line).right, closeTo(6, 0.5));
      // The pair, words and dot, is what is centred.
      final pair = tester.getRect(line).expandToInclude(tester.getRect(dot));
      expect(pair.center.dx, closeTo(195, 0.6));
      // Nothing else on the page moved for it.
      final bold = tester.getRect(find.text('hours')).top;
      await pump(tester, friends: 1, friendsSeenAt: t0);
      expect(tester.getRect(find.text('hours')).top, closeTo(bold, 0.01));
    });

    testWidgets('an acceptance lights it too; a like does not', (tester) async {
      await pump(tester, friends: 1, friendsSeenAt: t0, notices: [
        _notice(NotificationType.accepted, t0.add(const Duration(minutes: 1))),
      ]);
      expect(find.byKey(kFriendsDotKey), findsOneWidget);
      await pump(tester, friends: 1, friendsSeenAt: t0, notices: [
        _notice(NotificationType.like, t0.add(const Duration(minutes: 1))),
      ]);
      expect(find.byKey(kFriendsDotKey), findsNothing);
    });

    testWidgets('opening Friends clears it, and it stays cleared', (tester) async {
      await pump(
        tester,
        friends: 1,
        notices: [_notice(NotificationType.request, DateTime.now().subtract(const Duration(minutes: 5)))],
        friendsSeenAt: DateTime.now().subtract(const Duration(hours: 1)),
      );
      expect(find.byKey(kFriendsDotKey), findsOneWidget);
      final container = ProviderScope.containerOf(tester.element(find.byType(ProfileScreen)));
      // What the tap does before it opens the page.
      await container.read(friendsSeenAtProvider.notifier).markSeen();
      await tester.pumpAndSettle();
      expect(find.byKey(kFriendsDotKey), findsNothing);
      expect(seen.writes, 1, reason: 'remembered on the phone, for this account');
      expect(tester.widget<Text>(find.text('1 friend')).style!.fontWeight, FontWeight.w400);
    });

    testWidgets('a tap opens Friends, and coming back the line is quiet', (tester) async {
      await pump(
        tester,
        friends: 1,
        notices: [_notice(NotificationType.accepted, DateTime.now().subtract(const Duration(minutes: 5)))],
        friendsSeenAt: DateTime.now().subtract(const Duration(hours: 1)),
      );
      expect(find.byKey(kFriendsDotKey), findsOneWidget);
      await tester.tap(find.byKey(kFriendsLineKey));
      await tester.pumpAndSettle();
      expect(find.byType(FriendsScreen), findsOneWidget);
      expect(seen.writes, greaterThanOrEqualTo(1));
      Navigator.of(tester.element(find.byType(FriendsScreen))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(FriendsScreen), findsNothing);
      expect(find.byKey(kFriendsDotKey), findsNothing);
    });

    testWidgets('its gaps are its own to be tapped on', (tester) async {
      await pump(tester, friends: 1);
      final target = tester.getRect(find.byKey(kFriendsLineKey));
      final words = tester.getRect(find.text('1 friend'));
      expect(words.top - target.top, closeTo(kProfileSublineToFriends, 0.5));
      expect(target.bottom - words.bottom, closeTo(kProfileFriendsToStats, 0.5));
      expect(target.height, greaterThanOrEqualTo(38));
    });
  });

  group('the story: one grid', () {
    test('a month\'s line: photos · finished · milestones, zero parts left out', () {
      expect(workSummaryLine(photos: 14, finished: 1, milestones: 1), '14 photos · 1 finished · 1 milestone');
      expect(workSummaryLine(photos: 3, finished: 0, milestones: 0), '3 photos');
      expect(workSummaryLine(photos: 1, finished: 0, milestones: 2), '1 photo · 2 milestones');
      expect(workSummaryLine(photos: 0, finished: 2, milestones: 0), '2 finished');
      expect(workSummaryLine(photos: 9, finished: 0, milestones: 1), '9 photos · 1 milestone');
      expect(workSummaryLine(photos: 0, finished: 0, milestones: 0), '');
    });

    test('months newest first; a finished task and a milestone where they happened among the photos', () {
      final d = work(collages: [finishedRecord]);
      final months = workMonths(photos: d.photos, milestones: d.milestones, finished: d.finished, tasks: tasks);
      expect([for (final m in months) m.month], [DateTime(2027, 1), DateTime(2026, 12), DateTime(2026, 11)]);
      String label(WorkItem i) => switch (i) {
        WorkPhotoItem(:final photo) => photo.id,
        WorkMilestoneItem(:final milestone) => 'milestone ${milestone.hours}',
        WorkFinishedItem(:final finished) => 'finished ${finished.taskId}',
      };
      expect(months[0].items.map(label), [g4.id, g3.id]);
      expect(months[0].summary, '2 photos');
      expect(months[1].items.map(label), ['milestone 40', g2.id, 'finished hobbit', h2.id, h1.id]);
      expect(months[1].summary, '3 photos · 1 finished · 1 milestone');
      expect(months[2].items.map(label), ['milestone 20', g1.id]);
      expect(months[2].summary, '1 photo · 1 milestone');
    });

    testWidgets('3 across, 3:4, r13, 8 apart, every tile the same size — photos, a milestone, a finished task', (tester) async {
      await pump(tester);
      await tester.scrollUntilVisible(finishedTile, 200, scrollable: find.descendant(of: page, matching: find.byType(Scrollable)).first);
      await tester.pumpAndSettle();
      final a = tester.getRect(milestoneTile(40));
      final b = tester.getRect(tile(g2));
      final c = tester.getRect(finishedTile);
      // December: milestone 40, g2, The Hobbit finished — one row.
      expect(a.left, closeTo(24, 0.5));
      expect(b.left - a.right, closeTo(8, 0.5));
      expect(c.left - b.right, closeTo(8, 0.5));
      expect(390 - c.right, closeTo(24, 0.5));
      for (final r in [a, b, c]) {
        expect(r.top, closeTo(a.top, 0.01));
        expect(r.width, closeTo(a.width, 0.01));
        expect(r.height, closeTo(a.height, 0.01));
        expect(r.width / r.height, closeTo(3 / 4, 0.001));
      }
      expect(a.width, closeTo(108.7, 0.3));
      for (final f in [milestoneTile(40), tile(g2), finishedTile]) {
        final clip = tester.widget<ClipRRect>(find.descendant(of: f, matching: find.byType(ClipRRect)).first);
        expect(clip.borderRadius, BorderRadius.circular(13));
      }
      // The second row starts 8 under the first.
      final d = tester.getRect(tile(h2));
      expect(d.top - a.bottom, closeTo(8, 0.5));
      expect(d.left, closeTo(24, 0.5));
    });

    testWidgets('a finished task: its collage, a white ring with the hours, its name, "Finished"', (tester) async {
      await pump(tester);
      await tester.scrollUntilVisible(finishedTile, 200, scrollable: find.descendant(of: page, matching: find.byType(Scrollable)).first);
      await tester.pumpAndSettle();
      expect(find.descendant(of: finishedTile, matching: find.text('7h')), findsOneWidget);
      expect(find.descendant(of: finishedTile, matching: find.text('The Hobbit')), findsOneWidget);
      expect(find.descendant(of: finishedTile, matching: find.text('Finished')), findsOneWidget);
      expect(find.descendant(of: finishedTile, matching: find.byKey(kWorkCoverCollageKey)), findsOneWidget);
      final ring = tester.getRect(find.descendant(of: finishedTile, matching: find.byKey(kWorkRingKey)));
      final box = tester.getRect(finishedTile);
      expect(ring.width, closeTo(44, 0.5));
      expect(ring.center.dx, closeTo(box.center.dx, 0.5));
      expect(ring.center.dy - box.top, closeTo(box.height * 0.4, 0.5));
      final name = tester.getRect(find.descendant(of: finishedTile, matching: find.text('The Hobbit')));
      final line = tester.getRect(find.descendant(of: finishedTile, matching: find.text('Finished')));
      expect(name.top, greaterThan(ring.bottom));
      expect(line.top, greaterThanOrEqualTo(name.bottom - 0.5));
      expect(line.bottom, lessThanOrEqualTo(box.bottom));
      expect(find.text('3 photos · 1 finished · 1 milestone'), findsOneWidget);
    });

    testWidgets('a milestone: the ring says "40h", the line "40 hours"', (tester) async {
      await pump(tester);
      await tester.scrollUntilVisible(milestoneTile(40), 200, scrollable: find.descendant(of: page, matching: find.byType(Scrollable)).first);
      expect(find.descendant(of: milestoneTile(40), matching: find.text('40h')), findsOneWidget);
      expect(find.descendant(of: milestoneTile(40), matching: find.text('Guitar')), findsOneWidget);
      expect(find.descendant(of: milestoneTile(40), matching: find.text('40 hours')), findsOneWidget);
    });

    test('the ring of a task finished inside its first hour says minutes', () {
      expect(finishedRingLabel(27780), '7h');
      expect(finishedRingLabel(3600), '1h');
      expect(finishedRingLabel(2580), '43m');
      expect(finishedRingLabel(0), '0m');
    });

    testWidgets('a shared photo keeps the quiet "Shared"; one kept to yourself has none', (tester) async {
      await pump(tester);
      final label = find.descendant(of: tile(g3), matching: find.byKey(kSharedLabelKey));
      expect(label, findsOneWidget);
      expect(tester.widget<Text>(label).style!.fontWeight, FontWeight.w400);
      expect(find.descendant(of: tile(g4), matching: find.byKey(kSharedLabelKey)), findsNothing);
    });

    testWidgets('opening a photo works as Your work did: its viewer, over the page', (tester) async {
      await pump(tester);
      await tester.tap(tile(g4));
      await tester.pumpAndSettle();
      expect(find.byKey(kWorkViewerKey), findsOneWidget);
      expect(find.text('1 of 6'), findsOneWidget);
    });

    testWidgets('holding a photo asks to delete it, as Your work did', (tester) async {
      await pump(tester);
      await tester.longPress(tile(g4));
      await tester.pumpAndSettle();
      expect(find.text(kDeleteWorkPhotoTitle), findsOneWidget);
    });

    testWidgets('a finished task kept to yourself opens as a milestone does: its card, only you, its photos, Share', (tester) async {
      await pump(tester);
      await tester.scrollUntilVisible(finishedTile, 200, scrollable: find.descendant(of: page, matching: find.byType(Scrollable)).first);
      await tester.pumpAndSettle();
      await tester.tap(finishedTile);
      await tester.pumpAndSettle();
      expect(find.byType(WorkFinishedViewer), findsOneWidget);
      final card = tester.widget<MilestoneCard>(find.byType(MilestoneCard));
      expect(card.post, isA<FinishedPost>());
      expect((card.post as FinishedPost).totalSeconds, 27780);
      expect(card.post.taskName, 'The Hobbit');
      expect(card.post.days, 14);
      expect(card.post.sessionCount, 9);
      expect(find.text(kOnlyYou), findsOneWidget);
      expect(find.text('Share'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);
      await tester.tap(find.text(kSeeThePhotos));
      await tester.pumpAndSettle();
      expect(find.byKey(kWorkViewerKey), findsOneWidget);
      expect(find.text('1 of 2'), findsOneWidget);
      expectNoOverflow(tester);
    });

    testWidgets('one already shared opens its post with what friends said; no Share', (tester) async {
      final posted = FinishedPost(
        id: 'fp',
        authorUid: 'me',
        author: const PostAuthor(username: 'tansilver', displayName: ''),
        createdAt: DateTime(2026, 12, 14, 21),
        caption: null,
        photos: [PostPhoto(url: h1.photoUrl, storagePath: '')],
        taskName: 'The Hobbit',
        totalSeconds: 27780,
      );
      final record = Collage(
        taskId: 'hobbit',
        milestoneHours: Collage.finishedHours,
        photoIds: [h1.id, h2.id],
        edited: false,
        createdAt: DateTime(2026, 12, 14, 21),
        kind: Collage.kindFinished,
        taskName: 'The Hobbit',
        totalSeconds: 27780,
        postId: 'fp',
        coverUrl: 'https://example.invalid/cover.jpg',
      );
      await pump(tester, data: work(collages: [record], posts: {'fp': posted}));
      await tester.scrollUntilVisible(finishedTile, 200, scrollable: find.descendant(of: page, matching: find.byType(Scrollable)).first);
      await tester.pumpAndSettle();
      await tester.tap(finishedTile);
      await tester.pumpAndSettle();
      expect(tester.widget<MilestoneCard>(find.byType(MilestoneCard)).post.id, 'fp');
      expect(find.text('Share'), findsNothing);
      expect(find.text(kOnlyYou), findsNothing);
    });

    testWidgets('its task deleted since: still its tile and its photos, and Share is not offered', (tester) async {
      final gone = [guitar];
      await pump(tester, withTasks: gone, data: work(withTasks: gone, collages: [finishedRecord]));
      await tester.scrollUntilVisible(finishedTile, 200, scrollable: find.descendant(of: page, matching: find.byType(Scrollable)).first);
      await tester.pumpAndSettle();
      await tester.tap(finishedTile);
      await tester.pumpAndSettle();
      expect(find.byType(WorkFinishedViewer), findsOneWidget);
      expect(find.text('Share'), findsNothing);
      expect(find.text(kSeeThePhotos), findsOneWidget);
    });

    testWidgets('"All tasks" is the calendar\'s control, right-aligned on the gutter; a task chosen narrows the story', (tester) async {
      await pump(tester);
      final control = find.descendant(of: find.byKey(kCalendarControlKey), matching: find.byType(Text));
      expect(tester.widget<Text>(control).data, 'All tasks');
      expect(tester.widget<Text>(control).style!.color, tokens(tester).textSecondary);
      expect(390 - tester.getRect(control).right, closeTo(24, 0.5));

      await pump(tester, chosen: 'hobbit');
      expect(tester.widget<Text>(control).data, 'The Hobbit');
      expect(tester.widget<Text>(control).style!.fontWeight, FontWeight.w700);
      expect(find.text('January 2027'), findsNothing);
      expect(find.text('November 2026'), findsNothing);
      expect(find.text('December 2026'), findsOneWidget);
      expect(finishedTile, findsOneWidget);
      expect(milestoneTile(40), findsNothing);
      expect(tile(h1), findsOneWidget);
      expect(tile(g2), findsNothing);
      // With a task chosen the line is the task's own, as it was.
      expect(find.text('The Hobbit · 2 photos · 7h 43m'), findsOneWidget);
    });

    testWidgets('a task chosen that has since gone is no choice at all', (tester) async {
      await pump(tester, chosen: 'deleted-long-ago');
      final control = find.descendant(of: find.byKey(kCalendarControlKey), matching: find.byType(Text));
      expect(tester.widget<Text>(control).data, 'All tasks');
      expect(find.text('January 2027'), findsOneWidget);
    });

    testWidgets('nothing made yet: "No photos yet." under the control', (tester) async {
      await pump(tester, data: const WorkData(photos: [], milestones: [], posts: {}));
      expect(find.text(kWorkEmpty), findsOneWidget);
      expect(find.byKey(kCalendarControlKey), findsOneWidget);
    });
  });

  group('what was there before build 123 still reads', () {
    test('a collage record with none of the new fields is a milestone\'s, never a finished task', () {
      final old = Collage.fromMap({
        'taskId': 'guitar',
        'milestoneHours': 20,
        'photoIds': [g1.id],
        'edited': false,
      });
      expect(old.isFinished, isFalse);
      expect(workFinished(tasks: tasks, allPhotos: photos, collages: [old]), isEmpty);
      final ms = workMilestones(tasks: tasks, allPhotos: photos, collages: [old]);
      expect([for (final m in ms) m.hours], [20, 40]);
      expect(ms.first.collage, same(old));
    });

    test('a finished record never reads as a milestone', () {
      final ms = workMilestones(tasks: tasks, allPhotos: photos, collages: [finishedRecord]);
      expect([for (final m in ms) m.task.id], ['guitar', 'guitar']);
      expect(ms.every((m) => m.collage == null), isTrue);
    });

    test('a task with history and no finishedAt: counted in hours and milestones, not in finished', () {
      final old = Task.fromMap('guitar', {
        'name': 'Guitar',
        'secondsByDay': {'2026-11-03': 72000},
      });
      expect(old.finished, isFalse);
      expect(old.milestonesReached, 1);
    });

    test('a finished record with no numbers and no name falls back to the task as it is', () {
      final bare = Collage(
        taskId: 'hobbit',
        milestoneHours: Collage.finishedHours,
        photoIds: const [],
        edited: false,
        createdAt: DateTime(2026, 12, 14, 21),
        kind: Collage.kindFinished,
      );
      final f = workFinished(tasks: tasks, allPhotos: photos, collages: [bare]).single;
      expect(f.taskName, 'The Hobbit');
      expect(f.totalSeconds, 27780);
      expect(f.photos, isEmpty);
    });

    test('a finished record whose task has been deleted still has its place, from what it carries', () {
      final f = workFinished(tasks: [guitar], allPhotos: photos, collages: [finishedRecord]).single;
      expect(f.taskName, 'The Hobbit');
      expect(f.totalSeconds, 27780);
      expect(f.at, DateTime(2026, 12, 14, 21));
    });

    test('a finished record with no time, and a task no longer finished: placed nowhere, so left out', () {
      final timeless = Collage(
        taskId: 'guitar',
        milestoneHours: Collage.finishedHours,
        photoIds: const [],
        edited: false,
        kind: Collage.kindFinished,
      );
      expect(workFinished(tasks: tasks, allPhotos: photos, collages: [timeless]), isEmpty);
    });

    testWidgets('a milestone shared long ago whose photos have all been deleted: its posted cover, its ring, its words', (tester) async {
      // Build 122 keeps the record of a shared milestone with no photos.
      final emptied = Collage(
        taskId: 'guitar',
        milestoneHours: 20,
        photoIds: const [],
        edited: true,
        createdAt: DateTime(2026, 11, 3, 10),
        coverUrl: 'https://example.invalid/cover.jpg',
        thumbUrl: 'https://example.invalid/thumb.jpg',
        postId: 'm20',
      );
      final one = [Task(id: 'guitar', name: 'Guitar', secondsByDay: const {'2026-11-03': 72000})];
      await pump(
        tester,
        withTasks: one,
        data: work(withTasks: one, withPhotos: const [], collages: [emptied], posts: null),
      );
      expect(find.text('November 2026'), findsOneWidget);
      expect(find.text('1 milestone'), findsOneWidget);
      expect(find.descendant(of: milestoneTile(20), matching: find.byKey(kWorkCoverPostedKey)), findsOneWidget);
      expect(find.descendant(of: milestoneTile(20), matching: find.text('20h')), findsOneWidget);
      expect(find.descendant(of: milestoneTile(20), matching: find.text('20 hours')), findsOneWidget);
      expectNoOverflow(tester);
    });

    testWidgets('a milestone with no collage record and no photos at all: the plain tile, still there', (tester) async {
      final one = [Task(id: 'guitar', name: 'Guitar', secondsByDay: const {'2026-11-03': 72000})];
      await pump(tester, withTasks: one, data: work(withTasks: one, withPhotos: const []));
      expect(find.descendant(of: milestoneTile(20), matching: find.byKey(kWorkCoverNoneKey)), findsOneWidget);
      expect(find.descendant(of: milestoneTile(20), matching: find.text('Guitar')), findsOneWidget);
    });

    testWidgets('a milestone with one photo; a photo shared before photos carried a post link', (tester) async {
      final one = [Task(id: 'guitar', name: 'Guitar', secondsByDay: const {'2026-11-03': 72000})];
      await pump(tester, withTasks: one, data: work(withTasks: one, withPhotos: [g3, g1]));
      expect(find.descendant(of: milestoneTile(20), matching: find.byKey(kWorkCoverSingleKey)), findsOneWidget);
      expect(find.descendant(of: tile(g3), matching: find.byKey(kSharedLabelKey)), findsOneWidget);
    });

    testWidgets('the posts not read yet (offline): links are believed, nothing is lost from the page', (tester) async {
      final linked = photo('guitar', DateTime(2027, 1, 4, 10), shared: 1, postId: 'p9');
      await pump(tester, data: work(withPhotos: [linked, ...photos], collages: [finishedRecord], posts: null));
      expect(find.descendant(of: tile(linked), matching: find.byKey(kSharedLabelKey)), findsOneWidget);
      expect(find.text('3 photos'), findsOneWidget);
    });

    testWidgets('a long task name and a 200-hour milestone stay inside their tile at every text size', (tester) async {
      final long = [
        Task(
          id: 'guitar',
          name: 'Learning the whole of the Goldberg Variations',
          secondsByDay: const {'2026-11-03': 720000},
        ),
      ];
      for (final phone in _phones) {
        for (final text in _textSizes) {
          await pump(tester, phone: phone, textScale: text, withTasks: long, data: work(withTasks: long, withPhotos: const []));
          final t = find.byKey(const ValueKey('work-milestone-guitar|200'));
          await tester.scrollUntilVisible(t, 200, scrollable: find.descendant(of: page, matching: find.byType(Scrollable)).first);
          await tester.pumpAndSettle();
          final box = tester.getRect(t);
          for (final f in [
            find.descendant(of: t, matching: find.text('200 hours')),
            find.descendant(of: t, matching: find.text('Learning the whole of the Goldberg Variations')),
          ]) {
            final r = tester.getRect(f);
            expect(r.left, greaterThanOrEqualTo(box.left), reason: '${phone.name} @$text');
            expect(r.right, lessThanOrEqualTo(box.right + 0.01), reason: '${phone.name} @$text');
            expect(r.bottom, lessThanOrEqualTo(box.bottom + 0.01), reason: '${phone.name} @$text');
          }
          final ring = tester.getRect(find.descendant(of: t, matching: find.byKey(kWorkRingKey)));
          final figure = tester.getRect(find.descendant(of: t, matching: find.text('200h')));
          expect(figure.left, greaterThanOrEqualTo(ring.left), reason: '${phone.name} @$text');
          expect(figure.right, lessThanOrEqualTo(ring.right), reason: '${phone.name} @$text');
          final name = tester.getRect(find.descendant(of: t, matching: find.text('Learning the whole of the Goldberg Variations')));
          expect(name.top, greaterThanOrEqualTo(ring.bottom - 0.5), reason: '${phone.name} @$text: words under the ring');
          expectNoOverflow(tester);
        }
      }
    });
  });

  group('three phones, three text sizes', () {
    for (final phone in _phones) {
      for (final text in _textSizes) {
        testWidgets('${phone.name} at $text: nothing overflows, nothing overlaps, three tiles across', (tester) async {
          await pump(tester, phone: phone, textScale: text, friends: 12, notices: [
            _notice(NotificationType.request, DateTime(2027, 1, 1)),
          ]);
          expectNoOverflow(tester);
          final w = phone.size.width;
          final order = [
            tester.getRect(find.text(kProfileMore)),
            tester.getRect(find.byType(ProgressRing).first),
            tester.getRect(find.text('tansilver')),
            tester.getRect(find.textContaining('to your next milestone')),
            tester.getRect(find.text('12 friends')),
            tester.getRect(find.text('48')),
            tester.getRect(find.text('hours')),
          ];
          for (var i = 1; i < order.length; i++) {
            expect(order[i].top, greaterThanOrEqualTo(order[i - 1].bottom - 0.5), reason: 'row $i under row ${i - 1}');
          }
          for (final r in order) {
            expect(r.left, greaterThanOrEqualTo(0));
            expect(r.right, lessThanOrEqualTo(w));
          }
          // The three figures' labels: side by side, not touching.
          final labels = [for (final l in ['hours', 'milestones', 'finished']) tester.getRect(find.text(l))];
          expect(labels[1].left, greaterThan(labels[0].right));
          expect(labels[2].left, greaterThan(labels[1].right));
          expect(labels[2].right, lessThanOrEqualTo(w));
          // The dot rides with the line.
          expect(find.byKey(kFriendsDotKey), findsOneWidget);

          // Down the page: the control, a month's line, and a row of three.
          await tester.scrollUntilVisible(tile(g4), 100, scrollable: find.descendant(of: page, matching: find.byType(Scrollable)).first);
          await tester.pumpAndSettle();
          final month = tester.getRect(find.text('January 2027'));
          final summary = tester.getRect(find.text('2 photos'));
          expect(summary.left, greaterThan(month.right), reason: 'the line and its summary do not touch');
          final a = tester.getRect(tile(g4)), b = tester.getRect(tile(g3));
          expect(a.top, closeTo(b.top, 0.01));
          expect(a.width / a.height, closeTo(3 / 4, 0.001));
          expect(b.left - a.right, closeTo(8, 0.5));
          expect(a.top, greaterThanOrEqualTo(month.bottom));

          await tester.scrollUntilVisible(finishedTile, 100, scrollable: find.descendant(of: page, matching: find.byType(Scrollable)).first);
          await tester.pumpAndSettle();
          final row = [tester.getRect(milestoneTile(40)), tester.getRect(tile(g2)), tester.getRect(finishedTile)];
          expect(row[0].top, closeTo(row[2].top, 0.01), reason: 'three across');
          expect(row[2].right, lessThanOrEqualTo(w));
          final long = tester.getRect(find.text('3 photos · 1 finished · 1 milestone'));
          final december = tester.getRect(find.text('December 2026'));
          expect(long.left, greaterThan(december.right));
          expect(long.right, lessThanOrEqualTo(w));
          expectNoOverflow(tester);
        });

        testWidgets('${phone.name} at $text, a guest: the account block under the figures, above their work', (tester) async {
          await pump(tester, phone: phone, textScale: text, guest: true);
          expectNoOverflow(tester);
          expect(find.text('Scroll down to create your account'), findsNothing);
          final block = find.byType(AccountBody);
          expect(block, findsOneWidget);
          final figures = tester.getRect(find.text('hours'));
          final top = tester.getRect(block).top;
          expect(top, greaterThan(figures.bottom));
          expect(top - figures.bottom, lessThan(80), reason: 'directly under them');
          // The way to an account, its terms, and only the corner's More.
          expect(find.descendant(of: block, matching: find.text('Create account')), findsOneWidget);
          expect(find.descendant(of: block, matching: find.byType(TermsNotice)), findsOneWidget);
          expect(find.descendant(of: block, matching: find.text('More')), findsNothing);
          expect(find.text(kProfileMore), findsOneWidget);
          // Create account is on the first screen at every size.
          final create = tester.getRect(find.text('Create account'));
          expect(create.bottom, lessThanOrEqualTo(phone.size.height - _tabBar - phone.bottom));
          // Their work follows it.
          await tester.scrollUntilVisible(tile(g4), 100, scrollable: find.descendant(of: page, matching: find.byType(Scrollable)).first);
          await tester.pumpAndSettle();
          expect(scroll(tester).pixels, greaterThan(0));
          expect(tile(g4), findsOneWidget);
          expectNoOverflow(tester);
        });
      }
    }

    testWidgets('a signed-in page has no account block; a guest has no email line', (tester) async {
      await pump(tester);
      expect(find.byType(AccountBody), findsNothing);
      await pump(tester, guest: true);
      expect(find.text('Guest account'), findsOneWidget);
      expect(find.text('Signed in'), findsNothing);
    });
  });

  group('what used to open "Your work" opens Profile', () {
    testWidgets('with a task chosen: the filter set, the Profile tab, every page above the shell put away', (tester) async {
      late WidgetRef held;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [currentUidProvider.overrideWithValue('me')],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                held = ref;
                return Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (context) => Scaffold(
                          body: TextButton(
                            onPressed: () => openYourWork(context, ref, taskId: 'guitar'),
                            child: const Text('go'),
                          ),
                        ),
                      ),
                    ),
                    child: const Text('deeper'),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.tap(find.text('deeper'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(held.read(workFilterProvider), 'guitar');
      expect(held.read(selectedTabProvider), kProfileTab);
      expect(find.text('go'), findsNothing, reason: 'back at the shell');
      expect(find.text('deeper'), findsOneWidget);
    });

    testWidgets('with none: all tasks', (tester) async {
      late WidgetRef held;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUidProvider.overrideWithValue('me'),
            workFilterProvider.overrideWith(() => _Chosen('guitar')),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                held = ref;
                return TextButton(
                  onPressed: () => openYourWork(context, ref),
                  child: const Text('go'),
                );
              },
            ),
          ),
        ),
      );
      expect(held.read(workFilterProvider), 'guitar');
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(held.read(workFilterProvider), isNull);
      expect(held.read(selectedTabProvider), 2);
    });
  });
}

class _Chosen extends WorkFilter {
  _Chosen(this.taskId);
  final String? taskId;

  @override
  String? build() => taskId;
}
