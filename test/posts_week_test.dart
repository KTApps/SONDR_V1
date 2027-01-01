import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/features/feed/feed_days.dart';
import 'package:sondr/features/feed/milestone_hints.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/widgets/day_card.dart';
import 'package:sondr/features/feed/widgets/feed_view.dart';
import 'package:sondr/features/feed/widgets/milestone_card.dart';
import 'package:sondr/features/feed/widgets/post_card_chrome.dart';
import 'package:sondr/features/feed/widgets/session_card.dart';
import 'package:sondr/shared/cached_photo.dart';

import 'tiny_png.dart';

/// Posts last a week: a card for each person's each calendar day, the day
/// at the start of the line above it, and every post that was ever written
/// — whatever build wrote it — still drawn.
void main() {
  // A Thursday, mid-afternoon.
  final now = DateTime(2026, 11, 26, 15, 30);
  const cass = PostAuthor(username: 'cass', displayName: 'Cass');
  const tom = PostAuthor(username: 'tom', displayName: 'Tom');

  SessionPost shot(
    String id,
    DateTime at, {
    String author = 'cass-uid',
    PostAuthor who = cass,
    int seconds = 1800,
  }) => SessionPost(
    id: id,
    authorUid: author,
    author: who,
    createdAt: at,
    caption: null,
    photos: [PostPhoto(url: 'https://x/$id.jpg', storagePath: id)],
    taskName: 'Golf',
    sessionSeconds: seconds,
  );

  MilestonePost milestone(String id, DateTime at) => MilestonePost(
    id: id,
    authorUid: 'cass-uid',
    author: cass,
    createdAt: at,
    caption: null,
    taskName: 'Guitar',
    milestoneHours: 20,
    totalHours: 20,
  );

  late ImageProvider Function(String) factoryBefore;
  setUp(() {
    factoryBefore = photoImageProviderFactory;
    photoImageProviderFactory = (_) => MemoryImage(tinyPng);
  });
  tearDown(() => photoImageProviderFactory = factoryBefore);

  group('one card per person per calendar day', () {
    test('the same person on three days is three cards, newest day first', () {
      final items = feedItems([
        shot('tue', DateTime(2026, 11, 24, 9)),
        shot('today-a', DateTime(2026, 11, 26, 8)),
        shot('wed', DateTime(2026, 11, 25, 22)),
        shot('today-b', DateTime(2026, 11, 26, 14)),
      ], now: now).cast<DayItem>();
      expect([for (final d in items) d.key], [
        'day-cass-uid-20261126',
        'day-cass-uid-20261125',
        'day-cass-uid-20261124',
      ]);
      expect([for (final p in items.first.posts) p.id], ['today-b', 'today-a']);
      expect([for (final d in items) d.day], [
        DateTime(2026, 11, 26),
        DateTime(2026, 11, 25),
        DateTime(2026, 11, 24),
      ]);
    });

    test('midnight divides: 23:59 and 00:01 are two cards, though two minutes apart', () {
      final items = feedItems([
        shot('late', DateTime(2026, 11, 25, 23, 59)),
        shot('early', DateTime(2026, 11, 26, 0, 1)),
      ], now: now).cast<DayItem>();
      expect(items.length, 2);
      expect(items[0].posts.single.id, 'early');
      expect(items[1].posts.single.id, 'late');
    });

    test('two people, several days: every card by its newest photo', () {
      final items = feedItems([
        shot('c-today', DateTime(2026, 11, 26, 9)),
        shot('t-today', DateTime(2026, 11, 26, 11), author: 'tom-uid', who: tom),
        shot('c-wed', DateTime(2026, 11, 25, 20)),
        shot('t-wed', DateTime(2026, 11, 25, 7), author: 'tom-uid', who: tom),
      ], now: now);
      expect([for (final i in items) i.key], [
        'day-tom-uid-20261126',
        'day-cass-uid-20261126',
        'day-cass-uid-20261125',
        'day-tom-uid-20261125',
      ]);
    });

    test('a new post moves that person\'s card for today to the top, and leaves their other days', () {
      final before = [
        shot('t-today', DateTime(2026, 11, 26, 11), author: 'tom-uid', who: tom),
        shot('c-today', DateTime(2026, 11, 26, 9)),
        shot('c-wed', DateTime(2026, 11, 25, 20)),
      ];
      expect(feedItems(before, now: now).first.key, 'day-tom-uid-20261126');
      final after = feedItems([...before, shot('c-new', DateTime(2026, 11, 26, 15, 29))], now: now);
      expect([for (final i in after) i.key], [
        'day-cass-uid-20261126',
        'day-tom-uid-20261126',
        'day-cass-uid-20261125',
      ]);
      expect([for (final p in (after.first as DayItem).posts) p.id], ['c-new', 'c-today']);
    });

    test('a post whose server time has not come back is today\'s, and first', () {
      final unstamped = SessionPost(
        id: 'new',
        authorUid: 'cass-uid',
        author: cass,
        createdAt: null,
        caption: null,
        taskName: 'Golf',
        sessionSeconds: 60,
      );
      final items = feedItems([shot('wed', DateTime(2026, 11, 25, 20)), unstamped], now: now).cast<DayItem>();
      expect(items.first.key, 'day-cass-uid-20261126');
      expect(items.first.posts.single.id, 'new');
    });

    test('milestones keep cards of their own, in among the days by time, however old', () {
      final items = feedItems([
        shot('c-today', DateTime(2026, 11, 26, 9)),
        milestone('m-wed', DateTime(2026, 11, 25, 12)),
        shot('c-tue', DateTime(2026, 11, 24, 9)),
        milestone('m-old', DateTime(2026, 6, 1)),
      ], now: now);
      expect([for (final i in items) i.key], [
        'day-cass-uid-20261126',
        'milestone-m-wed',
        'day-cass-uid-20261124',
        'milestone-m-old',
      ]);
    });
  });

  group('the week', () {
    test('seven days to the minute: in at 6d 23h 59m, out at 7d 0h 1m', () {
      final items = feedItems([
        shot('in', now.subtract(const Duration(days: 6, hours: 23, minutes: 59))),
        shot('out', now.subtract(const Duration(days: 7, minutes: 1))),
        shot('long-gone', now.subtract(const Duration(days: 30))),
      ], now: now).cast<DayItem>();
      expect([for (final p in items.single.posts) p.id], ['in']);
    });

    test('the oldest day thins photo by photo as the week passes it', () {
      final lastThursday = [
        shot('morning', DateTime(2026, 11, 19, 9)),
        shot('evening', DateTime(2026, 11, 19, 20)),
      ];
      final items = feedItems(lastThursday, now: now).cast<DayItem>();
      expect([for (final p in items.single.posts) p.id], ['evening']);
      expect(feedItems(lastThursday, now: DateTime(2026, 11, 26, 20, 1)), isEmpty);
    });
  });

  group('the day on the line', () {
    test('Today, Yesterday, then the weekday', () {
      String label(DateTime day) => dayLabel(day, now: now);
      expect(label(DateTime(2026, 11, 26, 0, 1)), 'Today');
      expect(label(DateTime(2026, 11, 25, 23, 59)), 'Yesterday');
      expect(label(DateTime(2026, 11, 24)), 'Tue');
      expect(label(DateTime(2026, 11, 23)), 'Mon');
      expect(label(DateTime(2026, 11, 22)), 'Sun');
      expect(label(DateTime(2026, 11, 21)), 'Sat');
      expect(label(DateTime(2026, 11, 20)), 'Fri');
    });

    test('across midnight: two minutes ago can be Yesterday', () {
      final justAfter = DateTime(2026, 11, 26, 0, 1);
      expect(dayLabel(DateTime(2026, 11, 25, 23, 59), now: justAfter), 'Yesterday');
      expect(dayLabel(DateTime(2026, 11, 26, 0, 0, 30), now: justAfter), 'Today');
      // And today's card becomes Yesterday's when the day turns.
      final card = feedItems([shot('c', DateTime(2026, 11, 26, 23, 50))], now: DateTime(2026, 11, 26, 23, 55)).single as DayItem;
      expect(dayLine(card, now: DateTime(2026, 11, 26, 23, 55)), 'Today · 1 photo · 30m · 5m ago');
      expect(dayLine(card, now: DateTime(2026, 11, 27, 0, 5)), 'Yesterday · 1 photo · 30m');
    });

    test('across the week\'s edge: the same weekday a week back is named, today is Today', () {
      // Last Thursday evening is still inside seven days on Thursday afternoon.
      final items = feedItems([
        shot('last-thu', DateTime(2026, 11, 19, 20)),
        shot('today', DateTime(2026, 11, 26, 9)),
      ], now: now).cast<DayItem>();
      expect([for (final d in items) dayLine(d, now: now)], [
        'Today · 1 photo · 30m · 6h ago',
        'Thu · 1 photo · 30m',
      ]);
    });

    test('across a month and a year', () {
      final newYear = DateTime(2027, 1, 1, 10);
      expect(dayLabel(DateTime(2026, 12, 31, 22), now: newYear), 'Yesterday');
      expect(dayLabel(DateTime(2026, 12, 28), now: newYear), 'Mon');
    });

    test('a clock change does not lose a day: 23 hours before midnight is still Yesterday', () {
      // Counted on the calendar, so the length of the day between is no matter.
      expect(daysBefore(DateTime(2026, 3, 28, 23), now: DateTime(2026, 3, 29, 23)), 1);
      expect(daysBefore(DateTime(2026, 10, 24, 1), now: DateTime(2026, 10, 25, 23)), 1);
      expect(daysBefore(DateTime(2026, 11, 26), now: now), 0);
    });

    test('a milestone\'s line is as it was', () {
      expect(milestoneLine(milestone('m', DateTime(2026, 11, 24, 15, 30)), now: now), 'Guitar · 2d ago');
    });
  });

  Future<void> pumpFeed(
    WidgetTester tester,
    List<Post> posts, {
    double textScale = 1.0,
    Size size = const Size(390, 844),
  }) async {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentUidProvider.overrideWithValue('me'),
        feedNowProvider.overrideWithValue(() => now),
        milestoneHintsProvider.overrideWithValue(MemoryMilestoneHints(const MilestoneHintState(tapped: true))),
      ],
      child: MaterialApp(
        theme: AppTheme.dark(),
        builder: (context, inner) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: inner!,
        ),
        home: Scaffold(body: FeedView(posts: posts)),
      ),
    ));
    await tester.pump();
    await tester.pump();
  }

  group('on the page', () {
    for (final ts in [0.824, 1.0, 1.235]) {
      testWidgets('at textScaler $ts: each day its own card, its line begins with the day', (tester) async {
        await pumpFeed(
          tester,
          [
            shot('today', DateTime(2026, 11, 26, 15, 10)),
            shot('yest-a', DateTime(2026, 11, 25, 20), seconds: 3600),
            shot('yest-b', DateTime(2026, 11, 25, 9), seconds: 5400),
          ],
          textScale: ts,
        );
        expect(find.byType(DayCard), findsNWidgets(2));
        final today = find.text('Today · 1 photo · 30m · 20m ago');
        expect(today, findsOneWidget);
        // Same line, same style as before: only the words grew.
        final style = tester.widget<Text>(today).style!;
        expect(style.fontSize, 12);
        expect(style.fontWeight, FontWeight.w700);
        expect(style.color, GreyscaleTokens.of(tester.element(today)).textSecondary);
        expect(tester.widget<Text>(today).maxLines, 1);
        // On the card's inset, under the name, inside the screen.
        final r = tester.getRect(today);
        expect(r.left, 16 + 18);
        expect(r.right, lessThanOrEqualTo(390 - 16 - 18));
        expect(tester.getRect(find.text('cass').first).bottom, lessThanOrEqualTo(r.top));
        // The header is the 44 it was, and 24 from the card above it.
        expect(tester.getSize(find.byKey(kPostHeaderKey).first).height, greaterThanOrEqualTo(44));
        await tester.drag(find.byType(ListView), const Offset(0, -420));
        await tester.pump();
        expect(find.text('Yesterday · 2 photos · 2h 30m'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('at textScaler $ts on the narrowest phone: the longest line is one line, and fits', (tester) async {
        await pumpFeed(
          tester,
          [
            for (var i = 0; i < 12; i++)
              shot('y$i', DateTime(2026, 11, 25, 8 + i), seconds: 3540),
          ],
          textScale: ts,
          size: const Size(320, 568),
        );
        final line = find.text('Yesterday · 12 photos · 11h 48m');
        expect(line, findsOneWidget);
        final painter = TextPainter(
          text: TextSpan(text: 'Yesterday · 12 photos · 11h 48m', style: tester.widget<Text>(line).style),
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.linear(ts),
          maxLines: 1,
        )..layout();
        expect(painter.width, lessThanOrEqualTo(tester.getSize(line).width + 0.01), reason: 'not cut short');
        expect(tester.takeException(), isNull);
      });
    }
  });

  // Every shape a post has ever been written in, as the documents are
  // stored today. Nothing is migrated: each must read, fall on its day,
  // and draw.
  group('posts from every build, in the week', () {
    Map<String, dynamic> author = {'username': 'ann', 'displayName': 'Ann'};
    final at = DateTime(2026, 11, 24, 18).millisecondsSinceEpoch;

    // ShareJob.document() at 107 (the shape test/rules replays).
    final session107 = {
      'authorUid': 'ann-uid', 'author': author, 'type': 'session', 'createdAt': at, 'caption': 'Range day',
      'photos': [{'url': 'https://x/0.jpg', 'storagePath': 'users/ann-uid/posts/s/0.jpg'}],
      'audience': ['ann-uid', 'me'], 'likeCount': 0, 'commentCount': 0, 'taskName': 'Golf',
      'sessionSeconds': 1800, 'bandSeconds': 5400,
    };
    // Before 112: no band, no photo framing, no audience on the copy read.
    final sessionBefore112 = {
      'authorUid': 'ann-uid', 'author': author, 'type': 'session', 'createdAt': at + 60000, 'caption': null,
      'photos': [{'url': 'https://x/1.jpg', 'storagePath': 'users/ann-uid/posts/s/1.jpg'}],
      'likeCount': 3, 'commentCount': 1, 'taskName': 'Golf', 'sessionSeconds': 2400,
    };
    // The oldest: no type at all, no photos, no counts.
    final sessionBare = {
      'authorUid': 'ann-uid', 'author': author, 'createdAt': at + 120000,
      'taskName': 'Golf', 'sessionSeconds': 600,
    };
    // A day-card build's: the first-time mark and a framed photo.
    final sessionDayCard = {
      'authorUid': 'ann-uid', 'author': author, 'type': 'session', 'createdAt': at + 180000, 'caption': null,
      'photos': [
        {'url': 'https://x/2.jpg', 'storagePath': 'users/ann-uid/posts/s/2.jpg', 'framing': {'scale': 1.2, 'dx': 0, 'dy': 0}},
      ],
      'audience': ['ann-uid', 'me'], 'likeCount': 0, 'commentCount': 0, 'taskName': 'Piano',
      'sessionSeconds': 900, 'bandSeconds': 900, 'firstSession': true,
    };
    // Milestones: the first kind (a ring and a number), one with a day-unit
    // story from before days were dropped, and 107's with its cover.
    final milestoneFirst = {
      'authorUid': 'ann-uid', 'author': author, 'type': 'milestone', 'createdAt': at - 86400000 * 40,
      'caption': 'Twenty.', 'taskName': 'Golf', 'milestoneHours': 20, 'totalHours': 21,
    };
    final milestoneDayUnit = {
      ...milestoneFirst,
      'createdAt': at - 86400000 * 20,
      'photos': [{'url': 'https://x/m0.jpg', 'storagePath': 'users/ann-uid/posts/m/0.jpg'}],
      'sessions': [{'at': 1000, 'seconds': 3600}],
      'unit': 'day',
    };
    final milestone107 = {
      'authorUid': 'ann-uid', 'author': author, 'type': 'milestone', 'createdAt': at - 3600000, 'caption': 'Forty.',
      'photos': [
        {'url': 'https://x/0.jpg', 'storagePath': 'users/ann-uid/posts/m/0.jpg', 'sessionIndex': 0, 'framing': {'scale': 1.2, 'dx': 0, 'dy': 0}},
        {'url': 'https://x/1.jpg', 'storagePath': 'users/ann-uid/posts/m/1.jpg', 'sessionIndex': 1},
      ],
      'audience': ['ann-uid', 'me'], 'likeCount': 0, 'commentCount': 0, 'taskName': 'Golf',
      'milestoneHours': 40, 'totalHours': 40,
      'sessions': [{'at': 1000, 'seconds': 3600, 'photo': true}, {'at': 2000, 'seconds': 1800, 'photo': true}],
      'unit': 'session',
      'coverUrl': 'https://x/cover.jpg', 'coverStoragePath': 'users/ann-uid/posts/m/cover.jpg',
      'thumbUrl': 'https://x/thumb.jpg', 'thumbStoragePath': 'users/ann-uid/posts/m/thumb.jpg',
    };

    List<Post> read(Map<String, Map<String, dynamic>> docs) =>
        [for (final e in docs.entries) Post.fromMap(e.key, e.value)];

    final sessions = {
      's107': session107,
      'sOld': sessionBefore112,
      'sBare': sessionBare,
      'sDay': sessionDayCard,
    };
    final milestones = {
      'mFirst': milestoneFirst,
      'mDayUnit': milestoneDayUnit,
      'm107': milestone107,
    };

    test('every session shape falls on its day, on one card, with its time counted', () {
      final items = feedItems(read({...sessions, ...milestones}), now: now);
      final day = items.whereType<DayItem>().single;
      expect(day.key, 'day-ann-uid-20261124');
      expect([for (final p in day.posts) p.id], ['sDay', 'sBare', 'sOld', 's107']);
      expect(dayLine(day, now: now), 'Tue · 4 photos · 1h 35m');
      // The milestones, each alone, none lost to the week.
      expect([for (final i in items) i.key], [
        'day-ann-uid-20261124',
        'milestone-m107',
        'milestone-mDayUnit',
        'milestone-mFirst',
      ]);
    });

    test('none is written to by being read', () {
      final before = {
        for (final e in {...sessions, ...milestones}.entries) e.key: Map<String, dynamic>.of(e.value),
      };
      feedItems(read({...sessions, ...milestones}), now: now);
      expect({...sessions, ...milestones}, before);
    });

    for (final e in sessions.entries) {
      testWidgets('a session from then, alone on its day, draws: ${e.key}', (tester) async {
        await pumpFeed(tester, [Post.fromMap(e.key, e.value)]);
        expect(find.byType(DayCard), findsOneWidget);
        expect(find.byType(SessionCard), findsOneWidget);
        expect(find.text('ann'), findsOneWidget);
        expect(find.textContaining('Tue · 1 photo · '), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('all four together are one card of four pages', (tester) async {
      await pumpFeed(tester, read(sessions));
      expect(find.byType(DayCard), findsOneWidget);
      expect(find.byKey(kDayPagerKey), findsOneWidget);
      expect(find.text('Tue · 4 photos · 1h 35m'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final e in milestones.entries) {
      testWidgets('a milestone from then draws on its own card: ${e.key}', (tester) async {
        await pumpFeed(tester, [Post.fromMap(e.key, e.value)]);
        expect(find.byType(MilestoneCard), findsOneWidget);
        expect(find.byType(DayCard), findsNothing);
        expect(find.textContaining('Golf · '), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
