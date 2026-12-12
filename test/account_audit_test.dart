import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/features/auth/account_cascade.dart';
import 'package:sondr/features/auth/account_switch.dart';
import 'package:sondr/features/auth/auth_repository.dart';
import 'package:sondr/features/auth/delete_account.dart';
import 'package:sondr/features/auth/handle_screen.dart';
import 'package:sondr/features/auth/models/profile.dart';
import 'package:sondr/features/auth/profile_repository.dart';
import 'package:sondr/features/auth/sign_out_action.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/notifications/notifications_repository.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/profile/milestone_strip.dart';
import 'package:sondr/features/profile/profile_screen.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/timer/home_notice.dart';
import 'package:sondr/features/timer/live_activity.dart';
import 'package:sondr/features/timer/session_clock.dart';
import 'package:sondr/features/timer/session_store.dart';
import 'package:sondr/features/timer/timer_controller.dart';
import 'package:sondr/features/timer/timer_screen.dart';

/// The account changing hands, driven the way the phone drives it: from
/// the REAL Profile page, so the ref behind More and behind the Apple
/// button belongs to a widget the account switch takes down.
///
/// Every test here failed before build 118. The older tests for the same
/// flows start the switch from a widget outside the page that goes blank,
/// which is why none of them saw it: a ref whose widget is gone throws,
/// and after every sign-out, deletion and Apple sign-in begun on Profile
/// the auth call landed and everything after it was skipped.
void main() {
  late _Uid uid;
  late _Auth auth;
  late _Caches caches;
  late _Store store;
  late _Card card;
  late _Erasure erasure;
  late ProviderContainer container;
  late bool online;

  Future<void> pump(
    WidgetTester tester, {
    required bool guest,
    Widget screen = const ProfileScreen(),
    SessionClock? session,
  }) async {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exception.toString().contains('No Firebase App')) return;
      previous?.call(details);
    };
    addTearDown(() => FlutterError.onError = previous);
    tester.view.physicalSize = const Size(393 * 3, 852 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    uid = _Uid(guest ? 'guest-anon' : 'ada-uid');
    auth = _Auth(uid)
      ..user = guest ? 'guest-anon' : 'ada-uid'
      ..anonymous = guest;
    caches = _Caches();
    store = _Store()..saved = session;
    card = _Card();
    erasure = _Erasure();
    online = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          _uidProvider.overrideWith(() => uid),
          currentUidProvider.overrideWith((ref) => ref.watch(_uidProvider)),
          authUserProvider.overrideWith((ref) => const Stream<User?>.empty()),
          isGuestProvider.overrideWith((ref) {
            ref.watch(authRefreshProvider);
            ref.watch(_uidProvider);
            return auth.anonymous;
          }),
          authRepositoryProvider.overrideWithValue(auth),
          connectionCheckProvider.overrideWithValue(() async => online),
          sessionStoreProvider.overrideWithValue(store),
          liveActivityProvider.overrideWithValue(card),
          accountCascadeProvider.overrideWithValue(erasure),
          localCachesProvider.overrideWithValue(caches),
          tasksProvider.overrideWith(_Tasks.new),
          currentProfileProvider.overrideWith((ref) async {
            final u = ref.watch(currentUidProvider);
            await Future<void>.delayed(const Duration(milliseconds: 40));
            return u == 'ada-uid'
                ? const Profile(uid: 'ada-uid', username: 'ada', displayName: 'Ada')
                : null;
          }),
          galleryPreviewProvider.overrideWith((ref) async => const []),
          collagesListProvider.overrideWith((ref) async => const []),
          milestoneStripProvider.overrideWith((ref) async => const []),
          friendshipsProvider.overrideWith((ref) => Stream.value(const [])),
          feedProvider.overrideWithValue(const AsyncValue.data([])),
          myNotificationsProvider.overrideWith((ref) => Stream.value(const [])),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Builder(builder: (context) {
            container = ProviderScope.containerOf(context);
            return Scaffold(
              body: screen,
              // A sign-in from another screen, as the email form does it.
              floatingActionButton: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => switchAccount(
                    ref,
                    () => auth.becomeAccount('ada-uid'),
                    replacesGuest: true,
                  ),
                  child: const Text('sign-in-as-ada'),
                ),
              ),
            );
          }),
        ),
      ),
    );
    // The timer is always alive in the app (Home is always mounted).
    await container.read(timerControllerProvider.notifier).restored;
    await tester.pumpAndSettle();
  }

  Future<void> scrollTo(WidgetTester tester, String label) async {
    await tester.scrollUntilVisible(find.text(label), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
  }

  Future<void> openMore(WidgetTester tester) async {
    await scrollTo(tester, 'More');
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
  }

  Future<void> frames(WidgetTester tester, [int n = 120]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  final started = DateTime.now().subtract(const Duration(minutes: 30));
  final pausedSession = SessionClock(
    startedAt: started,
    pausedAt: started.add(const Duration(minutes: 20)),
    taskId: 'guest-task',
    taskName: 'Guitar',
  );

  group('Sign in with Apple on the Profile tab', () {
    testWidgets('a new Apple ID links the guest, re-asks "guest?", and goes on to pick a handle', (tester) async {
      await pump(tester, guest: true);
      auth.existingAccount = false;
      await scrollTo(tester, 'Sign in with Apple');
      await tester.tap(find.text('Sign in with Apple'));
      await frames(tester);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(auth.anonymous, isFalse, reason: 'the link landed');
      expect(container.read(authRefreshProvider), 1, reason: '"guest?" was not asked again');
      expect(find.byType(HandleScreen), findsOneWidget,
          reason: 'a new Apple account was never sent to claim a handle');
      // The name Apple hands over once reaches the handle screen.
      expect(tester.widget<HandleScreen>(find.byType(HandleScreen)).suggestedDisplayName, 'Ada L');
      // Pushed over the shell, not in place of it.
      expect(find.byType(ProfileScreen, skipOffstage: false), findsOneWidget,
          reason: 'the handle screen replaced the app\'s only route');
    });

    testWidgets('an Apple ID that already has an account: asked about the guest\'s session, then signed in, session gone', (tester) async {
      await pump(tester, guest: true, session: pausedSession);
      expect(container.read(timerControllerProvider).isActive, isTrue);
      auth.existingAccount = true;
      await scrollTo(tester, 'Sign in with Apple');
      await tester.tap(find.text('Sign in with Apple'));
      await frames(tester, 40);

      // The question, asked after the page the button was on went blank.
      expect(find.text('Replace guest progress?'), findsOneWidget);
      expect(
        find.text('You have a session in progress as a guest. '
            'Signing in ends it, and its time is lost.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Sign in anyway'));
      await frames(tester);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(auth.user, 'ada-uid', reason: 'still a guest');
      expect(container.read(timerControllerProvider).isActive, isFalse,
          reason: 'the guest\'s session came along');
      expect(store.saved, isNull, reason: 'and is still stored for the Lock Screen');
      expect(card.cleared, greaterThan(0), reason: 'its Lock Screen card was left up');
      expect(container.read(accountSwitchProvider), isNull, reason: 'the page never came back');
    });

    testWidgets('saying no to the question changes nothing', (tester) async {
      await pump(tester, guest: true, session: pausedSession);
      auth.existingAccount = true;
      await scrollTo(tester, 'Sign in with Apple');
      await tester.tap(find.text('Sign in with Apple'));
      await frames(tester, 40);
      await tester.tap(find.text('Cancel'));
      await frames(tester);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(auth.user, 'guest-anon');
      expect(store.saved, isNotNull, reason: 'the session was thrown away without a sign-in');
      expect(container.read(timerControllerProvider).isActive, isTrue);
    });

    testWidgets('a failure after the page went blank is still said, under the button', (tester) async {
      await pump(tester, guest: true);
      auth.appleFails = true;
      await scrollTo(tester, 'Sign in with Apple');
      await tester.tap(find.text('Sign in with Apple'));
      await frames(tester);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await scrollTo(tester, 'Sign in with Apple');
      expect(find.textContaining('Could not sign in with Apple'), findsOneWidget);
    });
  });

  group('a guest\'s session and a sign-in that replaces the guest', () {
    testWidgets('the paused session is thrown away with its card, and Home has its controls', (tester) async {
      await pump(tester, guest: true, screen: const TimerScreen(), session: pausedSession);
      expect(find.text('Resume'), findsOneWidget, reason: 'the guest sees their paused session');

      await tester.tap(find.text('sign-in-as-ada'));
      await frames(tester);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(container.read(currentUidProvider), 'ada-uid');
      expect(container.read(timerControllerProvider).isActive, isFalse);
      expect(store.saved, isNull, reason: 'a relaunch would restore the guest\'s session');
      expect(card.cleared, greaterThan(0));
      expect(container.read(selectedTaskIdProvider), isNull);
      expect(find.text('paused'), findsNothing, reason: 'Home still shows the guest\'s session');

      // And Home works: the account picks its own task and can start it.
      container.read(selectedTaskIdProvider.notifier).select('golf');
      await tester.pumpAndSettle();
      expect(find.text('Start'), findsOneWidget, reason: 'Home has no way to start a session');
    });

    testWidgets('a guest made an account in place (same uid) keeps the session', (tester) async {
      await pump(tester, guest: true, screen: const TimerScreen(), session: pausedSession);
      await switchAccountIn(container, () async => auth.anonymous = false, replacesGuest: true);
      await frames(tester);
      await tester.pumpAndSettle();
      expect(container.read(timerControllerProvider).isActive, isTrue);
      expect(store.saved, isNotNull);
    });
  });

  group('Sign out, from the real More', () {
    testWidgets('no error, no false "Couldn\'t save your session", and the guest\'s page arrives', (tester) async {
      await pump(tester, guest: false);
      await openMore(tester);
      await tester.tap(find.text('Sign out'));
      await frames(tester);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull, reason: 'sign-out threw after the auth call');
      expect(auth.signedOut, 1);
      expect(auth.user, 'guest-anon');
      expect(find.textContaining("Couldn't"), findsNothing);
      expect(find.text(kSignOutNeedsConnection), findsNothing);
      expect(container.read(accountSwitchProvider), isNull);
      expect(find.text('Guest account', skipOffstage: false), findsOneWidget);
    });

    testWidgets('with a session: stopped, signed out — and nothing said', (tester) async {
      // Paused the moment it began: nothing to credit, so what is under
      // test is the sign-out after the stop, not the save (which
      // sign_out_session_test covers).
      final held = SessionClock(startedAt: started, pausedAt: started, taskId: 'golf', taskName: 'Golf');
      await pump(tester, guest: false, session: held);
      container.read(selectedTaskIdProvider.notifier).select('golf');
      await tester.pumpAndSettle();
      await openMore(tester);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop and sign out'));
      await frames(tester);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(auth.signedOut, 1);
      expect(store.saved, isNull);
      expect(find.textContaining("Couldn't save your session"), findsNothing);
    });

    testWidgets('offline: refused before anything is signed out, with the line under More', (tester) async {
      await pump(tester, guest: false);
      online = false;
      await openMore(tester);
      await tester.tap(find.text('Sign out'));
      await frames(tester);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(auth.signedOut, 0, reason: 'it signed out with no way to sign a guest in');
      expect(auth.user, 'ada-uid');
      expect(find.text(kSignOutNeedsConnection), findsOneWidget);
    });

    testWidgets('offline with a session: refused before the session is touched', (tester) async {
      final running = SessionClock(startedAt: started, taskId: 'golf', taskName: 'Golf');
      await pump(tester, guest: false, session: running);
      online = false;
      await openMore(tester);
      await tester.tap(find.text('Sign out'));
      await frames(tester);
      await tester.pumpAndSettle();

      expect(find.text('Stop your session?'), findsNothing);
      expect(auth.signedOut, 0);
      expect(store.saved, isNotNull, reason: 'the session was stopped for a sign-out that did not happen');
      expect(find.text(kSignOutNeedsConnection), findsOneWidget);
    });
  });

  testWidgets('the connection dropping between the check and the sign-out is reported, never thrown', (tester) async {
    final failing = _Auth(_Uid('ada-uid'))..signOutFails = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionStoreProvider.overrideWithValue(_Store()),
          liveActivityProvider.overrideWithValue(_Card()),
          authRepositoryProvider.overrideWithValue(failing),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(body: Center(child: SignOutAction())),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'the failure escaped runSignOut');
    expect(find.text(kSignOutNeedsConnection), findsOneWidget);
  });

  group('Delete account, from the real More', () {
    Future<void> deleteThroughMore(WidgetTester tester) async {
      await openMore(tester);
      await tester.ensureVisible(find.text('Delete account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete account'));
      await tester.pumpAndSettle();
    }

    Future<void> confirmWithPassword(WidgetTester tester) async {
      await tester.tap(find.text(kDeleteAccountConfirm));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'hunter2');
      await tester.pump();
      await tester.tap(find.text(kDeleteAccountConfirm));
      await frames(tester, 160);
      await tester.pumpAndSettle();
    }

    testWidgets('deleted: says so on Home, and that account\'s photo cache is cleared', (tester) async {
      await pump(tester, guest: false);
      await deleteThroughMore(tester);
      await confirmWithPassword(tester);

      expect(tester.takeException(), isNull);
      expect(auth.deleted, 1);
      expect(auth.user, 'guest-anon');
      expect(lastDeleteError, isNull, reason: 'a finished deletion was reported as a failure');
      expect(caches.cleared, 1, reason: 'the deleted account\'s caches stayed on the phone');
      expect(caches.urls, {'https://example.com/ada.jpg'}, reason: 'the account\'s own photo URLs');
      expect(container.read(homeNoticeProvider), kAccountDeleted);
      expect(find.textContaining("Couldn't delete"), findsNothing);
    });

    testWidgets('offline: refused before the question, nothing deleted, the line under More', (tester) async {
      await pump(tester, guest: false);
      online = false;
      await deleteThroughMore(tester);
      await frames(tester);
      await tester.pumpAndSettle();

      expect(find.text(kDeleteAccountTitle), findsNothing, reason: 'it asked with no way to finish');
      expect(erasure.runs, 0);
      expect(auth.deleted, 0);
      expect(find.text(kDeleteNeedsConnection), findsOneWidget);
    });

    testWidgets('the fresh guest failing to sign in does not turn a finished deletion into a failure', (tester) async {
      await pump(tester, guest: false);
      auth.anonFails = true;
      await deleteThroughMore(tester);
      await confirmWithPassword(tester);
      // The switch gives up waiting for an account that is not coming.
      await tester.pump(kAccountSwitchTimeout);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(auth.deleted, 1);
      expect(lastDeleteError, isNull);
      expect(caches.cleared, 1);
      expect(container.read(homeNoticeProvider), kAccountDeleted);
    });
  });
}

