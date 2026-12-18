import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';

/// The phone's side of push notifications, behind one seam so the asking,
/// the tokens and the taps are tested without Apple or Firebase.

/// Where iOS stands on notifications for sondr.
enum PushPermission {
  /// Never asked: only our sheet may lead to Apple's prompt.
  notDetermined,

  /// Asked, and refused: only Settings can change it now.
  denied,

  /// Allowed (provisional counts: it delivers).
  authorized,
}

/// What a push carries for its tap, and nothing else: which kind it is,
/// the post and comment it is about, and who caused it.
@immutable
class PushTap {
  const PushTap({required this.type, this.postId, this.commentId, this.fromUid});

  final String type;
  final String? postId;
  final String? commentId;
  final String? fromUid;

  static PushTap? fromData(Map<String, dynamic> data) {
    final type = data['type'];
    if (type is! String || type.isEmpty) return null;
    String? s(String k) {
      final v = data[k];
      return v is String && v.isNotEmpty ? v : null;
    }

    return PushTap(
      type: type,
      postId: s('postId'),
      commentId: s('commentId'),
      fromUid: s('fromUid'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PushTap &&
      other.type == type &&
      other.postId == postId &&
      other.commentId == commentId &&
      other.fromUid == fromUid;

  @override
  int get hashCode => Object.hash(type, postId, commentId, fromUid);
}

abstract interface class PushPlatform {
  Future<PushPermission> permission();

  /// Apple's own prompt, the first time; the answer as it stands after.
  Future<PushPermission> request();

  /// This phone's token, or null when there is none to have.
  Future<String?> token();
  Stream<String> get tokenRefresh;

  /// Give this phone's token up: Firebase forgets it, and a push sent to
  /// it afterwards reaches nothing. The next [token] is a new one. Throws
  /// when it could not be done — it needs a connection.
  Future<void> discardToken();

  /// The push whose tap launched the app, if one did.
  Future<PushTap?> initialTap();

  /// A push tapped while the app was running, in the background or not.
  Stream<PushTap> get taps;

  /// Show a push as a banner while the app is open.
  Future<void> showInForeground();
}

PushPermission _of(AuthorizationStatus s) => switch (s) {
  AuthorizationStatus.authorized || AuthorizationStatus.provisional => PushPermission.authorized,
  AuthorizationStatus.denied => PushPermission.denied,
  AuthorizationStatus.notDetermined => PushPermission.notDetermined,
};

class FirebasePushPlatform implements PushPlatform {
  FirebaseMessaging get _m => FirebaseMessaging.instance;

  @override
  Future<PushPermission> permission() async =>
      _of((await _m.getNotificationSettings()).authorizationStatus);

  @override
  Future<PushPermission> request() async => _of(
    (await _m.requestPermission(alert: true, sound: true, badge: false)).authorizationStatus,
  );

  @override
  Future<String?> token() async {
    try {
      // APNs first: without it there is no FCM token on iOS.
      if (await _m.getAPNSToken() == null) return null;
      return await _m.getToken();
    } catch (e) {
      debugPrint('SONDR push token unread: $e');
      return null;
    }
  }

  @override
  Stream<String> get tokenRefresh => _m.onTokenRefresh;

  @override
  Future<void> discardToken() => _m.deleteToken();

  @override
  Future<PushTap?> initialTap() async {
    final m = await _m.getInitialMessage();
    return m == null ? null : PushTap.fromData(m.data);
  }

  @override
  Stream<PushTap> get taps => FirebaseMessaging.onMessageOpenedApp
      .map((m) => PushTap.fromData(m.data))
      .where((t) => t != null)
      .cast<PushTap>();

  @override
  Future<void> showInForeground() =>
      _m.setForegroundNotificationPresentationOptions(alert: true, sound: true, badge: false);
}

/// Null without Firebase: the local backend has nothing to push.
final pushPlatformProvider = Provider<PushPlatform?>((ref) {
  if (!ref.watch(firebaseReadyProvider)) return null;
  return FirebasePushPlatform();
});
