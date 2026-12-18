import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/backend.dart';
import 'push_platform.dart';

/// The account's side of push: whether it wants them, and which phones
/// to send them to.
///
/// **`users/{uid}/meta/settings.pushEnabled`**: missing means on — it is
/// written on the first answer to the question, and by More. The server
/// sends nothing when it is false.
///
/// **`users/{uid}/devices/{token}`**: one document per phone, named by its
/// token, `{platform, createdAt, updatedAt}`. Under the account's own
/// space, so the owner-only rule covers it and nobody else can read or
/// write one; the server reads them with its own rights. Removed on
/// sign-out and with the account.
abstract interface class PushBackend {
  Stream<bool> watchEnabled();
  Future<void> setEnabled(bool on);
  Future<void> saveToken(String token);
  Future<void> removeToken(String token);
}

class FirestorePushBackend implements PushBackend {
  FirestorePushBackend({required this.db, required this.uid});

  final FirebaseFirestore db;
  final String uid;

  DocumentReference<Map<String, dynamic>> get _settings =>
      db.collection('users').doc(uid).collection('meta').doc('settings');

  DocumentReference<Map<String, dynamic>> _device(String token) =>
      db.collection('users').doc(uid).collection('devices').doc(token);

  @override
  Stream<bool> watchEnabled() =>
      _settings.snapshots().map((s) => s.data()?['pushEnabled'] != false);

  @override
  Future<void> setEnabled(bool on) =>
      _settings.set({'pushEnabled': on}, SetOptions(merge: true));

