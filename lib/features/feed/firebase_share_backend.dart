import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/backend.dart';
import '../photos/collages_repository.dart';
import '../photos/models/photo.dart';
import '../photos/photo_refresh.dart';
import '../photos/photos_repository.dart';
import '../photos/your_work.dart';
import 'models/post.dart';
import 'posts_repository.dart';
import 'share_job.dart';
import 'share_trace.dart';

/// The share job's backend on Firebase: Storage by named path, Firestore
/// by id, the notices under the post's id so a rerun cannot land twice.
class FirebaseShareBackend implements ShareBackend {
  FirebaseShareBackend({
    required this.db,
    required this.storage,
    required this.uid,
    required this.posts,
    required this.photos,
    required this.collages,
  });

  final FirebaseFirestore db;
  final FirebaseStorage storage;
  @override
  final String uid;
  final PostsRepository posts;
  final PhotosRepository photos;
  final CollagesRepository collages;

  CollectionReference<Map<String, dynamic>> get _posts => db.collection('posts');

  @override
  String newPostId() => posts.newPostId();

  /// The post, alone. Set by id, so a rerun writes the same post; its
  /// createdAt is the server's clock, which the rules hold it to — a
  /// phone's clock running fast or slow would move the post in everyone's
  /// feed. A milestone's notices are the server's to write (functions/src/
  /// milestone.ts).
  @override
  Future<void> createPost(ShareJob job, Map<String, dynamic> doc) => writePost(
    db: db,
    postId: job.postId,
    doc: {...doc, 'createdAt': FieldValue.serverTimestamp()},
    landed: () async => await checkPost(job.postId) == PostCheck.complete,
  );

  @override
  Future<PostCheck> checkPost(String postId) async {
    final Map<String, dynamic>? data;
    try {
      data = (await _posts.doc(postId).get()).data();
    } on FirebaseException catch (e) {
      // A post that is not there is REFUSED, not answered "missing": the
      // read rule looks for the reader in the post's audience, and there
      // is no post. An author is always in their own post's audience, so a
      // refusal of one's own post id can only mean it is not there. Any
      // other failure (offline, say) is no answer, and is rethrown.
      if (e.code != 'permission-denied') rethrow;
      return PostCheck.missing;
    }
    if (data == null) return PostCheck.missing;
    if (data['pending'] == true) return PostCheck.pending;
    final photos = data['photos'];
    final urlsFinal = photos is! List ||
        photos.every((p) => p is Map && '${p['url']}'.startsWith('http'));
    return urlsFinal ? PostCheck.complete : PostCheck.pending;
  }

  @override
  Future<void> deletePendingPost(String postId) async {
    final doc = await _posts.doc(postId).get();
    if (doc.data()?['pending'] == true) await _posts.doc(postId).delete();
  }

  @override
  Future<String> upload(String path, Uint8List bytes, {UploadProgress? onProgress}) async {
    final ref = storage.ref(path);
    final task = ref.putData(bytes, SettableMetadata(contentType: 'image/jpeg'));
    final sub = onProgress == null
        ? null
        : task.snapshotEvents.listen(
            (s) => onProgress(s.bytesTransferred),
            onError: (_) {},
          );
    try {
      await task;
    } finally {
      await sub?.cancel();
    }
    return ref.getDownloadURL();
  }

  @override
  Future<Uint8List> download(String storagePath) => posts.photoBytes(storagePath);

  @override
  Future<void> savePhoto(Photo photo) => photos.savePhoto(photo);

  @override
  Future<void> attachCrossing(String taskId, int milestoneHours, String photoId) async {
    final band = await photos.photosForBand(taskId, milestoneHours);
    await collages.attachCrossing(taskId, milestoneHours, photoId, band);
  }

  @override
  Future<PostAuthor> author() => posts.author();

  @override
  Future<List<String>> audience() => posts.audience();

  /// A milestone with no collage record is given the one a crossing
  /// composes — the whole band — so that, shared, it reads as shared.
  @override
  Future<void> setCover(
    String taskId,
    int milestoneHours, {
    String? coverUrl,
    String? thumbUrl,
    String? postId,
    DateTime? reachedAt,
  }) => collages.setCover(
    taskId,
    milestoneHours,
    coverUrl: coverUrl,
    thumbUrl: thumbUrl,
    postId: postId,
    reachedAt: reachedAt,
    compose: () async => [
      for (final p in await photos.photosForBand(taskId, milestoneHours)) p.id,
    ],
  );

  /// The tags go in one write, and one write fails whole when any of its
  /// photos has been deleted since the share began. The post is live by
  /// now, so a photo that is gone is simply not tagged: the rest are, one
  /// by one.
  @override
  Future<void> markShared(List<String> photoIds, {String? postId}) async {
    try {
      await photos.markShared(photoIds, postId: postId);
    } on FirebaseException catch (e) {
      if (e.code != 'not-found') rethrow;
      for (final id in photoIds) {
        try {
          await photos.markShared([id], postId: postId);
        } on FirebaseException catch (e) {
          if (e.code != 'not-found') rethrow;
        }
      }
    }
  }

  @override
  Future<void> deleteFiles(List<String> paths) async {
    for (final path in paths) {
      try {
        await storage.ref(path).delete();
      } on FirebaseException catch (e) {
        if (e.code != 'object-not-found') rethrow;
      }
    }
  }
}

