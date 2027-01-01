import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import '../../core/utils/date.dart';
import '../../core/debug_tools.dart';
import '../../shared/cached_photo.dart';
import '../auth/profile_repository.dart';
import '../feed/collage_layout.dart' show PhotoFraming;
import '../feed/cover_render.dart';
import '../feed/firebase_share_backend.dart';
import '../feed/models/post.dart';
import '../feed/share_job.dart';
import '../feed/share_trace.dart';
import '../feed/story_builder.dart';
import '../tasks/finished.dart';
import '../tasks/models/task.dart';
import '../tasks/session_log.dart';
import '../tasks/tasks_providers.dart';
import '../push/push_ask.dart';
import '../shell/main_shell.dart';
import 'capture_crop.dart' show photoRequiredToPost;
import 'capture_review_screen.dart';
import 'collages_repository.dart';
import 'milestone_arrange_screen.dart';
import 'milestone_arrangement.dart';
import 'milestone_final_look_screen.dart';
import 'models/collage.dart';
import 'models/photo.dart';
import 'photo_refresh.dart';
import 'auto_collage.dart';
import 'photos_repository.dart';
import 'sondr_camera.dart';

/// The whole posting journey. A session: camera → review → keep or share.
/// A milestone: camera → Arrange → Final look → keep or share, where Skip
/// at the camera goes on to Arrange without a new photo.
///
/// One loop, because "retake" is the only thing that goes backwards and it
/// goes back exactly one step — keeping, for a milestone, everything that
/// was arranged. Returns when the person is done, whichever way they
/// finished.
///
/// A session photo is required to post: skipping the camera ends that
/// journey rather than offering a caption box.
Future<void> runCaptureFlow(
  BuildContext context,
  WidgetRef ref, {
  required String taskId,
  required String taskName,
  required String sessionLabel,
  required int sessionSeconds,
  required int cumulativeSeconds,
  required double ringProgress,
  required ShareState share,
  int? milestoneHours,
  int? totalHours,
  List<Photo> bandPhotos = const [],
}) async {
  // The ring's text styles for the cover, taken now while the page is
  // here: the share happens after the camera and the review have come and
  // gone.
  final coverStyles = CoverTextStyles.of(context);
  // A milestone's arrangement outlives a retake.
  Arrangement? arrangement;
  // So does the lens: Retake reopens the camera that took the photo.
  final lens = LensMemory();
  // The share's timings, when the debug tools are on.
  ShareTrace? trace;
  // A milestone crossed a second time — time taken off and put back — is
  // celebrated again, and is still one post. Asked now, behind the
  // camera, so the answer is there by the final look.
  final sharedAlready = milestoneHours != null && share.canShare
      ? _milestoneShared(ref, taskId, milestoneHours)
      : Future.value(false);
  while (true) {
    final shot = await Navigator.of(context).push<Uint8List>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => SondrCameraScreen(
          taskName: taskName,
          sessionLabel: sessionLabel,
          ringProgress: ringProgress,
          lens: lens,
        ),
      ),
    );
    if (!context.mounted) return;
    // A session post is its photo: Skip ends the journey. A milestone
    // stands without one — the review's frame shows the milestone itself
    // and the band's earlier photos can still be chosen — so Skip goes on.
    final isMilestone = milestoneHours != null;
    if (shot == null && photoRequiredToPost(isMilestone: isMilestone)) return;

    if (milestoneHours != null) {
      final alreadyShared = await sharedAlready;
      if (!context.mounted) return;
      final result = await _milestoneJourney(
        context,
        ref,
        shot: shot,
        arrangement: arrangement,
        taskId: taskId,
        taskName: taskName,
        sessionSeconds: sessionSeconds,
        cumulativeSeconds: cumulativeSeconds,
        milestoneHours: milestoneHours,
        totalHours: totalHours,
        bandPhotos: bandPhotos,
        coverStyles: coverStyles,
        share: share,
        alreadyShared: alreadyShared,
      );
      if (!context.mounted) return;
      if (result.done) {
        // Land on Feed so the fresh post is right there.
        if (result.shared) {
          ref.read(selectedTabProvider.notifier).set(1);
          result.trace?.feedShown();
          ref.read(pushShareSignalProvider.notifier).shared();
        }
        return;
      }
      arrangement = result.arrangement;
      continue;
    }

    // The review shows the card as it will be posted: the shot stands in
    // as a file, and the card is the author's.
    final shotFile = shot == null ? null : await _materialise(shot, 'preview');
    final profile = await ref.read(currentProfileProvider.future);
    if (!context.mounted) return;
    // The task as it stands now, the session just stopped credited.
    final finishable = finishableAfterSession(
      ref.read(tasksProvider).value?.where((t) => t.id == taskId).firstOrNull,
    );
    final outcome = await Navigator.of(context).push<ReviewOutcome>(
      MaterialPageRoute(
        builder: (_) => CaptureReviewScreen(
          finish: finishable,
          shotUrl: shotFile?.uri.toString(),
          taskName: taskName,
          sessionSeconds: sessionSeconds,
          bandSeconds: bandSecondsAfter(cumulativeSeconds),
          handle: profile?.username ?? '',
          share: share,
          onKeep: (ref) async {
            if (shot == null) return true;
            final saved = await _savePrivately(
              ref,
              shot: shot,
              taskId: taskId,
              taskName: taskName,
              sessionSeconds: sessionSeconds,
              cumulativeSeconds: cumulativeSeconds,
              milestoneHours: milestoneHours,
            );
            return saved != null;
          },
          onShare: (ref, caption) async {
            // A session post is its photo. The shot is kept for the job
            // and the upload runs behind the feed — the same job a
            // milestone runs.
            trace = await _beginShare(
              ref,
              type: PostType.session,
              shot: shot,
              chosen: [
                if (shot != null) (photo: null, framing: PhotoFraming.none),
              ],
              caption: caption,
              taskId: taskId,
              taskName: taskName,
              sessionSeconds: sessionSeconds,
              cumulativeSeconds: cumulativeSeconds,
              coverStyles: coverStyles,
            );
            return trace != null;
          },
        ),
      ),
    );
    if (outcome != ReviewOutcome.retake) {
      if (outcome == ReviewOutcome.shared && context.mounted) {
        // Land on Feed so the fresh post is right there.
        ref.read(selectedTabProvider.notifier).set(1);
        trace?.feedShown();
        ref.read(pushShareSignalProvider.notifier).shared();
      }
      return;
    }
    if (!context.mounted) return;
  }
}

