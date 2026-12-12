import 'package:firebase_auth/firebase_auth.dart';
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
  return FirebaseAuth.instance.userChanges();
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
