import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import 'models/profile.dart';

/// Thrown when a requested handle is already claimed by someone else.
class HandleTakenException implements Exception {
  const HandleTakenException();
}

/// Reads and writes the user profile + the unique handle index.
class ProfileRepository {
  ProfileRepository(this._db);

  final FirebaseFirestore _db;

  DocumentReference<Map<String, dynamic>> _profileDoc(String uid) =>
      _db.collection('users').doc(uid).collection('meta').doc('profile');

  Future<Profile?> fetch(String uid) async {
    final doc = await _profileDoc(uid).get();
    if (!doc.exists) return null;
    return Profile.fromMap(uid, doc.data()!);
  }

  /// Record the photo chosen for [uid]'s profile.
  Future<void> setPhoto(
    String uid, {
    required String url,
    required String path,
    String? sourceId,
  }) => _profileDoc(uid).set({
    'photoUrl': url,
    'photoPath': path,
    // A fresh shot has no original among your photos; the old choice's
    // ring must not stay on one.
    'photoSourceId': sourceId ?? FieldValue.delete(),
  }, SetOptions(merge: true));

  /// The profile as it stands, and every change to it after.
  Stream<Profile?> watch(String uid) => _profileDoc(uid).snapshots().map(
    (doc) => doc.exists ? Profile.fromMap(uid, doc.data()!) : null,
  );

  /// Atomically reserve [handle] for [uid] and write the profile. The handle
  /// index (`usernames/{handle}`) and the profile doc are written in one
  /// transaction; if the handle is already taken the transaction aborts with
  /// [HandleTakenException], so two users can't claim the same handle.
  ///
  /// A handle already held moves: the one the profile named before is given
  /// back in the same transaction, so nobody is left holding two. Only if
  /// the index still says it is [uid]'s — the release takes nothing that is
  /// not theirs. Claiming the handle you already have changes nothing but
  /// the name beside it.
  Future<Profile> claimHandle({
    required String uid,
    required String handle,
    String? displayName,
  }) async {
    final h = handle.trim().toLowerCase();
    final display =
        (displayName == null || displayName.trim().isEmpty) ? h : displayName.trim();
    final handleRef = _db.collection('usernames').doc(h);
    final profileRef = _profileDoc(uid);

    await _db.runTransaction((tx) async {
      // Every read before any write: a transaction refuses the other order.
      final existing = await tx.get(handleRef);
      final profile = await tx.get(profileRef);
      final alreadyMine = existing.exists && existing.data()?['uid'] == uid;
      if (existing.exists && !alreadyMine) throw const HandleTakenException();

      final old = (profile.data()?['username'] as String?) ?? '';
      DocumentReference<Map<String, dynamic>>? release;
      if (old.isNotEmpty && old != h) {
        final oldRef = _db.collection('usernames').doc(old);
        final held = await tx.get(oldRef);
        if (held.exists && held.data()?['uid'] == uid) release = oldRef;
      }

      // An index entry is never updated, only created: the one already
      // ours stays exactly as it is.
      if (!alreadyMine) tx.set(handleRef, {'uid': uid});
      if (release != null) tx.delete(release);
      tx.set(
        profileRef,
        {
          'username': h,
          'displayName': display,
          'createdAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    });

    return Profile(uid: uid, username: h, displayName: display);
  }
}

/// Null until Firebase is ready (keeps tests and the local path clear of it).
final profileRepositoryProvider = Provider<ProfileRepository?>((ref) {
  if (!ref.watch(firebaseReadyProvider)) return null;
  return ProfileRepository(FirebaseFirestore.instance);
});

/// The signed-in user's profile document, live. Null if none claimed yet.
final profileStreamProvider = StreamProvider<Profile?>((ref) {
  final uid = ref.watch(currentUidProvider);
  final repo = ref.watch(profileRepositoryProvider);
  ref.watch(authUserProvider); // refresh on sign in/out/link
  if (uid == null || repo == null) return Stream.value(null);
  return repo.watch(uid);
});

/// The signed-in user's profile (null if none claimed yet).
///
/// Follows the document, so every screen that reads it agrees with
/// Firestore — a handle claimed anywhere is everywhere, with no re-fetch
/// to forget. A future over the stream, so a test can still stand a plain
/// value in for it.
final currentProfileProvider = FutureProvider<Profile?>(
  (ref) => ref.watch(profileStreamProvider.future),
);
