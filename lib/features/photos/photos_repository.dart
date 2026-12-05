import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import '../../core/utils/date.dart';
import 'collage_selection.dart';
import 'local_first.dart';
import 'models/photo.dart';

/// The private photo store. Each photo is a document under
/// `users/{uid}/photos/{photoId}` (secured by the Firestore catch-all rule) with
/// its binary at `users/{uid}/photos/{photoId}.jpg` in Storage. Private-first:
/// later surfaces (calendar, day-detail, feed) read *from* here.
///
/// Firebase-only — like [postsRepositoryProvider] there's no local backend
/// (capture needs a network upload anyway), so the provider is null off Firebase.
class PhotosRepository {
  PhotosRepository({required this.db, required this.uid});

  final FirebaseFirestore db;
  final String uid;

  CollectionReference<Map<String, dynamic>> get _col =>
      db.collection('users').doc(uid).collection('photos');

  /// Runs [op], retrying a few times on *transient* Firestore failures — the
  /// network blips and token hiccups behind the intermittent empty-gallery /
  /// empty-calendar bug, where a one-shot `.get()` that failed left the surface
  /// blank until it was revisited. A permission/other permanent error rethrows
  /// at once. Short escalating backoff; the surfaces stay `autoDispose`, so a
  /// just-captured photo still shows on re-entry — this only hardens the fetch.
  Future<T> _withRetry<T>(Future<T> Function() op) async {
    const maxAttempts = 3;
    for (var attempt = 1; ; attempt++) {
      try {
        return await op();
      } on FirebaseException catch (e) {
        const transient = {
          'unavailable',
          'deadline-exceeded',
          'aborted',
          'internal',
          'cancelled',
        };
        if (attempt >= maxAttempts || !transient.contains(e.code)) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
      }
    }
  }

  /// Upload a captured photo's binary to the user's own photo space, keyed by
  /// [photoId] (the deterministic `{taskId}_{timestamp}`). Reuses the milestone
  /// upload pattern (putFile + jpeg metadata + download URL). Returns both the
  /// URL and the Storage path so the caller can persist them on the doc — the
  /// path is retained so [delete] can later remove the binary.
  Future<({String url, String storagePath})> uploadPhoto(
    File file, {
    required String photoId,
  }) async {
    final path = 'users/$uid/photos/$photoId.jpg';
    final ref = FirebaseStorage.instance.ref(path);
    await ref.putFile(file, SettableMetadata(contentType: 'image/jpeg'));
    final url = await ref.getDownloadURL();
    return (url: url, storagePath: path);
  }

  /// Write (or overwrite) the photo document at its deterministic id. Idempotent:
  /// re-saving the same `{taskId}_{timestamp}` replaces rather than duplicates.
  Future<void> savePhoto(Photo photo) => _col.doc(photo.id).set(photo.toMap());

  /// All photos captured on [dayKey], newest first. A single equality filter, so
  /// no composite index is needed; sorted client-side by [Photo.timestamp]
  /// (a day holds few photos). Backing query for the calendar and day-detail.
  Future<List<Photo>> photosForDay(String dayKey) async {
    final snap = await _withRetry(
      () => _col.where('dayKey', isEqualTo: dayKey).get(),
    );
    final photos = [for (final d in snap.docs) Photo.fromMap(d.data())];
    photos.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return photos;
  }

