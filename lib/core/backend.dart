import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Compile-time backend selector. Defaults to Firebase; force the local
/// in-memory backend with `flutter run --dart-define=USE_FIREBASE=false`.
const bool kUseFirebase =
    bool.fromEnvironment('USE_FIREBASE', defaultValue: true);

/// True once `Firebase.initializeApp` has succeeded. Overridden in `main()`;
/// defaults false so tests and the offline/init-failure fallback use the local
/// repositories.
final firebaseInitializedProvider = Provider<bool>((ref) => false);

/// The current Firebase user — anonymous (guest) or permanent — or null.
///
/// Uses `userChanges()` so it also emits on account **linking** (anonymous →
/// email), letting the UI and uid react when a guest upgrades in place. Returns
/// an inert stream when Firebase isn't initialised, so tests never touch
/// FirebaseAuth.
final authUserProvider = StreamProvider<User?>((ref) {
  if (!kUseFirebase || !ref.watch(firebaseInitializedProvider)) {
    return const Stream<User?>.empty();
  }
  // The app always has a user. If the stream ever says nobody and stays
  // that way, a guest is signed in again: see [GuestKeeper].
  final keeper = GuestKeeper(
    hasUser: () => FirebaseAuth.instance.currentUser != null,
    signIn: () => signInGuestOnce(FirebaseAuth.instance),
  );
  ref.onDispose(keeper.dispose);
  return FirebaseAuth.instance.userChanges().map((user) {
    keeper.userChanged(present: user != null);
    return user;
  });
});

/// One anonymous sign-in at a time, whoever asks: the sign-out, a
/// deletion, and [GuestKeeper] may all want a guest in the same moment,
/// and two calls would make two guests.
Future<void> signInGuestOnce(FirebaseAuth auth) {
  final running = _guestSignIn;
  if (running != null) return running;
  late final Future<void> mine;
  mine = auth.signInAnonymously().then<void>((_) {}).whenComplete(() {
    if (identical(_guestSignIn, mine)) _guestSignIn = null;
  });
  return _guestSignIn = mine;
}

Future<void>? _guestSignIn;

/// How long nobody may be signed in before a guest is signed in again.
/// Longer than the gap inside a sign-out, which is nobody, then a guest.
const Duration kGuestKeeperWait = Duration(seconds: 6);

/// The longest gap between two attempts.
const Duration kGuestKeeperMaxWait = Duration(seconds: 60);

/// Puts a guest back when the app is left with nobody signed in.
///
/// A sign-out is "sign out, then a fresh guest", and the second half needs
/// the network: when it failed, nobody was signed in, every repository
/// fell back to the in-memory one, and whatever was tracked until the next
/// launch was lost — silently. The same if Firebase itself signs a user
/// out. This waits a moment (the ordinary gap in a sign-out is not a
/// failure), then signs a guest in, and keeps trying, further apart each
/// time, until somebody is signed in.
class GuestKeeper {
  GuestKeeper({
    required this.hasUser,
    required this.signIn,
    this.wait = kGuestKeeperWait,
    this.maxWait = kGuestKeeperMaxWait,
  });

  final bool Function() hasUser;
  final Future<void> Function() signIn;
  final Duration wait;
  final Duration maxWait;

  Timer? _timer;
  Duration? _next;
  bool _disposed = false;

  /// What the auth stream just said.
  void userChanged({required bool present}) {
    if (_disposed) return;
    if (present) {
      _timer?.cancel();
      _timer = null;
      _next = null;
      return;
    }
    if (_timer != null) return;
    _schedule(wait);
  }

  void _schedule(Duration after) {
    _next = after;
    _timer = Timer(after, _try);
  }

  Future<void> _try() async {
    _timer = null;
    if (_disposed || hasUser()) return;
    try {
      await signIn();
    } catch (e) {
      debugPrint('SONDR guest keeper: ${e.runtimeType}');
    }
    if (_disposed || hasUser() || _timer != null) return;
    final doubled = (_next ?? wait) * 2;
    _schedule(doubled > maxWait ? maxWait : doubled);
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }
}

/// How long [connectionCheckProvider] waits for the server.
const Duration kConnectionCheckTimeout = Duration(seconds: 5);