/// Share a photo taken before as its own session post, from "Your work":
/// the review exactly as after a session — the card as it will be posted,
/// the caption, Share over Keep — with no camera behind it, so no Retake.
/// Keep changes nothing: the photo is already kept. Returns whether it
/// was shared.
Future<bool> sharePhotoLater(
  BuildContext context,
  WidgetRef ref,
  Photo photo,
) async {
  final coverStyles = CoverTextStyles.of(context);
  final profile = await ref.read(currentProfileProvider.future);
  if (!context.mounted) return false;
  final cumulative = photo.cumulativeSeconds ?? photo.sessionSeconds;
  final outcome = await Navigator.of(context).push<ReviewOutcome>(
    MaterialPageRoute(
      builder: (_) => CaptureReviewScreen(
        shotUrl: photo.photoUrl,
        taskName: photo.taskName,
        sessionSeconds: photo.sessionSeconds,
        bandSeconds: bandSecondsAfter(cumulative),
        handle: profile?.username ?? '',
        share: ref.read(isGuestProvider) ? ShareState.guest : ShareState.allowed,
        canRetake: false,
        onKeep: (_) async => true,
        onShare: (ref, caption) async {
          final trace = await _beginShare(
            ref,
            type: PostType.session,
            shot: null,
            chosen: [(photo: photo, framing: PhotoFraming.none)],
            caption: caption,
            taskId: photo.taskId,
            taskName: photo.taskName,
            sessionSeconds: photo.sessionSeconds,
            cumulativeSeconds: cumulative,
            coverStyles: coverStyles,
          );
          return trace != null;
        },
      ),
    ),
  );
  if (outcome == ReviewOutcome.shared) {
    ref.read(pushShareSignalProvider.notifier).shared();
  }
  return outcome == ReviewOutcome.shared;
}