class _Uid extends Notifier<String?> {
  _Uid(this.initial);
  final String? initial;
  @override
  String? build() => initial;
  void set(String? uid) => state = uid;
}

final _uidProvider = NotifierProvider<_Uid, String?>(() => _Uid(null));

class _Tasks extends TasksController {
  @override
  Future<List<Task>> build() async {
    final uid = ref.watch(currentUidProvider);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    return uid == 'ada-uid'
        ? [const Task(id: 'golf', name: 'Golf')]
        : [const Task(id: 'guest-task', name: 'Guitar')];
  }
}

/// The auth object: synchronous, and ahead of its own stream.
class _Auth implements AuthRepository {
  _Auth(this.uid);
  final _Uid uid;
  String? user = 'ada-uid';
  bool anonymous = false;
  int signedOut = 0;
  int deleted = 0;
  bool existingAccount = false;
  bool appleFails = false;
  bool signOutFails = false;
  bool anonFails = false;

  @override
  User? get currentUser => user == null ? null : _FakeUser(user!, anonymous);
  @override
  bool get isAnonymous => anonymous;
  @override
  Set<String> get providerIds => const {'password'};
  @override
  Future<void> reauthenticateWithPassword(String password) async {}

  Future<void> becomeAccount(String id) async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    user = id;
    anonymous = false;
    uid.set(id);
  }

  Future<void> _toGuest() async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    user = 'guest-anon';
    anonymous = true;
    uid.set('guest-anon');
  }

  @override
  Future<AppleSignInResult> signInWithApple({Future<bool> Function()? confirmReplaceGuest}) async {
    // Apple's sheet: a moment on screen, long enough for the blank.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (appleFails) throw FirebaseAuthException(code: 'invalid-credential');
    if (!existingAccount) {
      anonymous = false; // linked in place, same uid
      return const AppleSignInResult(displayName: 'Ada L');
    }
    // credential-already-in-use: ask before replacing the guest.
    if (!await confirmReplaceGuest!()) return const AppleSignInResult(cancelled: true);
    await becomeAccount('ada-uid');
    return const AppleSignInResult();
  }

  @override
  Future<void> signOut() async {
    if (signOutFails) throw FirebaseAuthException(code: 'network-request-failed');
    signedOut++;
    await _toGuest();
  }

  @override
  Future<void> deleteCurrentUser() async {
    deleted++;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    user = null;
    uid.set(null);
  }

  @override
  Future<void> signInAnonymously() async {
    if (anonFails) throw FirebaseAuthException(code: 'network-request-failed');
    await _toGuest();
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _FakeUser implements User {
  _FakeUser(this.uid, this.isAnonymous);
  @override
  final String uid;
  @override
  final bool isAnonymous;
  @override
  String? get email => isAnonymous ? null : 'ada@example.com';
  @override
  String? get displayName => null;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _Erasure implements AccountErasure {
  int runs = 0;
  @override
  Future<Set<String>> run() async {
    runs++;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    return {'https://example.com/ada.jpg'};
  }
}

class _Caches implements LocalCaches {
  int cleared = 0;
  Set<String> urls = {};
  @override
  Future<void> clear(Set<String> photoUrls) async {
    cleared++;
    urls = photoUrls;
  }
}

class _Store implements SessionStore {
  SessionClock? saved;
  @override
  Future<SessionClock?> read() async => saved;
  @override
  Future<void> write(SessionClock clock) async => saved = clock;
  @override
  Future<void> clear() async => saved = null;
}

class _Card implements LiveActivity {
  int cleared = 0;
  @override
  Future<void> show(SessionClock clock) async {}
  @override
  Future<void> clear() async => cleared++;
  @override
  Stream<String> get links => const Stream.empty();
  @override
  Future<void> ready() async {}
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}