/// Whether the server can be reached right now: one real round trip, a
/// forced refresh of the signed-in user's ID token, with a short timeout.
///
/// Asked before a sign-out and before deleting an account — both end by
/// signing a fresh guest in, which needs the network, and both must refuse
/// BEFORE anything is signed out or deleted rather than leave the phone
/// with nobody signed in. There is no connectivity plugin, and one would
/// only say whether a radio is on; this says whether Firebase answered.
///
/// True without Firebase (tests, the local backend), where there is
/// nothing to reach and nothing to lose. Overridable, so a test can say.
final connectionCheckProvider = Provider<Future<bool> Function()>((ref) {
  if (!kUseFirebase || !ref.watch(firebaseInitializedProvider)) {
    return () async => true;
  }
  return () async {
    final user = FirebaseAuth.instance.currentUser;
    // Nobody to sign out: nothing here can be left worse than it is.
    if (user == null) return true;
    try {
      await user.getIdToken(true).timeout(kConnectionCheckTimeout);
      return true;
    } on FirebaseAuthException catch (e) {
      // Anything but "could not reach it" is the server answering.
      return e.code != 'network-request-failed';
    } catch (e) {
      // A timeout, or a failure with no code: not known to be reachable.
      debugPrint('SONDR connection check: ${e.runtimeType}');
      return false;
    }
  };
});

/// The uid that scopes all Firestore data. Falls back to the synchronously
/// available `currentUser` so there's no gap before the stream's first
/// emission. **Linking preserves the uid**, so existing data carries over
/// seamlessly when a guest becomes a permanent account.
final currentUidProvider = Provider<String?>((ref) {
  if (!kUseFirebase || !ref.watch(firebaseInitializedProvider)) return null;
  final streamed = ref.watch(authUserProvider).value;
  return streamed?.uid ?? FirebaseAuth.instance.currentUser?.uid;
});

/// Who is signed in, as far as being a guest goes: the uid and whether the
/// account is anonymous. Plain values, so a test can say who it is without
/// a FirebaseAuth behind it.
class AuthSnapshot {
  const AuthSnapshot({required this.uid, required this.isAnonymous});

  final String uid;
  final bool isAnonymous;
}

/// The signed-in user as the auth object has it RIGHT NOW.
///
/// The auth object is ahead of its own stream: `linkWithCredential`
/// updates it the moment the link lands, and the stream may say nothing
/// about the upgrade at all. A guest who had just created an account was
/// still a guest everywhere that read the stream's copy — the Friends row
/// asked them to create the account they had just made.
final authNowProvider = Provider<AuthSnapshot? Function()>((ref) => () {
  final user = FirebaseAuth.instance.currentUser;
  if (user == null) return null;
  return AuthSnapshot(uid: user.uid, isAnonymous: user.isAnonymous);
});

/// Bumped after anything that changes the account in place — a guest
/// becoming an account keeps its uid, so nothing that follows the uid
/// re-reads — so whatever asks "is this a guest?" asks again, whether or
/// not the stream ever says so.
class AuthRefresh extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final authRefreshProvider = NotifierProvider<AuthRefresh, int>(AuthRefresh.new);

/// True when the current user is a guest (anonymous) rather than a permanent
/// account. False when Firebase isn't initialised (tests / offline fallback) —
/// there's no account to create or protect then, so nothing is gated.
///
/// The auth object first, the stream's copy only when there is none: the
/// stream is what makes this re-read, not what it believes. See
/// [authNowProvider].
final isGuestProvider = Provider<bool>((ref) {
  if (!kUseFirebase || !ref.watch(firebaseInitializedProvider)) return false;
  final streamed = ref.watch(authUserProvider).value;
  ref.watch(authRefreshProvider);
  final now = ref.watch(authNowProvider)();
  if (now != null) return now.isAnonymous;
  return streamed?.isAnonymous ?? true;
});

/// True when the Firestore-backed repositories should be used.
final firebaseReadyProvider = Provider<bool>((ref) =>
    kUseFirebase &&
    ref.watch(firebaseInitializedProvider) &&
    ref.watch(currentUidProvider) != null);