  /// Every photo in [month], grouped by dayKey. One read for the whole month via
  /// a single-field range on `dayKey` (`>= yyyy-mm-01` and `< nextMonth-01`), so
  /// no composite index is needed. Each day's list is sorted **chronologically
  /// (oldest first)** — `list.first` is the day's first capture, the calendar
  /// hero — and `list.length` drives the "multiple photos" dot. Backs the
  /// calendar; the grouping/sort is client-side.
  Future<Map<String, List<Photo>>> photosForMonth(DateTime month) async {
    final prefix = DayKey.monthPrefix(month); // "2026-06"
    final next = DayKey.monthPrefix(DateTime(month.year, month.month + 1));
    final snap = await _withRetry(
      () => _col
          .where('dayKey', isGreaterThanOrEqualTo: '$prefix-01')
          .where('dayKey', isLessThan: '$next-01')
          .get(),
    );
    final byDay = <String, List<Photo>>{};
    for (final d in snap.docs) {
      final p = Photo.fromMap(d.data());
      (byDay[p.dayKey] ??= []).add(p);
    }
    for (final list in byDay.values) {
      list.sort((a, b) => a.timestamp.compareTo(b.timestamp)); // oldest first
    }
    return byDay;
  }

  /// Tag [ids] as having been posted to the feed, in one batch.
  ///
  /// Additive: it writes only `sharedAt`, so nothing else on the doc can be
  /// disturbed by a share. The owner's own `users/{uid}/**` write rule already
  /// covers it — no rules change was needed. A batch rather than N updates so
  /// the whole tag is one round trip and one failure mode; a doc that has since
  /// been deleted fails the batch, and the caller swallows that (see
  /// [tagShared]).
  ///
  /// With [postId] — a photo shared as its own session post — the post's
  /// id goes beside it, so the photo can be opened as that post later.
  Future<void> markShared(Iterable<String> ids, {String? postId}) async {
    if (ids.isEmpty) return;
    final when = DateTime.now().microsecondsSinceEpoch;
    final batch = db.batch();
    for (final id in ids) {
      batch.update(_col.doc(id), {'sharedAt': when, 'postId': ?postId});
    }
    await batch.commit();
  }

  /// Link a photo shared before the link existed to its post, found by
  /// the one-time backfill. Writes [sharedAt] only where the photo has
  /// no shared record of its own.
  Future<void> linkPost(String id, {required String postId, int? sharedAt}) =>
      _col.doc(id).update({'postId': postId, 'sharedAt': ?sharedAt});

  /// The post a photo was linked to has gone: the photo is not shared any
  /// more. Both fields go, so it does not read as shared-but-unlinked.
  Future<void> clearPostLink(String id) => _col
      .doc(id)
      .update({'postId': FieldValue.delete(), 'sharedAt': FieldValue.delete()});

  /// Every photo, newest first: what "Your work" lays out. The same
  /// single-field `timestamp` index as [photosRecentFrom].
  Future<List<Photo>> allPhotosFrom({Source source = Source.serverAndCache}) async {
    final snap = await _col
        .orderBy('timestamp', descending: true)
        .get(GetOptions(source: source));
    return [for (final d in snap.docs) Photo.fromMap(d.data())];
  }

  /// Remove a photo entirely — both the Firestore doc and its Storage binary.
  /// The doc is deleted first so the photo disappears from every surface at
  /// once; the binary is then deleted best-effort (a missing object is fine). If
  /// the binary delete fails we orphan an invisible file rather than leave a doc
  /// pointing at a deleted image.
  Future<void> delete(Photo photo) async {
    await _col.doc(photo.id).delete();
    try {
      await FirebaseStorage.instance.ref(photo.storagePath).delete();
    } on FirebaseException catch (e) {
      if (e.code != 'object-not-found') rethrow;
    }
  }

  /// Remove every photo of [taskId] — each doc, then its Storage binary, by
  /// the same rule as [delete]. Returns how many docs went.
  Future<int> deleteForTask(String taskId) async {
    final photos = await photosForTask(taskId);
    for (final p in photos) {
      await delete(p);
    }
    return photos.length;
  }

  /// The most recent [limit] photos across all days, newest first. A single
  /// orderBy on `timestamp` → automatic single-field index, no composite. Backs
  /// the profile gallery doorway's thumbnail strip.
  Future<List<Photo>> photosRecent(int limit) => photosRecentFrom(limit);