  /// Written when the token is new to the account, touched when it is not.
  @override
  Future<void> saveToken(String token) async {
    final ref = _device(token);
    final existing = await ref.get();
    if (existing.exists) {
      await ref.update({'updatedAt': FieldValue.serverTimestamp()});
      return;
    }
    await ref.set({
      'platform': defaultTargetPlatform == TargetPlatform.android ? 'android' : 'ios',
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> removeToken(String token) => _device(token).delete();
}

/// Null without Firestore, before a uid, and for a guest: a guest has no
/// friends to hear from, and "signed out: no pushes".
final pushBackendProvider = Provider<PushBackend?>((ref) {
  final uid = ref.watch(currentUidProvider);
  if (!ref.watch(firebaseReadyProvider) || uid == null) return null;
  if (ref.watch(isGuestProvider)) return null;
  return FirestorePushBackend(db: FirebaseFirestore.instance, uid: uid);
});

/// Whether the account wants pushes. On until said otherwise.
final pushEnabledProvider = StreamProvider<bool>((ref) {
  final backend = ref.watch(pushBackendProvider);
  if (backend == null) return Stream.value(true);
  return backend.watchEnabled();
});

/// iOS's answer, read afresh on demand — on More's open, and after asking.
class PushPermissionController extends AsyncNotifier<PushPermission> {
  @override
  Future<PushPermission> build() async {
    final platform = ref.watch(pushPlatformProvider);
    if (platform == null) return PushPermission.notDetermined;
    return platform.permission();
  }

  Future<void> refresh() async {
    final platform = ref.read(pushPlatformProvider);
    if (platform == null) return;
    state = AsyncData(await platform.permission());
  }

  /// Apple's prompt. Returns the answer.
  Future<PushPermission> request() async {
    final platform = ref.read(pushPlatformProvider);
    if (platform == null) return PushPermission.notDetermined;
    final answer = await platform.request();
    state = AsyncData(answer);
    return answer;
  }
}

final pushPermissionProvider =
    AsyncNotifierProvider<PushPermissionController, PushPermission>(PushPermissionController.new);

/// The longest taking the token off the account is waited for. With no
/// connection the delete does not fail, it waits — and everything this
/// registrar did afterwards waited behind it.
const Duration kPushRemoveWait = Duration(seconds: 3);

/// Which account this phone was being taken off when nobody could say it
/// had been. Kept on the phone, because the account is not there to keep
/// it: by the time it matters, somebody else — a guest — is signed in.
abstract interface class PushLeftStore {
  /// The account's uid, or null when nothing is owed.
  Future<String?> read();
  Future<void> write(String uid);
  Future<void> clear();
}

class PrefsPushLeftStore implements PushLeftStore {
  static const String key = 'sondr.pushLeftOn';

  @override
  Future<String?> read() async => (await SharedPreferences.getInstance()).getString(key);
  @override
  Future<void> write(String uid) async =>
      (await SharedPreferences.getInstance()).setString(key, uid);
  @override
  Future<void> clear() async => (await SharedPreferences.getInstance()).remove(key);
}

final pushLeftStoreProvider = Provider<PushLeftStore>((ref) => PrefsPushLeftStore());

/// Keeps this phone's token on the account while the account has said yes
/// to iOS: written when allowed, replaced when it changes, taken off on
/// sign-out. Held by main() on the container, like the presence writer.
class PushRegistrar {
  PushRegistrar(this._ref) {
    _ref.listen(pushBackendProvider, (_, _) {
      _sync();
      unawaited(_settleDebt());
    }, fireImmediately: false);
    _ref.listen(pushPermissionProvider, (_, _) => _sync());
    _sync();
    unawaited(_settleDebt());
  }

  final Ref _ref;
  StreamSubscription<String>? _refresh;

  /// The token on the account now, and whose account it is on.
  String? _token;
  PushBackend? _on;
  Future<void> _last = Future.value();

  /// The last write, for a caller who must wait for it.
  Future<void> settle() => _last;

  void _sync() {
    _last = _last.then((_) => _apply()).catchError((Object e) {
      debugPrint('SONDR push register: $e');
    });
  }

  /// A sign-out that could not take the phone off its account — slow
  /// signal, and the sign-out does not wait for long — left that account's
  /// pushes arriving on a phone nobody was signed in to. A guest cannot
  /// delete another account's device document, and the account's own
  /// queued delete is not sent until it signs in again. What the phone CAN
  /// do, as anybody, is give the token itself up: a push to it then
  /// reaches nothing, and the server drops the document the first time it
  /// tries. Looked at on launch and on every account change, until done.
  ///
  /// The account signed back in instead: nothing to give up — it wants the
  /// token, and [_apply] has written it again.
  ///
  /// The phone's memory is read off to one side, never in the queue the
  /// writes run in: nothing here may hold a sign-in or a sign-out up.
  bool _settling = false;

  Future<void> _settleDebt() async {
    if (_settling) return;
    _settling = true;
    try {
      final left = await _ref.read(pushLeftStoreProvider).read();
      if (left == null) return;
      _last = _last.then((_) => _giveUp(left)).catchError((Object e) {
        // No connection again. Still owed; the next launch tries.
        debugPrint('SONDR push token not given up: $e');
      });
      await _last;
    } catch (_) {
      // The phone's memory could not be read. Nothing known to be owed.
    } finally {
      _settling = false;
    }
  }

  Future<void> _giveUp(String left) async {
    final back = _ref.read(pushBackendProvider) != null && _ref.read(currentUidProvider) == left;
    if (!back) {
      final platform = _ref.read(pushPlatformProvider);
      if (platform == null) return;
      await platform.discardToken();
      // Somebody else is signed in and was given the old token a moment
      // ago: theirs is the new one, and the dead one comes off.
      final on = _on;
      final dead = _token;
      if (on != null && dead != null) {
        _token = null;
        await _apply();
        if (_token != dead) await on.removeToken(dead).timeout(kPushRemoveWait);
      }
    }
    await _ref.read(pushLeftStoreProvider).clear();
  }

  Future<void> _apply() async {
    final backend = _ref.read(pushBackendProvider);
    final platform = _ref.read(pushPlatformProvider);
    final allowed = _ref.read(pushPermissionProvider).value == PushPermission.authorized;
    if (backend == null || platform == null || !allowed) {
      unawaited(_refresh?.cancel());
      _refresh = null;
      return;
    }
    // The account a refreshed token belongs on, and the listener for one,
    // BEFORE the token is asked for: on a first launch iOS has often not
    // handed the token over yet, and the early return below used to leave
    // nothing listening for the moment it did — the phone stayed off the
    // account until the next launch.
    _on = backend;
    _refresh ??= platform.tokenRefresh.listen((next) {
      _last = _last.then((_) async {
        final was = _token;
        final on = _on;
        if (on == null) return;
        await on.saveToken(next);
        if (was != null && was != next) await on.removeToken(was);
        _token = next;
      }).catchError((Object e) {
        debugPrint('SONDR push token refresh: $e');
      });
    });
    final token = await platform.token();
    if (token == null) return;
    await backend.saveToken(token);
    _token = token;
  }

  /// Take this phone off the account, as it is now — before signing out,
  /// so the delete goes as the account that wrote it.
  ///
  /// Whether or not THIS launch put it there. The token outlives the
  /// process: a launch that never registered — iOS had not answered yet,
  /// the write failed, permission was read late — still leaves an earlier
  /// launch's document under the account, and signing out without removing
  /// it sent that account's pushes to whoever used the phone next. So the
  /// phone's token is read from the platform, and removed along with the
  /// one this launch wrote, if they differ.
  Future<void> unregister() {
    // Read now, while the account that is leaving is still the account.
    final backend = _ref.read(pushBackendProvider);
    final platform = _ref.read(pushPlatformProvider);
    final leaving = _ref.read(currentUidProvider);
    _last = _last.then((_) async {
      // Not waited for: the removal must not hang on a stream closing.
      unawaited(_refresh?.cancel());
      _refresh = null;
      final written = _token;
      final on = _on ?? backend;
      _token = null;
      _on = null;
      if (on == null) return;
      // Owed from here until every removal has been answered: if one is
      // not, the phone remembers, and finishes the job as whoever is
      // signed in next ([_settleDebt]).
      // Not waited for: the phone's memory must not hold a sign-out up.
      final store = _ref.read(pushLeftStoreProvider);
      final noted = leaving == null
          ? Future<void>.value()
          : store.write(leaving).catchError((Object _) {});
      final tokens = <String>{?written, ?await platform?.token()};
      for (final token in tokens) {
        await on.removeToken(token).timeout(kPushRemoveWait);
      }
      // After the note, so the two cannot land the wrong way round.
      unawaited(noted.then((_) => store.clear()).catchError((Object _) {}));
    }).catchError((Object e) {
      debugPrint('SONDR push unregister: $e');
    });
    return _last;
  }
}

final pushRegistrarProvider = Provider<PushRegistrar>((ref) => PushRegistrar(ref));
