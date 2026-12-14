import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/date.dart';
import '../../core/utils/duration_format.dart';
import '../feed/models/comment.dart';
import '../feed/models/post.dart';
import '../feed/posts_repository.dart';
import '../tasks/models/task.dart';
import '../tasks/tasks_providers.dart';
import 'collage_selection.dart';
import 'collages_repository.dart';
import 'models/collage.dart';
import 'models/photo.dart';
import 'photos_repository.dart';
import 'work_links.dart';

/// "Your work": every photo and every milestone, as one story, newest
/// first, by month. What is on it, and in what order, is decided here,
/// with no widget — the page only draws it.

/// Whether something was shared, and how much of its post is known.
enum WorkShare {
  /// Never shared, or its post has since been deleted.
  none,

  /// Shared, but with no link to the post: a "Shared" label, and its own
  /// card with no comments.
  unlinked,

  /// Linked, and the post is there: it opens as that post.
  linked,
}

/// One milestone, placed in time.
@immutable
class WorkMilestone {
  const WorkMilestone({
    required this.task,
    required this.hours,
    required this.at,
    required this.photos,
    this.collage,
  });

  final Task task;
  final int hours;

  /// When it happened, as near as the record says: the crossing photo, the
  /// collage composed at the moment, or the day it was crossed.
  final DateTime at;

  /// The milestone's photos, as its collage shows them.
  final List<Photo> photos;
  final Collage? collage;

  String get key => '${task.id}|$hours';
}

/// One thing on the page: a photo, or a milestone among them.
sealed class WorkItem {
  const WorkItem();
  DateTime get at;
}

class WorkPhotoItem extends WorkItem {
  const WorkPhotoItem(this.photo);
  final Photo photo;
  @override
  DateTime get at => photo.capturedAt;
}

class WorkMilestoneItem extends WorkItem {
  const WorkMilestoneItem(this.milestone);
  final WorkMilestone milestone;
  @override
  DateTime get at => milestone.at;
}

@immutable
class WorkMonth {
  const WorkMonth({required this.month, required this.items, required this.summary});

  final DateTime month;

  /// Newest first: a milestone sits where it happened among the photos.
  final List<WorkItem> items;

  /// The line at the right of the month's heading.
  final String summary;

  List<Photo> get photos => [for (final i in items) if (i is WorkPhotoItem) i.photo];
}

String _count(int n, String one) => n == 1 ? '1 $one' : '$n ${one}s';

/// Every milestone reached, across [tasks], with its photos drawn from
/// [allPhotos] the way the milestone's own page drew them: the stored
/// collage's (with the crossing photo added back), or the stretch itself.
List<WorkMilestone> workMilestones({
  required List<Task> tasks,
  required List<Photo> allPhotos,
  required List<Collage> collages,
}) {
  final byId = {for (final p in allPhotos) p.id: p};
  final out = <WorkMilestone>[];
  for (final task in tasks) {
    final reached = task.milestonesReached;
    if (reached < 1) continue;
    final taskPhotos = [for (final p in allPhotos) if (p.taskId == task.id) p];
    for (var b = 1; b <= reached; b++) {
      final hours = b * Task.milestoneStepHours;
      final band = bandPhotos(taskPhotos, hours);
      final collage = collages
          .where((c) => c.taskId == task.id && c.milestoneHours == hours)
          .firstOrNull;
      // A record with no photos — a milestone with none, composed or
      // shared — is kept for what it says of the share, and shows and
      // dates nothing: the stretch itself does, as with no record.
      final shown = collage == null || collage.photoIds.isEmpty ? null : collage;
      final photos = shown == null
          ? band
          : withCrossingPhotos(
              [for (final id in shown.photoIds) ?byId[id]],
              band,
              hours,
            );
      final crossing = taskPhotos
          .where((p) => p.milestoneHours == hours)
          .map((p) => p.capturedAt)
          .fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);
      final day = milestoneReachedDay(task, hours);
      final at = crossing ??
          shown?.createdAt ??
          (day == null ? null : DateTime(day.year, day.month, day.day, 23, 59, 59));
      if (at == null) continue;
      out.add(WorkMilestone(
        task: task,
        hours: hours,
        at: at,
        photos: photos,
        collage: collage,
      ));
    }
  }
  return out;
}

/// The months, newest first. With [taskId], only that task's photos and
/// milestones, and a month with none of them is left out.
List<WorkMonth> workMonths({
  required List<Photo> photos,
  required List<WorkMilestone> milestones,
  required List<Task> tasks,
  String? taskId,
}) {
  final items = <WorkItem>[
    for (final p in photos)
      if (taskId == null || p.taskId == taskId) WorkPhotoItem(p),
    for (final m in milestones)
      if (taskId == null || m.task.id == taskId) WorkMilestoneItem(m),
  ];
  // Newest first; a milestone and a photo at the same moment: the
  // milestone above, since the photo marks the crossing it follows.
  items.sort((a, b) {
    final c = b.at.compareTo(a.at);
    if (c != 0) return c;
    return (a is WorkMilestoneItem ? 0 : 1) - (b is WorkMilestoneItem ? 0 : 1);
  });

  final task = taskId == null
      ? null
      : tasks.where((t) => t.id == taskId).firstOrNull;
  final byMonth = <DateTime, List<WorkItem>>{};
  for (final i in items) {
    (byMonth[DateTime(i.at.year, i.at.month)] ??= []).add(i);
  }
  final months = byMonth.keys.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final m in months)
      WorkMonth(
        month: m,
        items: byMonth[m]!,
        summary: workMonthSummary(m, byMonth[m]!, task: task),
      ),
  ];
}

