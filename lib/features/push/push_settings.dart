import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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

/// Keeps this phone's token on the account while the account has said yes
/// to iOS: written when allowed, replaced when it changes, taken off on
/// sign-out. Held by main() on the container, like the presence writer.
class PushRegistrar {
  PushRegistrar(this._ref) {
    _ref.listen(pushBackendProvider, (_, _) => _sync(), fireImmediately: false);
    _ref.listen(pushPermissionProvider, (_, _) => _sync());
    _sync();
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

  Future<void> _apply() async {
    final backend = _ref.read(pushBackendProvider);
    final platform = _ref.read(pushPlatformProvider);
    final allowed = _ref.read(pushPermissionProvider).value == PushPermission.authorized;
    if (backend == null || platform == null || !allowed) {
      unawaited(_refresh?.cancel());
      _refresh = null;
      return;
    }
    final token = await platform.token();
    if (token == null) return;
    await backend.saveToken(token);
    _token = token;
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
  }

  /// Take this phone off the account, as it is now — before signing out,
  /// so the delete goes as the account that wrote it.
  Future<void> unregister() {
    _last = _last.then((_) async {
      // Not waited for: the removal must not hang on a stream closing.
      unawaited(_refresh?.cancel());
      _refresh = null;
      final token = _token;
      final on = _on;
      _token = null;
      _on = null;
      if (token != null && on != null) await on.removeToken(token);
    }).catchError((Object e) {
      debugPrint('SONDR push unregister: $e');
    });
    return _last;
  }
}

final pushRegistrarProvider = Provider<PushRegistrar>((ref) => PushRegistrar(ref));