/// Whether [taskId]'s milestone has a share in hand — uploading, waiting,
/// or posted and not linked yet.
bool _milestoneSharing(WidgetRef ref, String taskId, int milestoneHours) =>
    ref.read(sharingMilestonesProvider).contains('$taskId|$milestoneHours');

/// Whether the milestone is shared already, or being shared: its collage
/// record says so, or a job is in hand. No answer is taken as no.
Future<bool> _milestoneShared(WidgetRef ref, String taskId, int milestoneHours) async {
  if (_milestoneSharing(ref, taskId, milestoneHours)) return true;
  try {
    final collage = await ref
        .read(collagesRepositoryProvider)
        ?.get(taskId, milestoneHours)
        .timeout(const Duration(seconds: 3));
    return collage?.isShared ?? false;
  } catch (e) {
    debugPrint('SONDR milestone share state unread: ${e.runtimeType}');
    return false;
  }
}

/// Share a milestone that was never shared, from "Your work": Arrange,
/// then the final look, from the stretch's photos, as at the milestone
/// itself with the camera skipped. [reachedAt] is when the milestone
/// happened, as the page has it. Returns whether it was shared.
Future<bool> shareMilestoneLater(
  BuildContext context,
  WidgetRef ref, {
  required Task task,
  required int milestoneHours,
  required List<Photo> bandPhotos,
  DateTime? reachedAt,
}) async {
  final result = await _milestoneJourney(
    context,
    ref,
    shot: null,
    arrangement: null,
    taskId: task.id,
    taskName: task.name,
    sessionSeconds: 0,
    cumulativeSeconds: milestoneHours * 3600,
    milestoneHours: milestoneHours,
    totalHours: task.totalSeconds ~/ 3600,
    bandPhotos: bandPhotos,
    coverStyles: CoverTextStyles.of(context),
    share: ref.read(isGuestProvider) ? ShareState.guest : ShareState.allowed,
    reachedAt: reachedAt,
  );
  if (result.shared) ref.read(pushShareSignalProvider.notifier).shared();
  return result.shared;
}

/// Share a finished task: the same Arrange and final look a milestone
/// gets, from every photo the task has, with its whole time in the ring.
/// [photos] is the task's, oldest first. Returns whether it was shared.
///
/// Nothing is posted without the final look's own Share; "Not now" there
/// (or Back out of Arrange) leaves the task finished and unshared, and it
/// can be shared later from where its photos are kept.
Future<bool> shareFinishedTask(
  BuildContext context,
  WidgetRef ref, {
  required Task task,
  required FinishedStats stats,
  required List<Photo> photos,
  DateTime? finishedAt,
}) async {
  final result = await _milestoneJourney(
    context,
    ref,
    shot: null,
    arrangement: null,
    taskId: task.id,
    taskName: task.name,
    sessionSeconds: 0,
    cumulativeSeconds: stats.totalSeconds,
    milestoneHours: Collage.finishedHours,
    totalHours: stats.totalSeconds ~/ 3600,
    bandPhotos: photos,
    coverStyles: CoverTextStyles.of(context),
    share: ref.read(isGuestProvider) ? ShareState.guest : ShareState.allowed,
    reachedAt: finishedAt,
    finished: stats,
  );
  if (result.shared) ref.read(pushShareSignalProvider.notifier).shared();
  return result.shared;
}