  /// [photosRecent], read from [source]. The cache answers at once on launch;
  /// the server answers when the network does.
  Future<List<Photo>> photosRecentFrom(
    int limit, {
    Source source = Source.serverAndCache,
  }) async {
    final snap = await _col
        .orderBy('timestamp', descending: true)
        .limit(limit)
        .get(GetOptions(source: source));
    return [for (final d in snap.docs) Photo.fromMap(d.data())];
  }

  /// When the user's first photo was taken, or null when there are none. A
  /// single doc off the ascending `timestamp` index — no collection scan. Backs
  /// the gallery's month range: how far back there is anything to show.
  Future<DateTime?> earliestPhotoTime() async {
    final snap = await _col.orderBy('timestamp').limit(1).get();
    if (snap.docs.isEmpty) return null;
    return Photo.fromMap(snap.docs.first.data()).capturedAt;
  }

  /// Total number of photos, via an aggregation query (doesn't read the docs).
  Future<int> photosCount() async {
    final agg = await _col.count().get();
    return agg.count ?? 0;
  }

  /// All of a task's photos (any day). A single equality filter on `taskId` →
  /// automatic single-field index, no composite. Order is irrelevant here —
  /// [collageSelection] re-sorts by cumulative seconds.
  Future<List<Photo>> photosForTask(String taskId) => photosForTaskFrom(taskId);

  /// [photosForTask], read from [source].
  Future<List<Photo>> photosForTaskFrom(
    String taskId, {
    Source source = Source.serverAndCache,
  }) async {
    final snap = await _col
        .where('taskId', isEqualTo: taskId)
        .get(GetOptions(source: source));
    return [for (final d in snap.docs) Photo.fromMap(d.data())];
  }

  /// The ≤9 collage preview for [taskId]'s [milestoneHours] milestone (band +
  /// even-spread). Backs the celebration reveal.
  Future<List<Photo>> collagePhotos(String taskId, int milestoneHours) async {
    return collageSelection(await photosForTask(taskId), milestoneHours);
  }

  /// The **full** band for [taskId]'s [milestoneHours] milestone — every photo
  /// in the 20h stretch, chronological, uncapped. This is what the collage
  /// stores (the full mosaic).
  Future<List<Photo>> photosForBand(String taskId, int milestoneHours) =>
      photosForBandFrom(taskId, milestoneHours);

  /// [photosForBand], read from [source].
  Future<List<Photo>> photosForBandFrom(
    String taskId,
    int milestoneHours, {
    Source source = Source.serverAndCache,
  }) async {
    return bandPhotos(
      await photosForTaskFrom(taskId, source: source),
      milestoneHours,
    );
  }

  /// Resolve photo [ids] to [Photo]s, **re-ordered to the passed [ids]** and
  /// dropping any that no longer exist (a deleted photo just vanishes). Chunked
  /// into `whereIn` batches of 30 (its cap), since a full-band collage can hold
  /// far more than that.
  Future<List<Photo>> photosByIds(List<String> ids) => photosByIdsFrom(ids);

  /// [photosByIds], read from [source].
  Future<List<Photo>> photosByIdsFrom(
    List<String> ids, {
    Source source = Source.serverAndCache,
  }) async {
    if (ids.isEmpty) return const [];
    final byId = <String, Photo>{};
    for (var i = 0; i < ids.length; i += 30) {
      final chunk = ids.sublist(i, i + 30 < ids.length ? i + 30 : ids.length);
      final snap = await _col
          .where(FieldPath.documentId, whereIn: chunk)
          .get(GetOptions(source: source));
      for (final d in snap.docs) {
        byId[d.id] = Photo.fromMap(d.data());
      }
    }
    return [
      for (final id in ids)
        if (byId[id] != null) byId[id]!,
    ];
  }
}

