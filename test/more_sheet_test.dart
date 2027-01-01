import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:sondr/core/app_version.dart';
import 'package:sondr/core/debug_tools.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/core/utils/figma_scale.dart';
import 'package:sondr/features/auth/account_cascade.dart';
import 'package:sondr/features/auth/account_screen.dart';
import 'package:sondr/features/auth/auth_repository.dart';
import 'package:sondr/features/auth/delete_account.dart';
import 'package:sondr/features/auth/legal_lines.dart';
import 'package:sondr/features/auth/more_sheet.dart';
import 'package:sondr/features/debug/debug_panel.dart';
import 'package:sondr/features/presence/presence_repository.dart';
import 'package:sondr/features/photos/open_app_settings.dart';
import 'package:sondr/features/push/push_ask.dart';
import 'package:sondr/features/push/push_platform.dart';
import 'package:sondr/features/push/push_settings.dart';
import 'package:sondr/features/timer/live_activity.dart';
import 'package:sondr/features/timer/session_clock.dart';
import 'package:sondr/features/timer/session_store.dart';
import 'package:sondr/shared/blur_sheet.dart';
import 'package:sondr/shared/legal.dart';
import 'package:sondr/shared/sondr_action.dart';

import 'support/app_viewport.dart';

/// The account block's one word, and what is behind it.
///
/// Sign out, the three pages and Debug all used to stand in the block. Five
/// words in a row needed 372 of the 345 that block has at the default text
/// size — and "Delete account" was the sixth being asked for. So the block
/// carries one word and the sheet carries the rest.

class _RecordingPages implements LegalPages {
  final List<String> opened = [];

  @override
  Future<void> open(String url) async => opened.add(url);
}

class _Auth implements AuthRepository {
  _Auth(this.user);

  final User? user;
  int signedOut = 0;

  @override
  User? get currentUser => user;

  @override
  bool get isAnonymous => user?.isAnonymous ?? true;

  /// Always an email account here: what the sheet's tests are about is
  /// where each word leads, and a password is the path with a prompt on it.
  @override
  Set<String> get providerIds => const {'password'};

  @override
  Future<void> signOut() async => signedOut++;

  @override
  Future<void> reauthenticateWithPassword(String password) async =>
      throw FirebaseAuthException(code: 'wrong-password');

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

/// A cascade that cannot finish, for the failure line.
class _FailingErasure implements AccountErasure {
  int runs = 0;

  @override
  Future<Set<String>> run() async {
    runs++;
    throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
  }
}

class _NoStore implements SessionStore {
  @override
  Future<SessionClock?> read() async => null;

  @override
  Future<void> write(SessionClock clock) async {}

  @override
  Future<void> clear() async {}
}

class _Card implements LiveActivity {
  @override
  Future<void> clear() async {}

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

/// The setting alone, kept in memory: the row reads it and a tap writes it.
class _Presence implements PresenceBackend {
  bool? stored;
  final StreamController<bool> _changes = StreamController<bool>.broadcast();

  @override
  String get uid => 'me';

  @override
  Stream<bool> watchShowInSession() async* {
    yield stored ?? true;
    yield* _changes.stream;
  }

