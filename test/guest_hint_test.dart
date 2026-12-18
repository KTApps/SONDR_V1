import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/core/utils/figma_scale.dart';
import 'package:sondr/features/auth/auth_repository.dart';
import 'package:sondr/features/auth/profile_repository.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/models/friendship.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/models/collage.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/profile/milestone_strip.dart';
import 'package:sondr/features/profile/profile_screen.dart';
import 'package:sondr/features/shell/main_shell.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/features/timer/timer_controller.dart';

import 'package:sondr/shared/cached_photo.dart';

import 'profile_page_test.dart' show ignoreFirebaseAbsence;
import 'tiny_png.dart';

/// A guest's Profile says "Scroll down to create your account" over the foot
/// of the page: white, centred, its baseline 24 above the tab names, there
/// at the top of the page and gone once it is scrolled — always there, on a
/// fade the page goes under, however full the page is.
void main() {
  // The reference phone, then the two smallest the app runs on.
  const pro = (name: '13 Pro', size: Size(390, 844), top: 47.0, bottom: 34.0);
  const se2 = (name: 'SE (2nd/3rd gen)', size: Size(375, 667), top: 20.0, bottom: 0.0);
  const se1 = (name: 'SE (1st gen)', size: Size(320, 568), top: 20.0, bottom: 0.0);
  const sizes = [0.824, 1.0, 1.235];

  late ImageProvider Function(String) factoryBefore;
  setUp(() {
    factoryBefore = photoImageProviderFactory;
    photoImageProviderFactory = (_) => MemoryImage(tinyPng);
  });
  tearDown(() => photoImageProviderFactory = factoryBefore);

  Future<void> pump(
    WidgetTester tester, {
    bool guest = true,
    int tasks = 0,
    int milestones = 0,
    Future<void>? milestonesAfter,
    double textScale = 1.0,
    ({String name, Size size, double top, double bottom}) phone = pro,
  }) async {
    tester.view.physicalSize = phone.size * 2;
    tester.view.devicePixelRatio = 2;
    tester.view.padding = FakeViewPadding(top: phone.top * 2, bottom: phone.bottom * 2);
    addTearDown(tester.view.reset);
    ignoreFirebaseAbsence();
    final strip = [
      for (var i = 0; i < milestones; i++)
        Photo(
          taskId: 't',
          taskName: 'Golf',
          dayKey: '2026-10-01',
          timestamp: i + 1,
          sessionSeconds: 60,
          photoUrl: 'https://example.invalid/$i.jpg',
          storagePath: 'users/me/photos/$i.jpg',
        ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        // A fresh scope each time: one test pumps several.
        key: UniqueKey(),
        overrides: [
          isGuestProvider.overrideWith((ref) => guest && !ref.watch(_signedUp)),
          timerControllerProvider.overrideWith(_Idle.new),
          selectedTabProvider.overrideWith(_OnProfile.new),
          currentUidProvider.overrideWithValue('me'),
          authUserProvider.overrideWith((ref) => const Stream<User?>.empty()),
          authRepositoryProvider.overrideWithValue(_Auth(guest ? null : _Account())),
          tasksRepositoryProvider.overrideWithValue(_Tasks([
            for (var i = 0; i < tasks; i++)
              Task(id: 't$i', name: 'Task $i', secondsByDay: const {'2026-10-01': 3600}),
          ])),
          currentProfileProvider.overrideWith((ref) async => null),
          galleryPreviewProvider.overrideWith((ref) async => const <Photo>[]),
          collagesListProvider.overrideWith((ref) async => const <Collage>[]),
          collagePhotosProvider.overrideWith((ref, key) async => strip),
          milestoneStripProvider.overrideWith(
            (ref) async => [
              if (await milestonesAfter?.then((_) => false) ?? false) ...const <MilestoneStripEntry>[],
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
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          // The real shell, so the tab names are the real ones.
          home: const MainShell(tabs: [SizedBox(), SizedBox(), ProfileScreen()]),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final hint = find.byKey(kGuestScrollHintKey);
  Finder words() => find.text(kGuestScrollHint);
  double opacity(WidgetTester tester) => tester
      .widget<AnimatedOpacity>(find.ancestor(of: words(), matching: find.byType(AnimatedOpacity)).first)
      .opacity;

  /// What is actually painted, mid-fade included.
  double painted(WidgetTester tester) => tester
      .widget<FadeTransition>(find.ancestor(of: words(), matching: find.byType(FadeTransition)).first)
      .opacity
      .value;
  ScrollPosition page(WidgetTester tester) => tester
      .state<ScrollableState>(
        find.descendant(of: find.byType(ProfileScreen), matching: find.byType(Scrollable)).first,
      )
      .position;
  double baseline(WidgetTester tester) {
    // Laid out again as the page lays it out: a render box only gives its
    // baseline up during layout.
    final text = tester.widget<Text>(words());
    final painter = TextPainter(
      text: TextSpan(text: text.data, style: text.style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(tester.element(words())),
      maxLines: 1,
    )..layout();
    expect(painter.height, closeTo(tester.getSize(words()).height, 0.01));
    final down = painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    painter.dispose();
    return tester.getRect(words()).top + down;
  }

  double namesTop(WidgetTester tester) => tester.getRect(
    find.descendant(of: find.byType(TextTabBar), matching: find.text('Home')),
  ).top;
  final scrim = find.byKey(kGuestScrollHintScrimKey);

  /// The foot of the page's own first screen: the last ring label, or the
  /// "In progress" block's own foot when there are no rings.
  double pageEnd(WidgetTester tester) => tester
      .getRect(find.descendant(of: find.byType(ProfileScreen), matching: find.text('In progress')))
      .bottom;

  group('who sees it', () {
    testWidgets('a guest, at the top of their Profile', (tester) async {
      await pump(tester);
      expect(hint, findsOneWidget);
      expect(words(), findsOneWidget);
      expect(opacity(tester), 1);
      expect(painted(tester), 1);
    });

    testWidgets('never someone signed in: not there at any scroll', (tester) async {
      for (final tasks in [0, 3]) {
        await pump(tester, guest: false, tasks: tasks);
        expect(hint, findsNothing);
        expect(words(), findsNothing);
        page(tester).jumpTo(page(tester).maxScrollExtent);
        await tester.pumpAndSettle();
        expect(words(), findsNothing);
        page(tester).jumpTo(0);
        await tester.pumpAndSettle();
        expect(words(), findsNothing);
      }
    });

    testWidgets('and it goes the moment the guest becomes an account, the page under it untouched', (tester) async {
      await pump(tester);
      expect(opacity(tester), 1);
      page(tester).jumpTo(5);
      await tester.pump();
      final scrollable = find.descendant(of: find.byType(ProfileScreen), matching: find.byType(Scrollable)).first;
      final before = tester.state(scrollable);

      ProviderScope.containerOf(tester.element(find.byType(ProfileScreen))).read(_signedUp.notifier).now();
      await tester.pumpAndSettle();
      expect(words(), findsNothing);
      expect(hint, findsNothing);
      expect(tester.state(scrollable), same(before), reason: 'the same page, not a new one');
      expect(page(tester).pixels, 5);
    });
  });

  group('what it is', () {
    testWidgets('the words, in the supporting size, white, on one centred line', (tester) async {
      await pump(tester);
      expect(kGuestScrollHint, 'Scroll down to create your account');
      final ctx = tester.element(words());
      final text = tester.widget<Text>(words());
      expect(text.style!.fontSize, 13 * figmaScale(ctx));
      expect(text.style!.fontWeight, FontWeight.w400);
      expect(text.style!.color, GreyscaleTokens.of(ctx).textPrimary);
      expect(text.style!.fontFamily, Theme.of(ctx).textTheme.bodyMedium!.fontFamily);
      expect(text.maxLines, 1);
      expect(tester.getRect(words()).center.dx, closeTo(390 / 2, 0.01));
    });

    testWidgets('it takes no touches: what is under it is still pressed', (tester) async {
      await pump(tester);
      expect(
        tester.widget<IgnorePointer>(find.ancestor(of: words(), matching: find.byType(IgnorePointer)).first).ignoring,
        isTrue,
      );
      expect(words().hitTestable(), findsNothing);
      // A drag begun on it scrolls the page beneath.
      await tester.dragFrom(tester.getCenter(words()), const Offset(0, -80));
      await tester.pumpAndSettle();
      expect(page(tester).pixels, greaterThan(40));
    });
  });

  group('where it stands', () {
    for (final ts in sizes) {
      testWidgets('at textScaler $ts: its baseline 24 above the top of the tab names, centred, nothing overflowing', (tester) async {
        await pump(tester, textScale: ts);
        expect(tester.takeException(), isNull);
        expect(opacity(tester), 1);
        expect(namesTop(tester) - baseline(tester), closeTo(kGuestScrollHintRise, 0.01));
        expect(kGuestScrollHintRise, 24);
        final at = tester.getRect(words());
        expect(at.center.dx, closeTo(390 / 2, 0.01));
        expect(at.left, greaterThanOrEqualTo(0));
        expect(at.right, lessThanOrEqualTo(390));
        // Inside the page, above the bar.
        expect(at.bottom, lessThanOrEqualTo(tester.getRect(find.byType(TextTabBar)).top));
      });
    }
  });

  group('scrolling', () {
    testWidgets('gone past 8 points, over 200 ms; back at the top again', (tester) async {
      await pump(tester);
      expect(kGuestScrollHintReach, 8);
      expect(kGuestScrollHintFade, const Duration(milliseconds: 200));
      expect(
        tester.widget<AnimatedOpacity>(find.ancestor(of: words(), matching: find.byType(AnimatedOpacity)).first).duration,
        kGuestScrollHintFade,
      );

      // Up to 8 it stays.
      page(tester).jumpTo(8);
      await tester.pump();
      await tester.pump();
      expect(opacity(tester), 1);
      expect(painted(tester), 1);

      // A point more and it fades: part-way at 100 ms, gone at 200.
      page(tester).jumpTo(9);
      await tester.pump();
      await tester.pump();
      expect(opacity(tester), 0);
      await tester.pump(const Duration(milliseconds: 100));
      expect(painted(tester), inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(painted(tester), 0);

      // Far down, still gone.
      page(tester).jumpTo(page(tester).maxScrollExtent);
      await tester.pumpAndSettle();
      expect(painted(tester), 0);

      // Back to the top: it fades in again, over the same 200.
      page(tester).jumpTo(0);
      await tester.pump();
      await tester.pump();
      expect(opacity(tester), 1);
      await tester.pump(const Duration(milliseconds: 100));
      expect(painted(tester), inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(painted(tester), 1);
    });

    testWidgets('by a finger as by a jump', (tester) async {
      await pump(tester);
      await tester.dragFrom(const Offset(195, 300), const Offset(0, -60));
      await tester.pumpAndSettle();
      expect(page(tester).pixels, greaterThan(8));
      expect(painted(tester), 0);
      await tester.dragFrom(const Offset(195, 300), const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(page(tester).pixels, 0);
      expect(painted(tester), 1);
    });

    testWidgets('where it stands does not move with the page', (tester) async {
      await pump(tester);
      final at = tester.getRect(words());
      page(tester).jumpTo(5);
      await tester.pump();
      expect(tester.getRect(words()), at);
    });
  });

  // It used to step aside where the page's own last line reached it: a
  // guest with a milestone strip AND rings in progress, on these.
  final onceHiddenOn = {
    ('SE (1st gen)', 1.235),
    ('13 Pro', 1.0),
    ('13 Pro', 1.235),
  };
  group('always there, on a fade', () {
    testWidgets('the fade: the background, clear to solid over 48 above the line, solid behind it', (tester) async {
      await pump(tester);
      expect(kGuestScrollHintScrim, 48);
      final ctx = tester.element(words());
      final background = GreyscaleTokens.of(ctx).background;
      expect(background, const Color(0xFF0A0A0A));
      final box = tester.widget<DecoratedBox>(scrim);
      final gradient = (box.decoration as BoxDecoration).gradient! as LinearGradient;
      expect(gradient.begin, Alignment.topCenter);
      expect(gradient.end, Alignment.bottomCenter);
      expect(gradient.colors, [background.withValues(alpha: 0), background, background]);
      final at = tester.getRect(scrim);
      final line = tester.getRect(words());
      // Full width, down to the tab bar, and solid from the line's top.
      expect(at.left, 0);
      expect(at.right, 390);
      expect(at.bottom, closeTo(tester.getRect(find.byType(TextTabBar)).top, 0.01));
      final solidFrom = at.top + at.height * gradient.stops![1];
      expect(solidFrom, closeTo(line.top, 0.01));
      expect(solidFrom - at.top, closeTo(48 * figmaScale(ctx), 0.01));
      // Painted under the words, over the page.
      expect(find.ancestor(of: scrim, matching: find.byKey(kGuestScrollHintKey)), findsOneWidget);
    });

    testWidgets('it goes with the hint: a scrolled page has nothing over it', (tester) async {
      await pump(tester, tasks: 4, milestones: 4);
      expect(
        tester.widget(find.ancestor(of: scrim, matching: find.byType(AnimatedOpacity)).first),
        same(tester.widget(find.ancestor(of: words(), matching: find.byType(AnimatedOpacity)).first)),
      );
      page(tester).jumpTo(40);
      await tester.pumpAndSettle();
      expect(painted(tester), 0);
      expect(scrim.hitTestable(), findsNothing);
    });

    testWidgets('milestones arriving after the page has settled push the page under it: still shown', (tester) async {
      final arrive = Completer<void>();
      await pump(tester, tasks: 1, milestones: 2, milestonesAfter: arrive.future);
      expect(opacity(tester), 1);
      final before = pageEnd(tester);
      final at = tester.getRect(words());
      arrive.complete();
      await tester.pumpAndSettle();
      expect(pageEnd(tester), greaterThan(before), reason: 'the strip pushed the rings down');
      expect(opacity(tester), 1);
      expect(painted(tester), 1);
      expect(tester.getRect(words()), at, reason: 'pinned: the page moved, it did not');
    });

    for (final phone in [se1, se2, pro]) {
      for (final ts in sizes) {
        for (final (tasks, milestones) in [(0, 0), (1, 0), (4, 0), (0, 2), (1, 2), (4, 4)]) {
          final was = tasks > 0 && milestones > 0 && onceHiddenOn.contains((phone.name, ts));
          testWidgets(
              '${phone.name} at $ts, $tasks in progress, $milestones milestones'
              '${was ? ' (once hidden)' : ''}', (tester) async {
            await pump(tester, phone: phone, textScale: ts, tasks: tasks, milestones: milestones);
            expect(tester.takeException(), isNull);
            expect(words(), findsOneWidget);
            expect(opacity(tester), 1);
            expect(painted(tester), 1);
            final at = tester.getRect(words());
            expect(namesTop(tester) - baseline(tester), closeTo(kGuestScrollHintRise, 0.01));
            expect(at.center.dx, closeTo(phone.size.width / 2, 0.01));
            expect(at.left, greaterThanOrEqualTo(0));
            expect(at.right, lessThanOrEqualTo(phone.size.width));
            expect(at.bottom, lessThanOrEqualTo(tester.getRect(find.byType(TextTabBar)).top));
            // The ground under it is solid, whatever the page has there.
            final fade = tester.getRect(scrim);
            final gradient =
                (tester.widget<DecoratedBox>(scrim).decoration as BoxDecoration).gradient! as LinearGradient;
            expect(fade.top + fade.height * gradient.stops![1], closeTo(at.top, 0.01));
            expect(fade.bottom, greaterThanOrEqualTo(at.bottom));
            // Scrolled, it goes; back at the top, it is back.
            if (page(tester).maxScrollExtent > kGuestScrollHintReach) {
              page(tester).jumpTo(kGuestScrollHintReach + 1);
              await tester.pumpAndSettle();
              expect(painted(tester), 0);
              page(tester).jumpTo(0);
              await tester.pumpAndSettle();
              expect(painted(tester), 1);
            }
          });
        }
      }
    }

    testWidgets('the once-hidden pages really do run under it', (tester) async {
      // Otherwise the cases above prove nothing about an overlap.
      for (final ts in [1.0, 1.235]) {
        await pump(tester, phone: pro, textScale: ts, tasks: 4, milestones: 4);
        final rings = find.descendant(of: find.byType(ProfileScreen), matching: find.text('Task 0'));
        expect(tester.getRect(rings).bottom, greaterThan(tester.getRect(words()).top), reason: 'at $ts');
        expect(opacity(tester), 1);
      }
    });
  });
}

/// Flipped mid-test: the guest creating their account.
final _signedUp = NotifierProvider<_SignedUp, bool>(_SignedUp.new);

class _SignedUp extends Notifier<bool> {
  @override
  bool build() => false;

  void now() => state = true;
}

class _Idle extends TimerController {
  @override
  TimerState build() => const TimerState();
}

class _OnProfile extends SelectedTab {
  @override
  int build() => 2;
}

class _Tasks implements TasksRepository {
  _Tasks(this.tasks);
  final List<Task> tasks;
  @override
  Future<List<Task>> fetchAll() async => List.of(tasks);
  @override
  Future<void> save(Task task) async {}
  @override
  Future<void> rename(String taskId, String name) async {}
  @override
  Future<void> delete(String id) async {}
  @override
  Future<Task> create(String name) async => throw UnimplementedError();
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