/// Tag the gallery photos a post was made from as shared — **best effort**.
///
/// Call this only once the post itself is written, and never let it speak up:
/// everything is swallowed. By this point the share has succeeded, and the tag
/// is a nicety on top of it — offline, a rules change, a photo deleted since
/// it was picked, no photo store at all on the local backend. None of those
/// may turn a post that worked into an error the user sees.
///
/// The cost of swallowing is a share that shows no tag. That is the right way
/// round: the field is decoration on a record the feed already holds.
Future<void> tagShared(WidgetRef ref, Iterable<String> photoIds) async {
  try {
    await ref.read(photosRepositoryProvider)?.markShared(photoIds);
  } catch (e) {
    debugPrint('SONDR shared-tag skipped: $e');
  }
}

/// The private photo store, or null on the local/offline backend or before a uid
/// exists — mirrors [postsRepositoryProvider].
final photosRepositoryProvider = Provider<PhotosRepository?>((ref) {
  final uid = ref.watch(currentUidProvider);
  if (!ref.watch(firebaseReadyProvider) || uid == null) return null;
  return PhotosRepository(db: FirebaseFirestore.instance, uid: uid);
});

/// A single day's photos (newest first), keyed by dayKey "yyyy-mm-dd". Empty on
/// the local backend or before a uid. Backs the day-detail Captured section;
/// autoDispose so it re-fetches on each sheet open.
final photosForDayProvider = FutureProvider.family
    .autoDispose<List<Photo>, String>((ref, dayKey) async {
      final repo = ref.watch(photosRepositoryProvider);
      if (repo == null) return const [];
      return repo.photosForDay(dayKey);
    });

/// A month's photos grouped by dayKey, keyed by "yyyy-mm". One query per month,
/// resolved lazily as the calendar scrolls each month into view; autoDispose so
/// off-screen months don't linger and re-entry re-fetches (a just-kept photo
/// shows up). Empty on the local backend.
final photosForMonthProvider = FutureProvider.family
    .autoDispose<Map<String, List<Photo>>, String>((ref, monthKey) async {
  // Kept once fetched; refreshed by invalidatePhotoViews, never disposed.
  ref.keepAlive();
      final repo = ref.watch(photosRepositoryProvider);
      if (repo == null) return const {};
      final parts = monthKey.split('-');
      return repo.photosForMonth(
        DateTime(int.parse(parts[0]), int.parse(parts[1])),
      );
    });

/// The month the user's first photo falls in, or null when there are none.
/// The gallery walks months back from today to this one, asking
/// [photosForMonthProvider] for each — so this is what stops the walk. One doc
/// read; autoDispose so a first-ever capture is picked up on re-entry.
final earliestPhotoMonthProvider =
    FutureProvider.autoDispose<DateTime?>((ref) async {
  // Kept once fetched; refreshed by invalidatePhotoViews, never disposed.
  ref.keepAlive();
      final repo = ref.watch(photosRepositoryProvider);
      if (repo == null) return null;
      final when = await repo.earliestPhotoTime();
      return when == null ? null : DateTime(when.year, when.month);
    });

/// The profile gallery doorway preview: the few most recent photos plus the
/// total count, fetched together. Empty/zero on the local backend; autoDispose
/// so it refreshes when the profile is revisited.
final galleryPreviewProvider =
    FutureProvider.autoDispose<List<Photo>>((ref) async {
      ref.keepAlive(); // refreshed by invalidatePhotoViews, never disposed
      final repo = ref.watch(photosRepositoryProvider);
      if (repo == null) return const <Photo>[];
      // The hero needs the newest photo on the first frame. This used to
      // await the photo count as well — a server-only aggregate that nothing
      // reads — and the hero waited for it.
      return localFirst<List<Photo>>(
        ref,
        read: (source) => repo.photosRecentFrom(4, source: source),
        isEmpty: (v) => v.isEmpty,
        same: (a, b) => sameIds([for (final p in a) p.id], [for (final p in b) p.id]),
      );
    });