/// "12 photos · 1 milestone", or with a task chosen "Golf · 12 photos ·
/// 6h 20m". A zero part is left out.
String workMonthSummary(DateTime month, List<WorkItem> items, {Task? task}) {
  final photos = items.whereType<WorkPhotoItem>().length;
  final milestones = items.whereType<WorkMilestoneItem>().length;
  if (task == null) {
    return [
      if (photos > 0) _count(photos, 'photo'),
      if (milestones > 0) _count(milestones, 'milestone'),
    ].join(' · ');
  }
  var seconds = 0;
  final prefix = DayKey.monthPrefix(month);
  task.secondsByDay.forEach((k, v) {
    if (k.startsWith(prefix)) seconds += v;
  });
  return [
    task.name,
    if (photos > 0) _count(photos, 'photo'),
    if (seconds > 0) DurationFormat.hm(Duration(seconds: seconds)),
  ].join(' · ');
}

/// "20 hours on Golf".
String milestoneTitle(WorkMilestone m) => '${m.hours} hours on ${m.task.name}';

/// "3 Dec · 13 photos", or "3 Dec · No photos".
String milestoneLine(WorkMilestone m) {
  final date = '${m.at.day} ${DayKey.monthName(m.at.month).substring(0, 3)}';
  final photos = m.photos.isEmpty ? 'No photos' : _count(m.photos.length, 'photo');
  return '$date · $photos';
}

/// What a photo's shared state is, given the posts that exist. [posts]
/// null: not known yet — a link is believed until the server says
/// otherwise.
WorkShare photoShare(Photo p, Map<String, Post>? posts) {
  final id = p.postId;
  if (id != null) {
    if (posts == null || posts.containsKey(id)) return WorkShare.linked;
    return WorkShare.none;
  }
  return p.isShared ? WorkShare.unlinked : WorkShare.none;
}

WorkShare milestoneShare(WorkMilestone m, Map<String, Post>? posts) {
  final c = m.collage;
  if (c == null) return WorkShare.none;
  final id = c.postId;
  if (id != null) {
    if (posts == null || posts.containsKey(id)) return WorkShare.linked;
    return WorkShare.none;
  }
  return c.coverUrl != null ? WorkShare.unlinked : WorkShare.none;
}

/// Everything the page draws, loaded together.
@immutable
class WorkData {
  const WorkData({
    required this.photos,
    required this.milestones,
    required this.posts,
  });

  final List<Photo> photos;
  final List<WorkMilestone> milestones;

  /// My posts by id, from the server; null while only the cache has
  /// answered, or when the posts could not be read.
  final Map<String, Post>? posts;
}

/// The page's data. Kept, and refreshed by [invalidateWork] after a
/// delete, an edit or a share.
final workDataProvider = FutureProvider<WorkData>((ref) async {
  final photosRepo = ref.watch(photosRepositoryProvider);
  final tasks = await ref.watch(tasksProvider.future);
  // No photo store (the local backend): no photos, but the milestones
  // reached are still the record's.
  final photos = photosRepo == null
      ? const <Photo>[]
      : await photosRepo.allPhotosFrom();
  // Every record, the ones with no photos too: a milestone with no
  // photos, shared, is still shared.
  final collages = await ref.watch(collageRecordsProvider.future);
  Map<String, Post>? posts;
  try {
    final mine = await ref.watch(postsRepositoryProvider)?.myPosts();
    if (mine != null && mine.fromServer) {
      posts = {for (final p in mine.posts) p.id: p};
    }
  } catch (e) {
    debugPrint('SONDR your work: posts unread ($e)');
  }
  final data = WorkData(
    photos: photos,
    milestones: workMilestones(tasks: tasks, allPhotos: photos, collages: collages),
    posts: posts,
  );
  if (posts != null) _clearGoneLinks(ref, data, posts);
  return data;
});

/// A link whose post has been deleted is cleared, quietly: the photo or
/// milestone is simply not shared any more. Only on the server's word.
void _clearGoneLinks(Ref ref, WorkData data, Map<String, Post> posts) {
  final photosRepo = ref.read(photosRepositoryProvider);
  final collagesRepo = ref.read(collagesRepositoryProvider);
  for (final p in data.photos) {
    final id = p.postId;
    if (id != null && !posts.containsKey(id)) {
      photosRepo?.clearPostLink(p.id).catchError((Object e) {
        debugPrint('SONDR your work: link not cleared ($e)');
      });
    }
  }
  for (final m in data.milestones) {
    final id = m.collage?.postId;
    if (id != null && !posts.containsKey(id)) {
      collagesRepo?.clearPostLink(m.task.id, m.hours).catchError((Object e) {
        debugPrint('SONDR your work: link not cleared ($e)');
      });
    }
  }
}

/// The newest two comments under one of my posts.
final latestCommentsProvider = FutureProvider.autoDispose
    .family<List<Comment>, String>((ref, postId) async {
  final repo = ref.watch(postsRepositoryProvider);
  if (repo == null) return const [];
  return repo.latestComments(postId);
});