/// Arrange, then the final look, for a milestone. Returns whether the
/// journey is over (kept or shared) or goes back to the camera (a retake,
/// with the arrangement to carry on from).
Future<({bool done, bool shared, Arrangement? arrangement, ShareTrace? trace})> _milestoneJourney(
  BuildContext context,
  WidgetRef ref, {
  required Uint8List? shot,
  required Arrangement? arrangement,
  required String taskId,
  required String taskName,
  required int sessionSeconds,
  required int cumulativeSeconds,
  required int milestoneHours,
  required int? totalHours,
  required List<Photo> bandPhotos,
  required CoverTextStyles coverStyles,
  required ShareState share,
  bool alreadyShared = false,
  DateTime? reachedAt,
  FinishedStats? finished,
}) async {
  final entries = [
    for (final p in bandPhotos)
      ArrangeEntry(id: p.id, image: cachedPhotoProvider(p.photoUrl), photo: p),
    if (shot != null)
      ArrangeEntry(id: ArrangeEntry.newShotId, image: MemoryImage(shot), shot: shot),
  ];
  File? shotFile;
  var current = arrangement;
  ShareTrace? trace;

  Future<bool> keep(WidgetRef ref) async {
    if (shot == null) return true;
    final saved = await _savePrivately(
      ref,
      shot: shot,
      taskId: taskId,
      taskName: taskName,
      sessionSeconds: sessionSeconds,
      cumulativeSeconds: cumulativeSeconds,
      milestoneHours: milestoneHours,
    );
    return saved != null;
  }

  while (true) {
    final arranged = await Navigator.of(context).push<ArrangeOutcome>(
      MaterialPageRoute(
        builder: (_) => MilestoneArrangeScreen(
          entries: entries,
          milestoneHours: milestoneHours,
          initial: current,
          onKeep: keep,
          figure: finished?.ring,
        ),
      ),
    );
    if (!context.mounted || arranged == null) {
      return (done: true, shared: false, arrangement: current, trace: null);
    }
    switch (arranged.kind) {
      case ArrangeOutcomeKind.retake:
        return (done: false, shared: false, arrangement: arranged.arrangement, trace: null);
      case ArrangeOutcomeKind.kept:
        return (done: true, shared: false, arrangement: arranged.arrangement, trace: null);
      case ArrangeOutcomeKind.next:
        current = arranged.arrangement;
    }
    final arrangementNow = current ?? Arrangement.initial(entries);
    final chosen = arrangementNow.chosen(entries);

    // The card as it will be: the new shot stands in as a file until it
    // is uploaded, and the story is told for the photos as arranged.
    if (shot != null) shotFile ??= await _materialise(shot, 'preview');
    final now = DateTime.now();
    final asPhotos = [
      for (final e in chosen)
        e.photo ??
            Photo(
              taskId: taskId,
              taskName: taskName,
              dayKey: DayKey.of(now),
              timestamp: now.microsecondsSinceEpoch,
              sessionSeconds: sessionSeconds,
              photoUrl: '',
              storagePath: '',
              milestoneHours: milestoneHours,
              cumulativeSeconds: cumulativeSeconds,
            ),
    ];
    // A finished task has no band to tell the story of.
    final story = finished != null
        ? null
        : await _storyFor(ref, taskId: taskId, milestoneHours: milestoneHours, photos: asPhotos);
    // The line under the title. A milestone's is the task's life so far.
    final lifeStats = finished ?? await _lifeStats(ref, taskId, reachedAt ?? now);
    final previewPhotos = [
      for (var i = 0; i < chosen.length; i++)
        PostPhoto(
          url: chosen[i].isNew ? shotFile!.uri.toString() : chosen[i].photo!.photoUrl,
          storagePath: '',
          sessionIndex: story?.photoIndices[i],
          framing: arrangementNow.framingOf(chosen[i].id),
        ),
    ];
    final profile = await ref.read(currentProfileProvider.future);
    if (!context.mounted) return (done: true, shared: false, arrangement: current, trace: null);

    final look = await Navigator.of(context).push<FinalLookOutcome>(
      MaterialPageRoute(
        builder: (_) => MilestoneFinalLookScreen(
          photos: previewPhotos,
          milestoneHours: milestoneHours,
          taskName: taskName,
          handle: profile?.username ?? '',
          share: share,
          // Or a share begun from here and still in hand: not twice.
          alreadyShared: alreadyShared || _milestoneSharing(ref, taskId, milestoneHours),
          segments: story?.segments ?? const [],
          unit: story?.unit,
          finished: finished,
          days: lifeStats?.days,
          sessionCount: lifeStats?.sessions,
          onKeep: keep,
          onShare: (ref, caption) async {
            // The post is prepared on the phone, as arranged — the cover
            // drawn, the bytes kept — and everything slow runs behind the
            // feed as a job.
            trace = await _beginShare(
              ref,
              type: PostType.milestone,
              shot: shot,
              chosen: [
                for (final e in chosen)
                  (photo: e.photo, framing: arrangementNow.framingOf(e.id)),
              ],
              caption: caption,
              taskId: taskId,
              taskName: taskName,
              sessionSeconds: sessionSeconds,
              cumulativeSeconds: cumulativeSeconds,
              milestoneHours: milestoneHours,
              milestoneAt: reachedAt,
              totalHours: totalHours,
              story: story,
              coverStyles: coverStyles,
              finished: finished,
              lifeStats: lifeStats,
            );
            return trace != null;
          },
        ),
      ),
    );
    if (!context.mounted || look == null) {
      return (done: true, shared: false, arrangement: current, trace: null);
    }
    switch (look.kind) {
      case FinalLookOutcomeKind.back:
        continue;
      case FinalLookOutcomeKind.kept:
        return (done: true, shared: false, arrangement: current, trace: null);
      case FinalLookOutcomeKind.shared:
        return (done: true, shared: true, arrangement: current, trace: trace);
    }
  }
}

