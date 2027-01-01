import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sondr/core/crash_reporting.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/core/utils/figma_scale.dart';
import 'package:sondr/features/auth/models/profile.dart';
import 'package:sondr/features/auth/profile_repository.dart';
import 'package:sondr/features/debug/debug_panel.dart';
import 'package:sondr/features/first_run/first_run.dart';
import 'package:sondr/features/first_run/first_run_screen.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/models/friendship.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/profile/milestone_strip.dart';
import 'package:sondr/features/shell/how_it_works.dart';
import 'package:sondr/features/shell/main_shell.dart';
import 'package:sondr/features/splash/boot_gate.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/session_log.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/features/timer/home_metrics.dart';
import 'package:sondr/features/timer/live_activity.dart';
import 'package:sondr/features/timer/session_clock.dart';
import 'package:sondr/features/timer/session_store.dart';
import 'package:sondr/features/timer/timer_controller.dart';
import 'package:sondr/features/timer/timer_screen.dart';
import 'package:sondr/shared/blur_sheet.dart';

/// Onboarding once per install, "What's new" once per build with notes,
/// both before Home and both pointing at the tab bar they leave behind.
void main() {
  const notes = {
    108: ['108 a'],
    110: ['110 a', '110 b'],
    111: ['111 a', '111 b', '111 c'],
  };

  group('the rule', () {
    test('a fresh install: onboarding, with this build stored as seen', () {
      final d = decideFirstRun(
        onboardingSeen: null,
        lastSeenBuild: null,
        currentBuild: 111,
        accountBeforeLaunch: false,
        notes: notes,
      );
      expect(d.view?.kind, FirstRunKind.onboarding);
      expect(d.view?.title, 'sondr');
      expect(d.onboardingSeen, isTrue);
      expect(d.lastSeenBuild, 111, reason: "so What's new does not follow it");
    });

    test('the next open after onboarding: nothing, not What\'s new', () {
      final d = decideFirstRun(
        onboardingSeen: true,
        lastSeenBuild: 111,
        currentBuild: 111,
        accountBeforeLaunch: true,
        notes: notes,
      );
      expect(d.view, isNull);
    });

    test('an existing user on their first 114 (no flags, an account already there): What\'s new, not onboarding', () {
      final d = decideFirstRun(
        onboardingSeen: null,
        lastSeenBuild: null,
        currentBuild: 114,
        accountBeforeLaunch: true,
        notes: kWhatsNewNotes,
      );
      expect(d.view?.kind, FirstRunKind.whatsNew);
      expect(d.view?.title, "What's new");
      expect(d.view?.lines, kWhatsNewNotes[114]);
      expect(d.onboardingSeen, isTrue);
      expect(d.lastSeenBuild, 114);
    });

    test('once per build: the same build again shows nothing', () {
      final again = decideFirstRun(
        onboardingSeen: true,
        lastSeenBuild: 111,
        currentBuild: 111,
        accountBeforeLaunch: true,
        notes: notes,
      );
      expect(again.view, isNull);
    });

    test('a build without notes shows nothing, and is still stored as seen', () {
      final d = decideFirstRun(
        onboardingSeen: true,
        lastSeenBuild: 110,
        currentBuild: 112,
        accountBeforeLaunch: true,
        notes: const {110: ['old']},
      );
      expect(d.view, isNull);
      expect(d.lastSeenBuild, 112);
    });

    test('skipped builds: every one newer than the last seen, newest first, at most 5 lines', () {
      expect(
        whatsNewLines(lastSeen: 107, current: 111, notes: notes),
        ['111 a', '111 b', '111 c', '110 a', '110 b'],
      );
      expect(whatsNewLines(lastSeen: 109, current: 111, notes: notes).length, kWhatsNewMaxLines);
      // 109 has no notes: skipped, not an empty section.
      expect(whatsNewLines(lastSeen: 108, current: 110, notes: notes), ['110 a', '110 b']);
      // A note for a build not yet installed is not news.
      expect(whatsNewLines(lastSeen: 107, current: 108, notes: notes), ['108 a']);
      expect(whatsNewLines(lastSeen: 111, current: 111, notes: notes), isEmpty);
    });

    test('the notes for 114, and none for 112 or 113', () {
      expect(kWhatsNewNotes[114], [
        'Tap Tasks above the dial to choose your task.',
        "A friend's day is one card now. Swipe through it.",
        'See how many friends are in a session. Turn yours off in More.',
        'Tap a day on your calendar, or choose a task to see its days.',
        'Your milestones and photos are one page now, with what friends said.',
      ]);
      expect(kWhatsNewMaxLines, 5);
      expect(kWhatsNewNotes.keys, [114, 119, 123]);
      // An internal tester who saw 112's screen, or is on 113, gets 114's.
      expect(whatsNewLines(lastSeen: 112, current: 114), kWhatsNewNotes[114]);
      expect(whatsNewLines(lastSeen: 113, current: 114), kWhatsNewNotes[114]);
    });

    test('a family tester coming from 107 (no flags, an account already there) sees 114\'s lines', () {
      final from107 = decideFirstRun(
        onboardingSeen: null,
        lastSeenBuild: null,
        currentBuild: 114,
        accountBeforeLaunch: true,
      );
      expect(from107.view?.lines, kWhatsNewNotes[114]);
      expect(from107.lastSeenBuild, 114);
      expect(whatsNewLines(lastSeen: 107, current: 114), kWhatsNewNotes[114]);
    });

    group('119', () {
      const swipe = 'Swipe left or right to move between Home, Posts and Profile.';

      test('its one line', () {
        expect(kWhatsNewNotes[119], [swipe]);
        for (final b in [115, 116, 117, 118]) {
          expect(kWhatsNewNotes.containsKey(b), isFalse, reason: '$b has nothing to say');
        }
      });

      test('from 114 to 118: that line alone', () {
        for (final seen in [114, 115, 116, 117, 118]) {
          expect(whatsNewLines(lastSeen: seen, current: 119), [swipe], reason: 'from $seen');
          final d = decideFirstRun(
            onboardingSeen: true,
            lastSeenBuild: seen,
            currentBuild: 119,
            accountBeforeLaunch: true,
          );
          expect(d.view?.kind, FirstRunKind.whatsNew);
          expect(d.view?.lines, [swipe]);
          expect(d.lastSeenBuild, 119);
        }
      });

      test('from 107: still five, 119\'s line first in place of 114\'s last, the other four as they were', () {
        final expected = [swipe, ...kWhatsNewNotes[114]!.take(4)];
        expect(expected, [
          swipe,
          'Tap Tasks above the dial to choose your task.',
          "A friend's day is one card now. Swipe through it.",
          'See how many friends are in a session. Turn yours off in More.',
          'Tap a day on your calendar, or choose a task to see its days.',
        ]);
        // 107 stored nothing; 111 to 113 were internal and stored theirs.
        for (final seen in [null, 107, 111, 112, 113]) {
          final lines = whatsNewLines(lastSeen: seen, current: 119);
          expect(lines, expected, reason: 'from $seen');
          expect(lines.length, kWhatsNewMaxLines);
          expect(lines, isNot(contains(kWhatsNewNotes[114]!.last)));
        }
        final from107 = decideFirstRun(
          onboardingSeen: null,
          lastSeenBuild: null,
          currentBuild: 119,
          accountBeforeLaunch: true,
        );
        expect(from107.view?.kind, FirstRunKind.whatsNew);
        expect(from107.view?.lines, expected);
        expect(from107.lastSeenBuild, 119);
      });

      test('a fresh install on 119: onboarding as ever, and no What\'s new after it', () {
        final fresh = decideFirstRun(
          onboardingSeen: null,
          lastSeenBuild: null,
          currentBuild: 119,
          accountBeforeLaunch: false,
        );
        expect(fresh.view?.kind, FirstRunKind.onboarding);
        expect(fresh.view?.title, 'sondr');
        expect(fresh.view?.lines, kOnboardingLines);
        expect(kOnboardingLines, [
          'Track the time you put into the things you do.',
          'Pick a task and press Start. When you stop, take a photo.',
          'Every 20 hours on a task is a milestone to share with your friends.',
        ]);
        expect(fresh.lastSeenBuild, 119);
        final next = decideFirstRun(
          onboardingSeen: fresh.onboardingSeen,
          lastSeenBuild: fresh.lastSeenBuild,
          currentBuild: 119,
          accountBeforeLaunch: true,
        );
        expect(next.view, isNull);
      });

      test('someone still on 114 is shown what they were', () {
        expect(whatsNewLines(lastSeen: 107, current: 114), kWhatsNewNotes[114]);
        expect(whatsNewLines(lastSeen: 114, current: 118), isEmpty);
      });
    });

    test('a reset onboarding flag is onboarding again, even with an account already there', () {
      final d = decideFirstRun(
        onboardingSeen: false,
        lastSeenBuild: 111,
        currentBuild: 111,
        accountBeforeLaunch: true,
        notes: notes,
      );
      expect(d.view?.kind, FirstRunKind.onboarding);
    });
  });

  group('the phone\'s flags', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<FirstRunView?> open(FirstRunStore store, {bool account = true, int build = 114}) async {
      final c = ProviderContainer(
        overrides: [
          firstRunStoreProvider.overrideWithValue(store),
          accountBeforeLaunchProvider.overrideWithValue(account),
          currentBuildProvider.overrideWith((ref) async => build),
        ],
      );
      addTearDown(c.dispose);
      return c.read(firstRunProvider.future);
    }

    test('a fresh install: onboarding on the first open, never again', () async {
      final store = PrefsFirstRunStore();
      expect((await open(store, account: false))?.kind, FirstRunKind.onboarding);
      // The guest the first launch signed in is "an account already there"
      // from now on; onboarding still never comes back.
      expect(await open(store), isNull);
      expect(await open(store), isNull);
      expect(await open(store, account: false), isNull);
    });

    test("What's new once on the first open of a new build with notes", () async {
      SharedPreferences.setMockInitialValues({
        PrefsFirstRunStore.onboardingKey: true,
        PrefsFirstRunStore.lastSeenBuildKey: 110,
      });
      final store = PrefsFirstRunStore();
      expect((await open(store))?.lines, kWhatsNewNotes[114]);
      expect(await open(store), isNull);
    });

    test('Reset onboarding and Reset what\'s new each bring theirs back on the next open', () async {
      final store = PrefsFirstRunStore();
      await open(store, account: false);
      expect(await open(store), isNull);

      await store.resetOnboarding();
      expect((await open(store))?.kind, FirstRunKind.onboarding);
      expect(await open(store), isNull);

      await store.resetWhatsNew();
      final next = await open(store);
      expect(next?.kind, FirstRunKind.whatsNew);
      expect(next?.lines, kWhatsNewNotes[114]);
      expect(await open(store), isNull);
    });
  });

  group('the reset buttons', () {
    testWidgets('in the debug panel, each resets its own flag', (tester) async {
      final store = _Store();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            firstRunStoreProvider.overrideWithValue(store),
            tasksRepositoryProvider.overrideWithValue(_Tasks(const [])),
            sessionStoreProvider.overrideWithValue(_NoStore()),
          ],
          child: MaterialApp(theme: AppTheme.dark(), home: const DebugPanel()),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> tapRow(String label) async {
        final row = find.text(label);
        await tester.scrollUntilVisible(row, 100, scrollable: find.byType(Scrollable).first);
        await tester.tap(row);
        await tester.pumpAndSettle();
      }

      await tapRow('Reset onboarding');
      expect(store.resets, ['onboarding']);
      await tapRow("Reset what's new");
      expect(store.resets, ['onboarding', 'whatsNew']);
    });
  });

  // Kept here for the panel's harness. Pressing it crashes for real in the
  // app; here the seam records the press instead.
  group('crash reporting', () {
    testWidgets('the debug panel\'s "Send a test crash" crashes through Crashlytics', (tester) async {
      var crashes = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            firstRunStoreProvider.overrideWithValue(_Store()),
            tasksRepositoryProvider.overrideWithValue(_Tasks(const [])),
            sessionStoreProvider.overrideWithValue(_NoStore()),
            testCrashProvider.overrideWithValue(() => crashes++),
          ],
          child: MaterialApp(theme: AppTheme.dark(), home: const DebugPanel()),
        ),
      );
      await tester.pumpAndSettle();
      final row = find.text('Send a test crash');
      await tester.scrollUntilVisible(row, 100, scrollable: find.byType(Scrollable).first);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(crashes, 1);
    });

    test('build_type says which build; nothing is collected in debug mode', () {
      expect(crashBuildType(debugTools: true), 'debug_tools');
      expect(crashBuildType(debugTools: false), 'store');
      expect(crashCollectionEnabled(debugMode: true), isFalse);
      expect(crashCollectionEnabled(debugMode: false), isTrue);
    });
  });

  group('before Home', () {
    Widget app(_Store store, {bool account = false, Key? key}) => ProviderScope(
      key: key,
      overrides: [
        currentUidProvider.overrideWithValue('me'),
        authUserProvider.overrideWith((ref) => const Stream<User?>.empty()),
        currentProfileProvider.overrideWith(
          (ref) async => const Profile(uid: 'me', username: 'me', displayName: 'Me'),
        ),
        friendshipsProvider.overrideWith((ref) => Stream.value(const <Friendship>[])),
        sessionStoreProvider.overrideWithValue(_NoStore()),
        milestoneStripProvider.overrideWith((ref) async => const <MilestoneStripEntry>[]),
        galleryPreviewProvider.overrideWith((ref) async => const <Photo>[]),
        bootPrecacheProvider.overrideWith((ref) => (_, _) async {}),
        firstRunStoreProvider.overrideWithValue(store),
        accountBeforeLaunchProvider.overrideWithValue(account),
        currentBuildProvider.overrideWith((ref) async => 114),
      ],
      child: MaterialApp(theme: AppTheme.dark(), home: const BootGate()),
    );

    testWidgets('a fresh install sees onboarding once, over Home, and Continue fades it in 300ms', (tester) async {
      _ignoreFirebaseAbsence();
      final store = _Store();
      await tester.pumpWidget(app(store));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(FirstRunScreen), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(kFirstRunTitleKey)).data, 'sondr');
      for (final line in kOnboardingLines) {
        expect(find.text(line), findsOneWidget);
      }
      expect(find.text(kFirstRunHint), findsOneWidget);
      // No tab bar of its own: the names only.
      expect(find.descendant(of: find.byType(FirstRunScreen), matching: find.byType(GestureDetector)).evaluate()
          .where((e) => (e.widget as GestureDetector).onLongPress != null), isEmpty);

      await tester.tap(find.byKey(kFirstRunContinueKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(FirstRunScreen), findsOneWidget, reason: 'mid-fade');
      await tester.pump(const Duration(milliseconds: 160));
      expect(find.byType(FirstRunScreen), findsNothing);
      expect(find.byType(MainShell), findsOneWidget);

      // The next open: Home, straight away.
      await tester.pumpWidget(app(store, account: true, key: UniqueKey()));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(FirstRunScreen), findsNothing);
      expect(find.byType(MainShell), findsOneWidget);
    });

    testWidgets("an existing user updating sees What's new, with the same hint", (tester) async {
      _ignoreFirebaseAbsence();
      final store = _Store();
      await tester.pumpWidget(app(store, account: true));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.widget<Text>(find.byKey(kFirstRunTitleKey)).data, "What's new");
      for (final line in kWhatsNewNotes[114]!) {
        expect(find.text(line), findsOneWidget);
      }
      expect(find.text(kFirstRunHint), findsOneWidget);
      expect(find.byKey(kFirstRunTabNamesKey), findsOneWidget);
    });
  });

  group('layout', () {
    Future<void> sized(WidgetTester tester, double textScale, Widget child, {List overrides = const []}) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          // A fresh scope each time: the overrides differ between screens.
          key: UniqueKey(),
          overrides: [
            sessionStoreProvider.overrideWithValue(_NoStore()),
            ...overrides.cast(),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: child,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Widget screen() => FirstRunScreen(view: const FirstRunView.onboarding(), onContinue: () {});

    for (final ts in [0.824, 1.0, 1.235]) {
      testWidgets('at textScaler $ts the tab names sit exactly on the tab bar\'s labels', (tester) async {
        await sized(tester, ts, const MainShell(tabs: [SizedBox(), SizedBox(), SizedBox()]));
        final real = {for (final l in ['Home', 'Posts', 'Profile']) l: tester.getRect(find.text(l))};

        await sized(tester, ts, screen());
        final tokens = GreyscaleTokens.of(tester.element(find.byType(FirstRunScreen)));
        for (final l in ['Home', 'Posts', 'Profile']) {
          final name = find.descendant(of: find.byKey(kFirstRunTabNamesKey), matching: find.text(l));
          final at = tester.getRect(name);
          expect(at.center.dx, closeTo(real[l]!.center.dx, 0.01), reason: '$l x');
          expect(at.center.dy, closeTo(real[l]!.center.dy, 0.01), reason: '$l y');
          final style = tester.widget<Text>(name).style!;
          expect(style.color, tokens.textPrimary, reason: 'every name in the text tone');
          expect(style.fontSize, 13);
        }
        // Posts and Profile are unselected on the real bar: the very same box.
        for (final l in ['Posts', 'Profile']) {
          final name = find.descendant(of: find.byKey(kFirstRunTabNamesKey), matching: find.text(l));
          expect(tester.getRect(name), real[l]);
        }
        // The hint sits above them, and none of them is a tap target.
        expect(tester.getRect(find.byKey(kFirstRunHintKey)).bottom,
            lessThan(tester.getRect(find.byKey(kFirstRunTabNamesKey)).top + 0.01));
        expect(find.descendant(of: find.byKey(kFirstRunTabNamesKey), matching: find.byType(GestureDetector)), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the copy: on the 24 gutter from 176, 18 between lines and 6 more under the title', (tester) async {
      await sized(tester, 1.0, screen());
      final scale = figmaScale(tester.element(find.byType(FirstRunScreen)));
      final title = tester.getRect(find.byKey(kFirstRunTitleKey));
      expect(title.top, closeTo(176 * scale, 0.01));
      expect(title.left, closeTo(24 * scale, 0.01));
      final lines = [for (final l in kOnboardingLines) tester.getRect(find.text(l))];
      expect(lines.first.top - title.bottom, closeTo(24 * scale, 0.01));
      for (var i = 1; i < lines.length; i++) {
        expect(lines[i].top - lines[i - 1].bottom, closeTo(18 * scale, 0.01));
        expect(lines[i].left, closeTo(24 * scale, 0.01));
      }
      final ctx = tester.element(find.byType(FirstRunScreen));
      final tokens = GreyscaleTokens.of(ctx);
      // The how-to sheets' type exactly: their title, and their line.
      final titleStyle = tester.widget<Text>(find.byKey(kFirstRunTitleKey)).style!;
      expect(titleStyle, blurTitleStyle(ctx));
      expect(titleStyle.fontSize, 20);
      expect(titleStyle.fontWeight, FontWeight.w700);
      for (var i = 0; i < kOnboardingLines.length; i++) {
        final style = tester.widget<Text>(find.text(kOnboardingLines[i])).style!;
        final line = howToLineStyle(ctx)!;
        expect(style.fontSize, line.fontSize);
        expect(style.fontWeight, line.fontWeight);
        expect(style.fontFamily, line.fontFamily);
        expect(style.height, line.height);
        expect(style, line.copyWith(color: i == 0 ? tokens.textPrimary : tokens.textSecondary));
      }
      expect(tester.widget<Text>(find.text(kOnboardingLines[0])).style!.color, tokens.textPrimary);
      expect(tester.widget<Text>(find.text(kOnboardingLines[1])).style!.color, tokens.textSecondary);
      expect(tester.widget<Text>(find.text(kOnboardingLines[2])).style!.color, tokens.textSecondary);
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor, const Color(0xFF0A0A0A));
    });

    // Continue stays on Home's action line whenever the copy ends at least
    // 24 above its word; otherwise it sits 24 under the copy and the
    // screen scrolls, top-anchored. Swept over the smallest screens the
    // app runs on (iOS 15: the first iPhone SE, then the SE of 2020) and
    // the 13 Pro, at the smallest, default and largest tuned text sizes.
    for (final (name, size, top) in [
      ('SE (1st gen)', const Size(320, 568), 20.0),
      ('SE (2nd/3rd gen)', const Size(375, 667), 20.0),
      ('13 Pro', const Size(390, 844), 47.0),
    ]) {
      for (final ts in [0.824, 1.0, 1.235]) {
       for (final (what, shown) in [
         ("114's five lines", kWhatsNewNotes[114]!),
         ("119's line and four of 114's", whatsNewLines(lastSeen: 107, current: 119)),
         ("119's line alone", whatsNewLines(lastSeen: 114, current: 119)),
       ]) {
        testWidgets("$what on the $name at $ts: Continue never on the copy", (tester) async {
          tester.view.physicalSize = size * 2;
          tester.view.devicePixelRatio = 2;
          tester.view.padding = FakeViewPadding(top: top * 2);
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: AppTheme.dark(),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(ts)),
                  child: child!,
                ),
                home: FirstRunScreen(view: FirstRunView.whatsNew(shown), onContinue: () {}),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final scale = figmaScale(tester.element(find.byType(FirstRunScreen)));
          final lines = [for (final l in shown) tester.getRect(find.text(l))];
          final copyEnd = lines.last.bottom;
          final word = tester.getRect(find.text('Continue'));
          final onLine = kHomeActionTop * scale + 12 * scale;
          // Never on the copy: at least 24 clear, whichever way it went.
          expect(word.top - copyEnd, greaterThanOrEqualTo(24 * scale - 0.5));
          for (final r in lines) {
            expect(r.right, lessThanOrEqualTo(size.width));
          }
          final moved = (word.top - onLine).abs() > 0.5;
          if (moved) {
            expect(word.top - copyEnd, closeTo(24 * scale, 0.5), reason: '24 under the copy');
          }
          final scrolls = find.byKey(kFirstRunScrollKey).evaluate().isNotEmpty;
          // The table in the report.
          // ignore: avoid_print
          print('WHATSNEW $name text $ts: copy ends ${copyEnd.toStringAsFixed(0)}, '
              'Continue at ${word.top.toStringAsFixed(0)} '
              '(${moved ? 'moved, 24 under the copy' : "on Home's line"})'
              '${scrolls ? ', scrolls' : ''}');
          if (scrolls) {
            // Top-anchored: the copy starts at 176 as always, and Continue is
            // reachable by scrolling.
            expect(lines.first.top, greaterThan(176 * scale));
            await tester.drag(find.byKey(kFirstRunScrollKey), const Offset(0, -2000));
            await tester.pumpAndSettle();
            expect(tester.getRect(find.text('Continue')).bottom, lessThanOrEqualTo(size.height));
          }
        });
       }
      }
    }

    // Build 122, the last before release, on the phones' real insets. What
    // each kind of tester is shown, and that nothing on the screen touches
    // anything else: the copy, Continue, the hint, the tab names.
    group('on 122', () {
      test('who sees what: 107 the five, 114 to 118 the one line, 119 to 121 nothing', () {
        final from107 = whatsNewLines(lastSeen: null, current: 122);
        expect(from107, [kWhatsNewNotes[119]!.single, ...kWhatsNewNotes[114]!.take(4)]);
        expect(whatsNewLines(lastSeen: 107, current: 122), from107);
        for (final b in [114, 115, 116, 117, 118]) {
          expect(whatsNewLines(lastSeen: b, current: 122), kWhatsNewNotes[119], reason: 'from $b');
        }
        for (final b in [119, 120, 121]) {
          expect(whatsNewLines(lastSeen: b, current: 122), isEmpty, reason: 'from $b');
          expect(
            decideFirstRun(onboardingSeen: true, lastSeenBuild: b, currentBuild: 122, accountBeforeLaunch: true).view,
            isNull,
          );
        }
      });

      for (final (name, size, top, bottom) in [
        ('SE (1st gen)', const Size(320, 568), 20.0, 0.0),
        ('SE (2nd/3rd gen)', const Size(375, 667), 20.0, 0.0),
        ('13 Pro', const Size(390, 844), 47.0, 34.0),
      ]) {
        for (final ts in [0.824, 1.0, 1.235]) {
          for (final (who, lastSeen) in [('from 107', 107), ('from 114-118', 118)]) {
            testWidgets('$who on the $name at $ts: nothing touches', (tester) async {
              tester.view.physicalSize = size * 2;
              tester.view.devicePixelRatio = 2;
              tester.view.padding = FakeViewPadding(top: top * 2, bottom: bottom * 2);
              addTearDown(tester.view.reset);
              final shown = whatsNewLines(lastSeen: lastSeen, current: 122);
              await tester.pumpWidget(
                ProviderScope(
                  child: MaterialApp(
                    theme: AppTheme.dark(),
                    builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(ts)),
                      child: child!,
                    ),
                    home: FirstRunScreen(view: FirstRunView.whatsNew(shown), onContinue: () {}),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
              final scale = figmaScale(tester.element(find.byType(FirstRunScreen)));
              final title = tester.getRect(find.byKey(kFirstRunTitleKey));
              final lines = [for (final l in shown) tester.getRect(find.text(l))];
              final copyEnd = lines.last.bottom;
              final word = tester.getRect(find.text('Continue'));
              final hint = tester.getRect(find.byKey(kFirstRunHintKey));
              final names = tester.getRect(find.byKey(kFirstRunTabNamesKey));
              final onLine = (word.top - (kHomeActionTop + 12) * scale).abs() <= 0.5;
              final scrolls = find.byKey(kFirstRunScrollKey).evaluate().isNotEmpty;

              // The copy: in order, apart, inside the screen.
              expect(lines.first.top, greaterThan(title.bottom));
              for (var i = 1; i < lines.length; i++) {
                expect(lines[i].top, greaterThan(lines[i - 1].bottom));
              }
              for (final r in [title, ...lines]) {
                expect(r.left, greaterThanOrEqualTo(0));
                expect(r.right, lessThanOrEqualTo(size.width));
              }
              // Continue: 24 clear of the copy at least.
              final gap = word.top - copyEnd;
              expect(gap, greaterThanOrEqualTo(24 * scale - 0.5));
              // The hint and the names: apart, and on the screen.
              expect(names.top, greaterThanOrEqualTo(hint.bottom));
              expect(names.bottom, lessThanOrEqualTo(size.height));
              // Continue and the hint: without a scroll it is above the
              // hint; with one, it is reached above the hint.
              if (scrolls) {
                await tester.drag(find.byKey(kFirstRunScrollKey), const Offset(0, -2000));
                await tester.pumpAndSettle();
              }
              final reached = tester.getRect(find.text('Continue'));
              expect(reached.bottom, lessThanOrEqualTo(hint.top), reason: 'Continue on the hint');
              // The table in the report.
              // ignore: avoid_print
              print('WN122 | $name | $ts | $who | ${shown.length} | ${copyEnd.toStringAsFixed(0)} | '
                  '${word.top.toStringAsFixed(0)} | ${gap.toStringAsFixed(0)} | '
                  '${onLine ? "Home's line" : '24 under copy'} | ${scrolls ? 'yes' : 'no'} | '
                  '${(hint.top - reached.bottom).toStringAsFixed(0)}');
            });
          }
        }
      }
    });

    group('on 123', () {
      test('who sees what: before 119 the four and 119\'s line, 119 to 122 the four, 123 nothing', () {
        final four = kWhatsNewNotes[123]!;
        expect(four, [
          "Finish a task when you're done: swipe it in Tasks.",
          'Your profile shows your work now.',
          'Posts stay for a week.',
          'Pause and resume from the Lock Screen without unlocking.',
        ]);
        // From 107, or a phone that never stored a build: the four lead,
        // then the newest older line; 114's give way to the limit of five.
        final from107 = whatsNewLines(lastSeen: null, current: 123);
        expect(from107, [...four, kWhatsNewNotes[119]!.single]);
        expect(from107, hasLength(kWhatsNewMaxLines));
        expect(whatsNewLines(lastSeen: 107, current: 123), from107);
        for (final l in kWhatsNewNotes[114]!) {
          expect(from107, isNot(contains(l)), reason: 'an older line in place of a new one');
        }
        for (final b in [114, 115, 116, 117, 118]) {
          expect(whatsNewLines(lastSeen: b, current: 123), from107, reason: 'from $b');
        }
        for (final b in [119, 120, 121, 122]) {
          expect(whatsNewLines(lastSeen: b, current: 123), four, reason: 'from $b');
          expect(
            decideFirstRun(onboardingSeen: true, lastSeenBuild: b, currentBuild: 123, accountBeforeLaunch: true)
                .view
                ?.lines,
            four,
          );
        }
        expect(whatsNewLines(lastSeen: 123, current: 123), isEmpty);
        expect(
          decideFirstRun(onboardingSeen: true, lastSeenBuild: 123, currentBuild: 123, accountBeforeLaunch: true).view,
          isNull,
        );
        // 122 itself is as it was: 123's lines are not shown early.
        expect(whatsNewLines(lastSeen: 121, current: 122), isEmpty);
      });

      for (final (name, size, top, bottom) in [
        ('SE (1st gen)', const Size(320, 568), 20.0, 0.0),
        ('SE (2nd/3rd gen)', const Size(375, 667), 20.0, 0.0),
        ('13 Pro', const Size(390, 844), 47.0, 34.0),
      ]) {
        for (final ts in [0.824, 1.0, 1.235]) {
          for (final (who, lastSeen) in [('from 107', 107), ('from 114-118', 118), ('from 119-122', 122)]) {
            testWidgets('$who on the $name at $ts: nothing touches', (tester) async {
              tester.view.physicalSize = size * 2;
              tester.view.devicePixelRatio = 2;
              tester.view.padding = FakeViewPadding(top: top * 2, bottom: bottom * 2);
              addTearDown(tester.view.reset);
              final shown = whatsNewLines(lastSeen: lastSeen, current: 123);
              await tester.pumpWidget(
                ProviderScope(
                  child: MaterialApp(
                    theme: AppTheme.dark(),
                    builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(ts)),
                      child: child!,
                    ),
                    home: FirstRunScreen(view: FirstRunView.whatsNew(shown), onContinue: () {}),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
              final scale = figmaScale(tester.element(find.byType(FirstRunScreen)));
              final title = tester.getRect(find.byKey(kFirstRunTitleKey));
              final lines = [for (final l in shown) tester.getRect(find.text(l))];
              final copyEnd = lines.last.bottom;
              final word = tester.getRect(find.text('Continue'));
              final hint = tester.getRect(find.byKey(kFirstRunHintKey));
              final names = tester.getRect(find.byKey(kFirstRunTabNamesKey));
              final onLine = (word.top - (kHomeActionTop + 12) * scale).abs() <= 0.5;
              final scrolls = find.byKey(kFirstRunScrollKey).evaluate().isNotEmpty;

              // The copy: in order, apart, inside the screen.
              expect(lines.first.top, greaterThan(title.bottom));
              for (var i = 1; i < lines.length; i++) {
                expect(lines[i].top, greaterThan(lines[i - 1].bottom));
              }
              for (final r in [title, ...lines]) {
                expect(r.left, greaterThanOrEqualTo(0));
                expect(r.right, lessThanOrEqualTo(size.width));
              }
              expect(scrolls, isFalse, reason: 'the page needs a scroll to reach Continue');
              // Continue: 24 clear of the copy at least.
              final gap = word.top - copyEnd;
              expect(gap, greaterThanOrEqualTo(24 * scale - 0.5));
              // The hint and the names: apart, and on the screen.
              expect(names.top, greaterThanOrEqualTo(hint.bottom));
              expect(names.bottom, lessThanOrEqualTo(size.height));
              // Continue and the hint: without a scroll it is above the
              // hint; with one, it is reached above the hint.
              if (scrolls) {
                await tester.drag(find.byKey(kFirstRunScrollKey), const Offset(0, -2000));
                await tester.pumpAndSettle();
              }
              final reached = tester.getRect(find.text('Continue'));
              expect(reached.bottom, lessThanOrEqualTo(hint.top), reason: 'Continue on the hint');
              // The table in the report.
              // ignore: avoid_print
              print('W123 | $name | $ts | $who | ${shown.length} | ${copyEnd.toStringAsFixed(0)} | '
                  '${word.top.toStringAsFixed(0)} | ${gap.toStringAsFixed(0)} | '
                  '${onLine ? "Home's line" : '24 under copy'} | ${scrolls ? 'yes' : 'no'} | '
                  '${(hint.top - reached.bottom).toStringAsFixed(0)}');
            });
          }
        }
      }
    });

    test('the rule on its own: the line when there is room, else 24 under the copy', () {
      expect(continueTop(copyBottom: 400, line: 448, textInset: 12, gap: 24), 448);
      expect(continueTop(copyBottom: 436, line: 448, textInset: 12, gap: 24), 448);
      expect(continueTop(copyBottom: 437, line: 448, textInset: 12, gap: 24), 449);
      expect(continueTop(copyBottom: 500, line: 448, textInset: 12, gap: 24), 512);
    });

    testWidgets("112's four lines at 1.235 on the 13 Pro no longer touch Continue", (tester) async {
      tester.view.physicalSize = const Size(390 * 2, 844 * 2);
      tester.view.devicePixelRatio = 2;
      tester.view.padding = const FakeViewPadding(top: 47 * 2);
      addTearDown(tester.view.reset);
      const four = [
        "Tap Tasks above the dial to pick what you're working on.",
        "A friend's day is one card now: swipe through it.",
        'See how many friends are in a session too. Turn yours off in More.',
        'Tap a day on your calendar for a simpler view of it.',
      ];
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.235)),
            child: child!,
          ),
          home: FirstRunScreen(view: const FirstRunView.whatsNew(four), onContinue: () {}),
        ),
      ));
      await tester.pumpAndSettle();
      final end = tester.getRect(find.text(four.last)).bottom;
      expect(tester.getRect(find.text('Continue')).top - end, greaterThanOrEqualTo(24 - 0.5));
    });

    testWidgets("Continue stands on the line of Home's Pause and Stop", (tester) async {
      await sized(
        tester,
        1.0,
        const TimerScreen(),
        overrides: [
          tasksRepositoryProvider.overrideWithValue(_Tasks([Task(id: 'a', name: 'Golf', secondsByDay: const {})])),
          sessionLogProvider.overrideWithValue(_Log()),
          liveActivityProvider.overrideWithValue(_SilentCard()),
        ],
      );
      final c = ProviderScope.containerOf(tester.element(find.byType(TimerScreen)));
      c.read(selectedTaskIdProvider.notifier).select('a');
      await tester.pumpAndSettle();
      await c.read(timerControllerProvider.notifier).start();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final pause = tester.getRect(find.text('Pause'));
      final stop = tester.getRect(find.text('Stop'));
      expect(pause.center.dy, closeTo(stop.center.dy, 0.01));

      await sized(tester, 1.0, screen());
      final go = tester.getRect(find.text('Continue'));
      expect(go.center.dy, closeTo(pause.center.dy, 0.01));
      expect(go.center.dx, closeTo(195, 0.01), reason: 'centred');
      expect(tester.widget<Text>(find.text('Continue')).style!.fontWeight, FontWeight.w700);
      expect(kHomeActionTop, 448);
    });

    testWidgets('Home, idle with tasks: "Tap Tasks to start a session"', (tester) async {
      await sized(
        tester,
        1.0,
        const TimerScreen(),
        overrides: [
          tasksRepositoryProvider.overrideWithValue(_Tasks([Task(id: 'a', name: 'Golf', secondsByDay: const {})])),
        ],
      );
      expect(find.text('Tap Tasks to start a session'), findsOneWidget);
      expect(find.text('Pick a task to start a session'), findsNothing);
      expect(kHomeIdleLine, 'Tap Tasks to start a session');
    });
  });
}

class _Store implements FirstRunStore {
  bool? seen;
  int? last;
  final resets = <String>[];

  @override
  Future<bool?> onboardingSeen() async => seen;
  @override
  Future<int?> lastSeenBuild() async => last;
  @override
  Future<void> save({required bool onboardingSeen, int? lastSeenBuild}) async {
    seen = onboardingSeen;
    if (lastSeenBuild != null) last = lastSeenBuild;
  }

  @override
  Future<void> resetOnboarding() async {
    resets.add('onboarding');
    seen = false;
  }

  @override
  Future<void> resetWhatsNew() async {
    resets.add('whatsNew');
    last = null;
  }
}

void _ignoreFirebaseAbsence() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exception.toString().contains('No Firebase App')) return;
    previous?.call(details);
  };
  addTearDown(() => FlutterError.onError = previous);
}

class _Tasks implements TasksRepository {
  _Tasks(this.tasks);
  List<Task> tasks;
  @override
  Future<List<Task>> fetchAll() async => tasks;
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

class _Log implements SessionLog {
  @override
  Future<void> record(SessionRecord session) async {}
  @override
  Future<List<SessionRecord>> forTask(String taskId) async => const [];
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