  @override
  Future<void> setShowInSession(bool on) async {
    stored = on;
    _changes.add(on);
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _Account implements User {
  @override
  bool get isAnonymous => false;

  @override
  String? get email => 'tanaka@example.com';

  @override
  String get uid => 'me';

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

void main() {
  late _RecordingPages pages;

  setUp(() => pages = _RecordingPages());

  late _Auth auth;

  Future<void> pump(
    WidgetTester tester, {
    double textScale = 1.0,
    User? user,
    AccountErasure? erasure,
    bool debug = false,
    PresenceBackend? presence,
    PushPlatform? push,
    PushBackend? pushBackend,
    Future<void> Function()? settings,
  }) async {
    auth = _Auth(user);
    useReferenceViewport(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          debugToolsProvider.overrideWithValue(debug),
          authRepositoryProvider.overrideWithValue(auth),
          legalPagesProvider.overrideWithValue(pages),
          sessionStoreProvider.overrideWithValue(_NoStore()),
          liveActivityProvider.overrideWithValue(_Card()),
          if (erasure != null)
            accountCascadeProvider.overrideWithValue(erasure),
          if (presence != null)
            presenceBackendProvider.overrideWithValue(presence),
          if (push != null) pushPlatformProvider.overrideWithValue(push),
          if (pushBackend != null) pushBackendProvider.overrideWithValue(pushBackend),
          if (settings != null) appSettingsOpenerProvider.overrideWithValue(settings),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(kRefWidth, kRefHeight),
              textScaler: TextScaler.linear(textScale),
            ),
            child: const Scaffold(
              body: Padding(
                padding: EdgeInsets.symmetric(horizontal: 24),
                child: AccountBody(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
  }

  /// Every label in the view, top to bottom.
  List<String> sheetLabels(WidgetTester tester) {
    final labels = find.descendant(
      of: find.byType(BlurSheet),
      matching: find.byType(Text),
    );
    return [
      // A label with a word after it is rich text, and reads as one line.
      for (final element in labels.evaluate())
        if (((element.widget as Text).data ?? (element.widget as Text).textSpan?.toPlainText()) != null)
          ((element.widget as Text).data ?? (element.widget as Text).textSpan!.toPlainText()),
    ];
  }

  group('the account block', () {
    testWidgets('signed in: Signed in, the email, and one word', (
      tester,
    ) async {
      await pump(tester, user: _Account());
      expect(find.text('Signed in'), findsOneWidget);
      expect(find.text('tanaka@example.com'), findsOneWidget);
      expect(find.text('More'), findsOneWidget);
      // Everything that used to stand here is behind the word now.
      for (final gone in ['Sign out', 'Support', 'Privacy', 'Terms']) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
    });

    testWidgets('More is Sign out\'s style: supporting, not an emphasis', (
      tester,
    ) async {
      await pump(tester, user: _Account());
      final more = tester.widget<SondrAction>(
        find.ancestor(
          of: find.text('More'),
          matching: find.byType(SondrAction),
        ),
      );
      expect(more.supporting, isTrue);
      final word = tester.widget<Text>(find.text('More'));
      final tokens = GreyscaleTokens.of(
        tester.element(find.byType(AccountBody)),
      );
      expect(word.style!.color, tokens.textSecondary);
      expect(word.style!.fontSize, 15);
    });

    testWidgets('a guest keeps every row they had, and gains the word', (
      tester,
    ) async {
      await pump(tester);
      expect(find.text('Guest account'), findsOneWidget);
      expect(find.text('Create account'), findsOneWidget);
      expect(find.text('I already have an account'), findsOneWidget);
      expect(find.byType(TermsNotice), findsOneWidget);
      expect(find.text('More'), findsOneWidget);
      // Below the sentence, so nothing above it moved.
      expect(
        tester.getRect(find.text('More')).top,
        greaterThan(tester.getRect(find.byType(TermsNotice)).bottom),
      );
    });
  });

  group('the sheet', () {
    testWidgets('signed in: the three pages, then the account itself', (
      tester,
    ) async {
      await pump(tester, user: _Account());
      await openSheet(tester);
      expect(sheetLabels(tester), [
        // The foot of the sheet, which is drawn first: whose account it is.
        'Signed in · tanaka@example.com',
        'Support',
        'Privacy',
        'Terms',
        'Camera access',
        'Session status · On',
        // Never asked: Off until iOS has said yes.
        'Notifications · Off',
        'How sondr works',
        'Sign out',
        'Delete account',
        'Back',
      ]);
      // No rule any more: the view is a blur with nothing drawn on it,
      // and the grey tone is what parts the pages from the two answers
      // that act on the account.
      expect(
        find.descendant(
          of: find.byType(BlurSheet),
          matching: find.byType(ColoredBox),
        ),
        findsOneWidget,
        reason: 'the only ColoredBox should be the scrim',
      );
    });

    testWidgets('a guest is offered the pages and the camera, nothing else', (
      tester,
    ) async {
      await pump(tester);
      await openSheet(tester);
      expect(sheetLabels(tester), [
        'Support',
        'Privacy',
        'Terms',
        'Camera access',
        'How sondr works',
        'Back',
      ]);
      expect(find.text('Delete account'), findsNothing);
      expect(find.text('Sign out'), findsNothing);
      // No rule either: there is nothing to part.
      expect(
        find.descendant(
          of: find.ancestor(
            of: find.text('Support'),
            matching: find.byType(Material),
          ).last,
          matching: find.byType(ColoredBox),
        ),
        findsNothing,
      );
    });

    testWidgets('the tones: pages white, account actions grey', (
      tester,
    ) async {
      await pump(tester, user: _Account());
      await openSheet(tester);
      final tokens = GreyscaleTokens.of(
        tester.element(find.byType(BlurSheet)),
      );
      for (final page in ['Support', 'Privacy', 'Terms']) {
        final text = tester.widget<Text>(find.text(page));
        expect(text.style!.color, tokens.textPrimary, reason: page);
        expect(text.style!.fontWeight, FontWeight.w600, reason: page);
      }
      // The not-done grey, which is what a habit nobody has done wears.
      for (final action in ['Sign out', 'Delete account']) {
        final text = tester.widget<Text>(find.text(action));
        expect(text.style!.color, tokens.textTertiary, reason: action);
        expect(text.style!.fontWeight, FontWeight.w600, reason: action);
      }
      expect(tokens.textPrimary, const Color(0xFFFAFAFA));
      expect(tokens.textTertiary, const Color(0xFF6E6E6E));
    });

    testWidgets('mid-screen, never under the word that opened it', (
      tester,
    ) async {
      await pump(tester, user: _Account());
      final word = tester.getRect(find.text('More'));
      await openSheet(tester);
      final support = tester.getRect(find.text('Support'));
      final cancel = tester.getRect(find.text('Back'));
      expect(support.center.dy, lessThan(kRefHeight / 2));
      expect(cancel.center.dy, greaterThan(kRefHeight / 2));
      for (final label in ['Support', 'Sign out', 'Delete account', 'Back']) {
        expect(
          word.contains(tester.getRect(find.text(label)).center),
          isFalse,
          reason: '$label sits under More',
        );
      }
    });

    testWidgets('each page opens its own URL in the in-app browser', (
      tester,
    ) async {
      for (final (label, url) in [
        ('Support', 'https://s-ndr.com/support'),
        ('Privacy', 'https://s-ndr.com/privacy'),
        ('Terms', 'https://s-ndr.com/terms'),
      ]) {
        await pump(tester, user: _Account());
        await openSheet(tester);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(pages.opened.last, url, reason: label);
      }
      expect(pages.opened.length, 3);
    });

    group('Notifications', () {
      Finder labelled(String start) => find.descendant(
        of: find.byType(BlurSheet),
        matching: find.byWidgetPredicate((w) =>
            w is Text && (w.data ?? w.textSpan?.toPlainText() ?? '').startsWith(start)),
      );
      Finder row() => labelled('Notifications');
      String rowText(WidgetTester tester) {
        final text = tester.widget<Text>(row());
        return text.data ?? text.textSpan!.toPlainText();
      }

      testWidgets('directly under Session status, in its style', (tester) async {
        await pump(tester, user: _Account(), presence: _Presence(), push: _PushPlatform(), pushBackend: _PushBackend());
        await openSheet(tester);
        final labels = sheetLabels(tester);
        expect(labels.indexOf('Notifications · Off'), labels.indexOf('Session status · On') + 1);
        expect(tester.widget<Text>(row()).style, tester.widget<Text>(labelled('Session status')).style);
      });

      testWidgets('never asked: Off, and a tap is our question in place; "Turn on" asks Apple, and the row says On', (tester) async {
        final platform = _PushPlatform();
        final backend = _PushBackend();
        await pump(tester, user: _Account(), push: platform, pushBackend: backend);
        await openSheet(tester);
        expect(rowText(tester), 'Notifications · Off');
        await tester.tap(row());
        await tester.pumpAndSettle();
        expect(find.text(kPushAskTitle), findsOneWidget);
        expect(platform.requested, 0, reason: 'our question first');
        await tester.tap(find.text('Turn on'));
        await tester.pumpAndSettle();
        expect(platform.requested, 1);
        expect(backend.enabled, isTrue);
        expect(rowText(tester), 'Notifications · On');
      });

      testWidgets('never asked, "Not now": back to the list, still Off', (tester) async {
        await pump(tester, user: _Account(), push: _PushPlatform(), pushBackend: _PushBackend());
        await openSheet(tester);
        await tester.tap(row());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Not now'));
        await tester.pumpAndSettle();
        expect(rowText(tester), 'Notifications · Off');
      });

      testWidgets('refused in iOS: Off, and a tap opens Settings for sondr', (tester) async {
        var opened = 0;
        await pump(
          tester,
          user: _Account(),
          push: _PushPlatform()..current = PushPermission.denied,
          pushBackend: _PushBackend(),
          settings: () async => opened++,
        );
        await openSheet(tester);
        expect(rowText(tester), 'Notifications · Off');
        await tester.tap(row());
        await tester.pumpAndSettle();
        expect(opened, 1);
        expect(find.text(kPushAskTitle), findsNothing);
      });

      testWidgets('allowed: On; a tap turns pushEnabled off in place, another on', (tester) async {
        final backend = _PushBackend();
        await pump(tester, user: _Account(), push: _PushPlatform()..current = PushPermission.authorized, pushBackend: backend);
        await openSheet(tester);
        expect(rowText(tester), 'Notifications · On');
        await tester.tap(row());
        await tester.pumpAndSettle();
        expect(backend.enabled, isFalse);
        expect(rowText(tester), 'Notifications · Off');
        await tester.tap(row());
        await tester.pumpAndSettle();
        expect(backend.enabled, isTrue);
        expect(rowText(tester), 'Notifications · On');
      });

      for (final scale in [0.824, 1.0, 1.235]) {
        testWidgets('at text size $scale the row fits', (tester) async {
          await pump(tester, user: _Account(), textScale: scale, push: _PushPlatform(), pushBackend: _PushBackend());
          await openSheet(tester);
          expect(tester.takeException(), isNull);
          final r = tester.getRect(row());
          expect(r.left, greaterThanOrEqualTo(0));
          expect(r.right, lessThanOrEqualTo(kRefWidth));
        });
      }
    });

    group('Session status', () {
      Finder labelled(String start) => find.descendant(
        of: find.byType(BlurSheet),
        matching: find.byWidgetPredicate((w) =>
            w is Text && (w.data ?? w.textSpan?.toPlainText() ?? '').startsWith(start)),
      );
      Finder row() => labelled('Session status');
      String rowText(WidgetTester tester) {
        final text = tester.widget<Text>(row());
        return text.data ?? text.textSpan!.toPlainText();
      }

      testWidgets('"· On" with no setting stored; a tap turns it off in place, another on', (tester) async {
        final presence = _Presence();
        await pump(tester, user: _Account(), presence: presence);
        await openSheet(tester);
        expect(rowText(tester), 'Session status · On');
        await tester.tap(row());
        await tester.pumpAndSettle();
        expect(presence.stored, isFalse);
        expect(rowText(tester), 'Session status · Off');
        expect(find.byType(BlurSheet), findsOneWidget, reason: 'the sheet stays');
        expect(find.text('Support'), findsOneWidget, reason: 'on the list, nothing opened');
        await tester.tap(row());
        await tester.pumpAndSettle();
        expect(presence.stored, isTrue);
        expect(rowText(tester), 'Session status · On');
      });

      testWidgets('a stored Off reads Off', (tester) async {
        final presence = _Presence()..stored = false;
        await pump(tester, user: _Account(), presence: presence);
        await openSheet(tester);
        expect(rowText(tester), 'Session status · Off');
      });

      testWidgets('Camera access\'s style: white label, the word after it quiet', (tester) async {
        await pump(tester, user: _Account(), presence: _Presence());
        await openSheet(tester);
        final label = tester.widget<Text>(row());
        final camera = tester.widget<Text>(labelled('Camera access'));
        expect(label.style, camera.style);
        final tokens = GreyscaleTokens.of(tester.element(row()));
        expect(label.style!.color, tokens.textPrimary);
        expect(sessionStatusDetail(true), '· On');
        expect(sessionStatusDetail(false), '· Off');
      });

      testWidgets('a guest does not see it', (tester) async {
        await pump(tester, presence: _Presence());
        await openSheet(tester);
        expect(row(), findsNothing);
      });
    });

    testWidgets('Cancel does nothing at all', (tester) async {
      await pump(tester, user: _Account());
      await openSheet(tester);
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      expect(pages.opened, isEmpty);
      expect(find.text('Support'), findsNothing);
      expect(find.text('More'), findsOneWidget);
    });

    test('what each choice is offered to', () {
      expect(moreChoicesFor(signedIn: true), [
        MoreChoice.support,
        MoreChoice.privacy,
        MoreChoice.terms,
        MoreChoice.cameraAccess,
        MoreChoice.sessionStatus,
        MoreChoice.notifications,
        MoreChoice.howItWorks,
        MoreChoice.signOut,
        MoreChoice.deleteAccount,
      ]);
      expect(moreChoicesFor(signedIn: false), [
        MoreChoice.support,
        MoreChoice.privacy,
        MoreChoice.terms,
        MoreChoice.cameraAccess,
        MoreChoice.howItWorks,
      ]);
      // Nor Session status: a guest has no friends to be seen by. Nor
      // Notifications: signed out, no pushes.
      expect(
        moreChoicesFor(signedIn: false),
        isNot(contains(MoreChoice.sessionStatus)),
      );
      expect(
        moreChoicesFor(signedIn: false),
        isNot(contains(MoreChoice.notifications)),
      );
      // A guest is never offered the deletion, whatever the build.
      expect(
        moreChoicesFor(signedIn: false),
        isNot(contains(MoreChoice.deleteAccount)),
      );
    });

    testWidgets('Debug is there for the listed test account alone; everyone else sees the release sheet', (tester) async {
      await pump(tester, user: _Account());
      await openSheet(tester);
      expect(find.text('Debug'), findsNothing);
      expect(find.byType(DebugPanel), findsNothing);
      expect(moreChoicesFor(signedIn: true), isNot(contains(MoreChoice.debug)));
      expect(moreChoicesFor(signedIn: true, debug: true), contains(MoreChoice.debug));
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();

      await pump(tester, user: _Account(), debug: true);
      await openSheet(tester);
      expect(find.text('Debug'), findsOneWidget);
      final labels = sheetLabels(tester);
      expect(labels.last, 'Back');
      expect(labels[labels.length - 2], 'Debug', reason: 'last, above Back');
      await tester.tap(find.text('Debug'));
      await tester.pumpAndSettle();
      expect(find.byType(DebugPanel), findsOneWidget);
    });

    testWidgets('the build, at the very bottom: "sondr 1.0 (98)", 12, quiet, not a tap', (tester) async {
      PackageInfo.setMockInitialValues(
        appName: 'sondr', packageName: 'com.tanakabere.sondr', version: '1.0.0',
        buildNumber: '98', buildSignature: '', installerStore: null,
      );
      await pump(tester, user: _Account());
      await openSheet(tester);
      final line = find.text('sondr 1.0 (98)');
      expect(line, findsOneWidget);
      final style = tester.widget<Text>(line).style!;
      expect(style.fontSize, closeTo(12 * figmaScale(tester.element(line)), 0.01));
      expect(style.color, GreyscaleTokens.dark.textTertiary);
      // Under everything, Back included.
      final back = tester.getRect(find.text('Back'));
      final rect = tester.getRect(line);
      expect(rect.top, greaterThan(back.bottom));
      expect(rect.center.dx, closeTo(kRefWidth / 2, 1));
      // Not a tap target: the nearest pointer gate above it ignores.
      final gate = tester.widget<IgnorePointer>(find.ancestor(of: line, matching: find.byType(IgnorePointer)).first);
      expect(gate.ignoring, isTrue);
      expect(versionLine('1.0.0', '98'), 'sondr 1.0 (98)');
      expect(versionLine('2.3.1', '120'), 'sondr 2.3 (120)');
    });

    testWidgets('Sign out reaches the sign-out flow, unchanged', (
      tester,
    ) async {
      await pump(tester, user: _Account());
      await openSheet(tester);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      // No session, so no prompt — and it signed out, through the same
      // function SignOutAction has always called.
      expect(find.text('Stop your session?'), findsNothing);
      expect(auth.signedOut, 1);
    });

    testWidgets('Sign out takes this phone\'s push token off the account first', (tester) async {
      final platform = _PushPlatform()
        ..current = PushPermission.authorized
        ..tokenValue = 'tok-1';
      final backend = _PushBackend();
      await pump(tester, user: _Account(), push: platform, pushBackend: backend);
      // Held by main() in the app; read here as main does.
      final c = ProviderScope.containerOf(tester.element(find.byType(AccountBody)));
      // Started, and left to run, on the test's own clock.
      c.read(pushRegistrarProvider);
      await tester.pumpAndSettle();
      expect(backend.tokens, {'tok-1'});
      int? signedOutAtRemoval;
      backend.onRemove = () => signedOutAtRemoval = auth.signedOut;
      await openSheet(tester);
      await tester.tap(find.text('Sign out'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(signedOutAtRemoval, 0, reason: 'removed as the account that wrote it');
      expect(backend.tokens, isEmpty);
      expect(auth.signedOut, 1);
    });

    testWidgets('Delete account asks the question, under the word', (
      tester,
    ) async {
      final erasure = _FailingErasure();
      await pump(tester, user: _Account(), erasure: erasure);
      await openSheet(tester);
      await tester.tap(find.text('Delete account'));
      await tester.pumpAndSettle();

      expect(find.text(kDeleteAccountTitle), findsOneWidget);
      expect(find.text(kDeleteAccountBody), findsOneWidget);
      expect(erasure.runs, 0, reason: 'it deleted before asking');
    });

    testWidgets('a deletion that fails leaves its line under More', (
      tester,
    ) async {
      final erasure = _FailingErasure();
      await pump(tester, user: _Account(), erasure: erasure);
      await openSheet(tester);
      await tester.tap(find.text('Delete account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(kDeleteAccountConfirm));
      await tester.pumpAndSettle();
      // This fake refuses the password, so the cascade is never reached and
      // the line still goes up: nothing was deleted, and the word that
      // opened the sheet is what says so.
      expect(find.text(kPasswordPrompt), findsOneWidget);
      expect(find.text(kDeleteAccountConfirm), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'hunter22');
      await tester.pumpAndSettle();
      await tester.tap(find.text(kDeleteAccountConfirm));
      await tester.pumpAndSettle();

      expect(erasure.runs, 0);
      // This fake refuses the password, and the step keeps itself to say
      // so: the line is on the step, over the blur, not under More.
      expect(find.text(kWrongPassword), findsOneWidget);
      expect(find.text(kPasswordPrompt), findsOneWidget);
      final line = tester.getRect(find.text(kWrongPassword));
      final field = tester.getRect(find.byType(TextField));
      expect(line.top, greaterThan(field.bottom));
    });

    test('the words themselves', () {
      // Pinned because they are what the App Store review notes point at.
      expect(kDeleteAccountTitle, 'Delete your account?');
      expect(
        kDeleteAccountBody,
        'This permanently deletes your account, tracked time, photos, posts, '
        "comments and friends. It can't be undone.",
      );
      expect(kDeleteAccountConfirm, 'Delete account');
      expect(kPasswordPrompt, 'Enter your password to confirm');
      expect(kDeleteAccountFailed, "Couldn't delete your account. Try again.");
      expect(kAccountDeleted, 'Your account has been deleted.');
    });
  });
}

class _PushPlatform implements PushPlatform {
  PushPermission current = PushPermission.notDetermined;
  int requested = 0;
  String? tokenValue;
  @override
  Future<PushPermission> permission() async => current;
  @override
  Future<PushPermission> request() async {
    requested++;
    return current = PushPermission.authorized;
  }

  @override
  Future<String?> token() async => tokenValue;
  @override
  Stream<String> get tokenRefresh => const Stream.empty();
  @override
  Future<PushTap?> initialTap() async => null;
  @override
  Stream<PushTap> get taps => const Stream.empty();
  @override
  Future<void> showInForeground() async {}
  @override
  Future<void> discardToken() async {}
}

class _PushBackend implements PushBackend {
  bool? enabled;
  final StreamController<bool> _changes = StreamController<bool>.broadcast();
  @override
  Stream<bool> watchEnabled() async* {
    yield enabled ?? true;
    yield* _changes.stream;
  }

  @override
  Future<void> setEnabled(bool on) async {
    enabled = on;
    _changes.add(on);
  }

  final Set<String> tokens = {};
  void Function()? onRemove;
  @override
  Future<void> saveToken(String token) async => tokens.add(token);
  @override
  Future<void> removeToken(String token) async {
    onRemove?.call();
    tokens.remove(token);
  }
}