/// How long [taskId] had been going at [at], and in how many sessions —
/// the line a milestone post carries from build 123. Null when the task
/// cannot be found, or has no time: the post then has no such line.
Future<FinishedStats?> _lifeStats(WidgetRef ref, String taskId, DateTime at) async {
  try {
    final task = (ref.read(tasksProvider).value ?? const <Task>[])
        .where((t) => t.id == taskId)
        .firstOrNull;
    if (task == null || task.totalSeconds <= 0) return null;
    final log = await ref.read(sessionLogProvider).forTask(taskId);
    return FinishedStats.of(task, log, at: at);
  } catch (e) {
    debugPrint('SONDR milestone stats unread: ${e.runtimeType}');
    return null;
  }
}

/// The band's story for [photos], or null when the task cannot be found.
Future<MilestoneStory?> _storyFor(
  WidgetRef ref, {
  required String taskId,
  required int milestoneHours,
  required List<Photo> photos,
}) async {
  final task = (ref.read(tasksProvider).value ?? const <Task>[])
      .where((t) => t.id == taskId)
      .firstOrNull;
  if (task == null) return null;
  final log = await ref.read(sessionLogProvider).forTask(taskId);
  return buildMilestoneStory(
    task: task,
    log: log,
    milestoneHours: milestoneHours,
    photos: photos,
  );
}

/// Upload the binary and write the private photo doc. Returns the photo,
/// or null if it could not be saved.
Future<Photo?> _savePrivately(
  WidgetRef ref, {
  required Uint8List shot,
  required String taskId,
  required String taskName,
  required int sessionSeconds,
  required int cumulativeSeconds,
  int? milestoneHours,
}) async {
  final repo = ref.read(photosRepositoryProvider);
  if (repo == null) return null;
  try {
    final now = DateTime.now();
    final timestamp = now.microsecondsSinceEpoch;
    final photoId = Photo.docId(taskId, timestamp);
    final up = await repo.uploadPhoto(
      await _materialise(shot, photoId),
      photoId: photoId,
    );
    final photo = Photo(
      taskId: taskId,
      taskName: taskName,
      dayKey: DayKey.of(now),
      timestamp: timestamp,
      sessionSeconds: sessionSeconds,
      photoUrl: up.url,
      storagePath: up.storagePath,
      milestoneHours: milestoneHours,
      cumulativeSeconds: cumulativeSeconds,
    );
    await repo.savePhoto(photo);
    // Every surface that shows a photo is reading a cached one until it is
    // told otherwise — see [invalidatePhotoViews].
    // A photo taken at a crossing belongs in that milestone's collage, which
    // was composed before this photo existed.
    if (milestoneHours != null) {
      await attachCrossingPhoto(ref, taskId, milestoneHours, photoId);
    }
    invalidatePhotoViews(ref);
    return photo;
  } catch (e) {
    debugPrint('SONDR photo save error: ${e.runtimeType} :: $e');
    return null;
  }
}

