import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/features/auth/auth_repository.dart';

/// What the auth layer does around the edges of a sign-in: the token after
/// a guest becomes an account, and never being left with nobody signed in.
void main() {
  group('a guest upgraded in place gets a NEW ID token', () {
    // WHAT THIS PROVES: that AuthRepository asks Firebase for a forced
    // token refresh (`getIdToken(true)`) after the link lands, on both
    // upgrade paths, after the reload, and that a refresh which fails does
    // not fail the sign-up.
    //
    // WHAT IT DOES NOT: that the refreshed token says "not anonymous", or
    // that the rules then accept it. Both are Firebase's side — the fake
    // here mints nothing — and are for the emulator rules test to show.
    test('email sign-up: link, reload, then a forced refresh', () async {
      final user = _User();
      await AuthRepository(_Auth(user)).signUpWithEmail('a@b.co', 'secret1');
      expect(user.calls, ['link', 'reload', 'getIdToken(true)']);
    });

    test('Apple: link, reload, then a forced refresh', () async {
      final user = _User();
      final repo = AuthRepository(_Auth(user), authorize: _apple);
      await repo.signInWithApple();
      expect(user.calls, ['link', 'reload', 'getIdToken(true)']);
    });

    test('a refresh that fails does not fail the sign-up', () async {
      final user = _User()..tokenFails = true;
      await AuthRepository(_Auth(user)).signUpWithEmail('a@b.co', 'secret1');
      expect(user.calls, contains('link'));
    });

    test('a reload that fails still refreshes the token', () async {
      final user = _User()..reloadFails = true;
      await AuthRepository(_Auth(user)).signUpWithEmail('a@b.co', 'secret1');
      expect(user.calls.last, 'getIdToken(true)');
    });
  });

  group('the fresh guest after a sign-out', () {
    testWidgets('is tried again before giving up', (tester) async {
      final auth = _Auth(_User())..anonFailures = 2;
      var done = false;
      unawaited(AuthRepository(auth).signOut().then((_) => done = true));
      await tester.pump();
      expect(auth.signedOut, 1);
      expect(auth.anonCalls, 1);
      await tester.pump(const Duration(seconds: 1));
      expect(auth.anonCalls, 2);
      await tester.pump(const Duration(seconds: 2));
      expect(auth.anonCalls, 3);
      await tester.pump();
      expect(done, isTrue);
      expect(auth.currentUser, isNotNull, reason: 'left with nobody signed in');
    });

    testWidgets('throws when every try fails, so the caller can say so', (tester) async {
      final auth = _Auth(_User())..anonFailures = 99;
      Object? error;
      unawaited(AuthRepository(auth).signOut().catchError((Object e) {
        error = e;
      }));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(auth.anonCalls, kGuestRetryWaits.length);
      expect(error, isA<FirebaseAuthException>());
    });

    test('two callers at once make one guest, not two', () async {
      final auth = _Auth(_User())..anonDelay = const Duration(milliseconds: 20);
      auth.user = null;
      await Future.wait([signInGuestOnce(auth), signInGuestOnce(auth)]);
      expect(auth.anonCalls, 1);
      // And the next one, after it has finished, is a call of its own.
      auth.user = null;
      await signInGuestOnce(auth);
      expect(auth.anonCalls, 2);
    });
  });

  group('GuestKeeper: nobody signed in does not stay that way', () {
    late bool present;
    late int signIns;
    late bool failing;
    late GuestKeeper keeper;

    setUp(() {
      present = true;
      signIns = 0;
      failing = false;
      keeper = GuestKeeper(
        hasUser: () => present,
        signIn: () async {
          signIns++;
          if (failing) throw FirebaseAuthException(code: 'network-request-failed');
          present = true;
        },
      );
      addTearDown(keeper.dispose);
    });

    testWidgets('the ordinary gap in a sign-out — nobody, then a guest — signs nobody in', (tester) async {
      present = false;
      keeper.userChanged(present: false);
      await tester.pump(const Duration(seconds: 1));
      present = true;
      keeper.userChanged(present: true);
      await tester.pump(kGuestKeeperWait * 2);
      expect(signIns, 0);
    });

    testWidgets('nobody for longer than the wait: a guest is signed in', (tester) async {
      present = false;
      keeper.userChanged(present: false);
      await tester.pump(kGuestKeeperWait - const Duration(seconds: 1));
      expect(signIns, 0);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(signIns, 1);
      expect(present, isTrue);
    });

    testWidgets('offline: it keeps trying, further apart, until it works', (tester) async {
      present = false;
      failing = true;
      keeper.userChanged(present: false);
      await tester.pump(kGuestKeeperWait);
      await tester.pump();
      expect(signIns, 1);
      await tester.pump(kGuestKeeperWait * 2);
      await tester.pump();
      expect(signIns, 2);
      failing = false;
      await tester.pump(kGuestKeeperWait * 4);
      await tester.pump();
      expect(signIns, 3);
      expect(present, isTrue);
      // And then it stops.
      await tester.pump(kGuestKeeperMaxWait * 3);
      expect(signIns, 3);
    });

    testWidgets('someone already signed in when the wait ends: nothing', (tester) async {
      present = false;
      keeper.userChanged(present: false);
      present = true; // the auth object is ahead of its stream
      await tester.pump(kGuestKeeperWait);
      await tester.pump();
      expect(signIns, 0);
    });
  });
}

Future<AuthorizationCredentialAppleID> _apple(String nonce) async =>
    const AuthorizationCredentialAppleID(
      userIdentifier: 'apple-user',
      givenName: null,
      familyName: null,
      authorizationCode: 'code',
      email: null,
      identityToken: 'token',
      state: null,
    );

class _User implements User {
  final List<String> calls = [];
  bool anonymous = true;
  bool tokenFails = false;
  bool reloadFails = false;

  @override
  bool get isAnonymous => anonymous;

  @override
  String get uid => 'u1';

  @override
  Future<UserCredential> linkWithCredential(AuthCredential credential) async {
    calls.add('link');
    anonymous = false;
    return _Credential();
  }

  @override
  Future<void> reload() async {
    calls.add('reload');
    if (reloadFails) throw FirebaseAuthException(code: 'network-request-failed');
  }

  @override
  Future<String?> getIdToken([bool forceRefresh = false]) async {
    calls.add('getIdToken($forceRefresh)');
    if (tokenFails) throw FirebaseAuthException(code: 'network-request-failed');
    return 'token';
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

class _Credential implements UserCredential {
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

class _Auth implements FirebaseAuth {
  _Auth(this.user);
  User? user;
  int signedOut = 0;
  int anonCalls = 0;
  int anonFailures = 0;
  Duration anonDelay = Duration.zero;

  @override
  User? get currentUser => user;

  @override
  Future<void> signOut() async {
    signedOut++;
    user = null;
  }

  @override
  Future<UserCredential> signInAnonymously() async {
    anonCalls++;
    if (anonDelay > Duration.zero) await Future<void>.delayed(anonDelay);
    if (anonCalls <= anonFailures) {
      throw FirebaseAuthException(code: 'network-request-failed');
    }
    user = _User();
    return _Credential();
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}