/// The post, written once. A post can be created and never rewritten, so
/// a rerun of a write that already landed is refused; when [landed]
/// confirms the post is there, that refusal is taken as done.
///
/// Up to build 115 the friends' milestone notices went in this same batch.
/// The rules allow a write 20 document lookups and each notice spends one
/// on its friendship, so a milestone to 21 or more friends was refused
/// whole and never posted. The server writes them now.
Future<void> writePost({
  required FirebaseFirestore db,
  required String postId,
  required Map<String, dynamic> doc,
  required Future<bool> Function() landed,
}) async {
  try {
    await db.collection('posts').doc(postId).set(doc);
  } on FirebaseException catch (e) {
    if (e.code != 'permission-denied' || !await landed()) rethrow;
    debugPrint('SONDR post $postId already written');
  }
}

/// Bytes the image cache already holds for [url], or null: a band photo
/// the strips have shown need not be fetched again to be re-uploaded.
Future<Uint8List?> cachedBytesOf(String url) async {
  try {
    final info = await DefaultCacheManager().getFileFromCache(url);
    if (info == null) return null;
    return info.file.readAsBytes();
  } catch (_) {
    return null;
  }
}

/// A job's folder under the app's own support directory — the temp
/// directory can be emptied while the app is not running, and a job has
/// to find its bytes after a relaunch.
Future<Directory> shareJobDir(String postId) async {
  final base = await getApplicationSupportDirectory();
  return Directory('${base.path}/sondr_share/$postId')..createSync(recursive: true);
}

final shareBackendProvider = Provider<ShareBackend?>((ref) {
  final uid = ref.watch(currentUidProvider);
  final posts = ref.watch(postsRepositoryProvider);
  final photos = ref.watch(photosRepositoryProvider);
  final collages = ref.watch(collagesRepositoryProvider);
  if (!ref.watch(firebaseReadyProvider) || uid == null || posts == null || photos == null || collages == null) {
    return null;
  }
  return FirebaseShareBackend(
    db: FirebaseFirestore.instance,
    storage: FirebaseStorage.instance,
    uid: uid,
    posts: posts,
    photos: photos,
    collages: collages,
  );
});

/// The runner, once there is someone to share as. Null on the local
/// backend. One per account, kept for the app's life, so a job carries on
/// across screens.
final shareJobRunnerProvider = Provider<ShareJobRunner?>((ref) {
  final backend = ref.watch(shareBackendProvider);
  if (backend == null) return null;
  final runner = ShareJobRunner(
    store: shareJobStoreFor(backend.uid),
    backend: backend,
    dirFor: shareJobDir,
    cached: cachedBytesOf,
    onTrace: (t) => ref.read(lastShareTraceProvider.notifier).set(t),
    onPrivateSaved: () => invalidatePhotoViewsWith(ref),
    onLinked: () async {
      invalidatePhotoViewsWith(ref);
      // "Your work", if it has been opened, read again before the runner
      // lets the milestone go. Not waited for long: offline it may not
      // answer.
      if (ref.exists(workDataProvider)) {
        await ref.read(workDataProvider.future).timeout(const Duration(seconds: 10));
      }
    },
  );
  // This account's jobs, picked up as soon as there is a runner for it —
  // at launch, and again when somebody else signs in and back.
  unawaited(runner.resume());
  return runner;
});

/// Every job on record for this account, with what the runner says of
/// it — the debug panel's list. Re-read whenever a job's state moves.
final shareJobsDebugProvider = FutureProvider.autoDispose<List<ShareJob>>((ref) async {
  final runner = ref.watch(shareJobRunnerProvider);
  ref.watch(shareStatesProvider);
  if (runner == null) return const [];
  return runner.store.load();
});

/// The milestones with a share in hand, as "Your work" names them
/// (`taskId|hours`): not offered for sharing meanwhile. See
/// [ShareJobRunner.sharingMilestones].
final sharingMilestonesProvider = Provider<Set<String>>((ref) {
  final runner = ref.watch(shareJobRunnerProvider);
  if (runner == null) return const {};
  void listener() => ref.invalidateSelf();
  runner.sharingMilestones.addListener(listener);
  ref.onDispose(() => runner.sharingMilestones.removeListener(listener));
  return runner.sharingMilestones.value;
});

/// The photos with a share of their own in hand, by id: "Your work"
/// says "Sharing…" where Share was. See [ShareJobRunner.sharingPhotos].
final sharingPhotosProvider = Provider<Set<String>>((ref) {
  final runner = ref.watch(shareJobRunnerProvider);
  if (runner == null) return const {};
  void listener() => ref.invalidateSelf();
  runner.sharingPhotos.addListener(listener);
  ref.onDispose(() => runner.sharingPhotos.removeListener(listener));
  return runner.sharingPhotos.value;
});

/// What every job is doing, by post id, as the runner reports it. Empty
/// when nothing is being shared.
final shareStatesProvider = Provider<Map<String, ShareJobState>>((ref) {
  final runner = ref.watch(shareJobRunnerProvider);
  if (runner == null) return const {};
  void listener() => ref.invalidateSelf();
  runner.states.addListener(listener);
  ref.onDispose(() => runner.states.removeListener(listener));
  return runner.states.value;
});