/// Share: the post is prepared on the phone and the job started; returns
/// once the preparation is done — the cover and the thumbnail drawn, the
/// bytes kept — with the trace (a plain one when the debug tools are
/// off), or null when there is nobody to share as or it could not be
/// prepared.
///
/// [chosen] is the post's photos in order — a band photo, or null for the
/// new [shot] — each with its framing. [story] is the band's, already
/// told for the final look, so it is not told again.
Future<ShareTrace?> _beginShare(
  WidgetRef ref, {
  required PostType type,
  required Uint8List? shot,
  required List<({Photo? photo, PhotoFraming framing})> chosen,
  required String? caption,
  required String taskId,
  required String taskName,
  required int sessionSeconds,
  required int cumulativeSeconds,
  required CoverTextStyles coverStyles,
  int? milestoneHours,
  DateTime? milestoneAt,
  int? totalHours,
  MilestoneStory? story,
  FinishedStats? finished,
  FinishedStats? lifeStats,
}) async {
  final runner = ref.read(shareJobRunnerProvider);
  if (runner == null) return null;
  // A second tap, or a second way in, while the first share is in hand.
  if (type == PostType.milestone &&
      milestoneHours != null &&
      _milestoneSharing(ref, taskId, milestoneHours)) {
    return null;
  }
  try {
    final now = DateTime.now();
    final postId = runner.backend.newPostId();
    final trace = ShareTrace(postId);
    // The new shot, in the job's own folder, where the job finds it
    // after a relaunch.
    String? shotPath;
    if (shot != null) {
      final dir = await runner.dirFor(postId);
      final file = File('${dir.path}/shot.jpg');
      await file.writeAsBytes(shot, flush: true);
      shotPath = file.path;
    }
    final shotTs = now.microsecondsSinceEpoch;
    final shotPhotoId = Photo.docId(taskId, shotTs);
    final photos = <ShareJobPhoto>[
      for (var i = 0; i < chosen.length; i++)
        ShareJobPhoto(
          id: chosen[i].photo?.id ?? shotPhotoId,
          localPath: chosen[i].photo == null ? shotPath : null,
          sourceStoragePath: chosen[i].photo?.storagePath,
          sourceUrl: chosen[i].photo?.photoUrl,
          framing: chosen[i].framing,
          sessionIndex: story?.photoIndices[i],
          isNew: chosen[i].photo == null,
        ),
    ];
    final job = ShareJob(
      postId: postId,
      type: type,
      taskId: taskId,
      taskName: taskName,
      sessionSeconds: sessionSeconds,
      cumulativeSeconds: cumulativeSeconds,
      photos: photos,
      createdAtMs: now.millisecondsSinceEpoch,
      milestoneHours: milestoneHours,
      milestoneAtMs: milestoneAt?.millisecondsSinceEpoch,
      totalHours: totalHours,
      caption: caption,
      segments: story?.segments ?? const [],
      unit: story?.unit,
      shotTimestamp: shot == null ? null : shotTs,
      bandSeconds: type == PostType.session ? bandSecondsAfter(cumulativeSeconds) : null,
      finishedSeconds: finished?.totalSeconds,
      days: type == PostType.milestone ? (finished ?? lifeStats)?.days : null,
      sessionCount: type == PostType.milestone ? (finished ?? lifeStats)?.sessions : null,
      photoCount: finished?.photos,
    );
    runner.coverStyles = coverStyles;
    trace.mark('job built');
    await runner.begin(job, trace: ref.read(debugToolsProvider) ? trace : null);
    return trace;
  } catch (e) {
    debugPrint('SONDR share begin error: ${e.runtimeType} :: $e');
    return null;
  }
}

/// The repositories upload files, and a capture is bytes in memory. One temp
/// file rather than a byte-taking overload on two repositories.
Future<File> _materialise(Uint8List bytes, String name) async {
  final dir = Directory.systemTemp.createTempSync('sondr_capture');
  final file = File('${dir.path}/$name.jpg');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}
