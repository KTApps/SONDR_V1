import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/sondr_prompt.dart';
import '../photos/capture_flow.dart';
import '../photos/collages_repository.dart';
import '../photos/models/collage.dart';
import '../photos/models/photo.dart';
import '../photos/photo_refresh.dart';
import '../photos/photos_repository.dart';
import 'finished.dart';
import 'models/task.dart';
import 'session_log.dart';
import 'tasks_providers.dart';

/// What finishing a task reads and writes beside the task itself: its
/// photos, and the record that keeps them together. A seam, so the flow
/// can be tested without Firebase; null where there is no photo store at
/// all (the local backend), and then a task is finished with no record.
abstract class FinishedStore {
  /// Every photo [taskId] has, oldest first.
  Future<List<Photo>> photos(String taskId);

  /// The finished moment [taskId] already has, if it was finished before.
  Future<Collage?> moment(String taskId);

  Future<void> save(
    Task task, {
    required List<String> photoIds,
    required FinishedStats stats,
    required DateTime finishedAt,
  });

  /// The task was picked up again: its moment goes unless it was shared.
  Future<void> drop(String taskId);
}

class FirestoreFinishedStore implements FinishedStore {
  FirestoreFinishedStore({required this.photosRepo, required this.collages});

  final PhotosRepository photosRepo;
  final CollagesRepository collages;

  @override
  Future<List<Photo>> photos(String taskId) async {
    final all = await photosRepo.photosForTask(taskId);
    return all..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  }

  @override
  Future<Collage?> moment(String taskId) =>
      collages.get(taskId, Collage.finishedHours);

  @override
  Future<void> save(
    Task task, {
    required List<String> photoIds,
    required FinishedStats stats,
    required DateTime finishedAt,
  }) => collages.saveFinished(
    task.id,
    taskName: task.name,
    photoIds: photoIds,
    totalSeconds: stats.totalSeconds,
    days: stats.days,
    sessions: stats.sessions,
    finishedAt: finishedAt,
  );

  @override
  Future<void> drop(String taskId) => collages.dropFinishedUnlessShared(taskId);
}

final finishedStoreProvider = Provider<FinishedStore?>((ref) {
  final photos = ref.watch(photosRepositoryProvider);
  final collages = ref.watch(collagesRepositoryProvider);
  if (photos == null || collages == null) return null;
  return FirestoreFinishedStore(photosRepo: photos, collages: collages);
});

/// The share step after a finish: Arrange, then the final look, which
/// asks before anything is posted. A provider so a test can stand in for
/// the camera-sized flow and see what it was handed.
typedef FinishShare = Future<bool> Function(
  BuildContext context,
  WidgetRef ref, {
  required Task task,
  required FinishedStats stats,
  required List<Photo> photos,
  DateTime? finishedAt,
});

final finishShareProvider = Provider<FinishShare>((ref) => shareFinishedTask);

/// The clock finishing reads; a test pins it.
final finishClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// "Finish (task)?" — and, on Finish, the task finished, its photos kept
/// together, and the collage and share review a milestone gets.
///
/// The numbers come from what the task already holds: its seconds by day
/// (so a task from long before this build finishes as well as a new one),
/// the session log where it reaches, and its photos. Returns whether the
/// task was finished.
///
/// [onConfirmed] runs once Finish is chosen and before anything is
/// written — the after-session screen keeps its photo there, so the photo
/// is among the task's when they are gathered. If it answers false the
/// task is not finished.
Future<bool> askToFinishTask(
  BuildContext context,
  WidgetRef ref,
  Task task, {
  Future<bool> Function()? onConfirmed,
}) async {
  // Everything after the first await is done through the container: the
  // row that asked leaves the list the moment its task is finished.
  final container = ProviderScope.containerOf(context, listen: false);
  final now = container.read(finishClockProvider)();
  final ok = await showSondrConfirm(
    context,
    title: finishQuestion(task.name),
    body: finishBody(
      totalSeconds: task.totalSeconds,
      days: task.daysSpanned(now),
    ),
    confirmLabel: kFinishLabel,
  );
  if (!ok) return false;
  if (onConfirmed != null && !await onConfirmed()) return false;

  // A finished task is not the one being worked on.
  if (container.read(selectedTaskIdProvider) == task.id) {
    container.read(selectedTaskIdProvider.notifier).clear();
  }
  await container.read(tasksProvider.notifier).finishTask(task.id, at: now);

  // The record and the share are extras: the task is finished whether or
  // not they can be made (offline, or no photo store at all).
  final store = container.read(finishedStoreProvider);
  var photos = const <Photo>[];
  var stats = FinishedStats.of(task, const [], at: now);
  var shared = false;
  try {
    final log = await container.read(sessionLogProvider).forTask(task.id);
    stats = FinishedStats.of(task, log, at: now);
    if (store != null) {
      photos = await store.photos(task.id);
      stats = stats.withPhotos(photos.length);
      shared = (await store.moment(task.id))?.isShared ?? false;
      await store.save(
        task,
        photoIds: [for (final p in photos) p.id],
        stats: stats,
        finishedAt: now,
      );
      invalidatePhotoViewsIn(container);
    }
  } catch (e) {
    debugPrint('SONDR finish record error: ${e.runtimeType}');
  }

  // Shared the first time it was finished: one post, not a second.
  if (store == null || shared || !context.mounted) return true;
  await container.read(finishShareProvider)(
    context,
    ref,
    task: task.finishedAs(now),
    stats: stats,
    photos: photos,
    finishedAt: now,
  );
  return true;
}

/// "Pick up (task) again?" — and, on the answer, the task active again
/// with every second it had. Returns whether it was picked up.
Future<bool> askToPickUpTask(
  BuildContext context,
  WidgetRef ref,
  Task task,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final ok = await showSondrConfirm(
    context,
    title: pickUpQuestion(task.name),
    body: kPickUpBody,
    confirmLabel: kPickUpLabel,
  );
  if (!ok) return false;
  // Picked up is back in the Tasks menu: a finished task that had also
  // been archived is brought out of the archive with it.
  if (task.archived) {
    await container.read(tasksProvider.notifier).setArchived(task.id, false);
  }
  await container.read(tasksProvider.notifier).pickUpTask(task.id);
  try {
    await container.read(finishedStoreProvider)?.drop(task.id);
    invalidatePhotoViewsIn(container);
  } catch (e) {
    debugPrint('SONDR pick up record error: ${e.runtimeType}');
  }
  return true;
}
