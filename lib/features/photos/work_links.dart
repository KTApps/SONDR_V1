import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/backend.dart';
import '../../core/utils/date.dart';
import '../feed/models/post.dart';
import '../feed/posts_repository.dart';
import '../tasks/models/task.dart';
import '../tasks/tasks_providers.dart';
import 'collages_repository.dart';
import 'models/collage.dart';
import 'models/photo.dart';
import 'photos_repository.dart';

/// Linking what was shared before build 114 to the post it went into.
///
/// From 114 a share writes the post's id beside its shared record. Older
/// shares have no link, and nothing on either side says for certain which
/// post they were — so this links ONLY where exactly one post could be
/// the one, and exactly one photo or milestone could be that post's.
/// Anything less certain is left as it is: a "Shared" label with no
/// comments beats somebody else's comments.
///
/// Runs once per account and phone, on launch, behind everything: own
/// documents only, a done-flag set only after a whole pass lands, every
/// write idempotent (nothing already linked is touched), and any failure
/// swallowed and tried again next launch.

/// How near a session post's time must be to its photo's shared time —
/// or, for a photo with no shared record, to when it was taken.
const Duration kLinkWindow = Duration(minutes: 10);

/// One photo to link: its post, and the shared time to write when the
/// photo has none of its own (a share from before the shared record).
typedef PhotoLink = ({String photoId, String postId, int? sharedAt});

/// One milestone to link, with the post's cover where the collage has none.
typedef MilestoneLink = ({
  String taskId,
  int milestoneHours,
  String postId,
  String? coverUrl,
  String? thumbUrl,
});

@immutable
class LinkPlan {
  const LinkPlan({
    required this.photos,
    required this.milestones,
    required this.leftUnlinked,
    required this.alreadyLinked,
  });

  final List<PhotoLink> photos;
  final List<MilestoneLink> milestones;

  /// Shared, by their own record, and not linkable: no post, or several.
  final int leftUnlinked;
  final int alreadyLinked;

  int get linked => photos.length + milestones.length;
}

/// The start of the day [task] crossed [hours], from its logged days, or
/// null when it never has.
DateTime? milestoneReachedDay(Task task, int hours) {
  final keys = task.secondsByDay.keys.toList()..sort();
  var total = 0;
  for (final k in keys) {
    total += task.secondsByDay[k] ?? 0;
    if (total >= hours * 3600) return DayKey.parse(k);
  }
  return null;
}

/// What to link. Pure, so every rule is tested without a database.
LinkPlan planLinks({
  required List<Photo> photos,
  required List<Collage> collages,
  required List<Post> posts,
  required List<Task> tasks,
}) {
  final sessionPosts = [for (final p in posts) if (p is SessionPost) p];
  final milestonePosts = [for (final p in posts) if (p is MilestonePost) p];
  var already = 0;
  var left = 0;

  // Posts something already points at are spoken for.
  final taken = <String>{
    for (final p in photos) ?p.postId,
    for (final c in collages) ?c.postId,
  };

  List<SessionPost> near(Photo p, int micros) {
    final at = DateTime.fromMicrosecondsSinceEpoch(micros);
    return [
      for (final post in sessionPosts)
        if (!taken.contains(post.id) &&
            post.taskName == p.taskName &&
            post.createdAt != null &&
            post.createdAt!.difference(at).abs() <= kLinkWindow)
          post,
    ];
  }

  // Photos: those with a shared record first, matched against their shared
  // time; then those with none (shares from before the record existed),
  // against when they were taken. A post two photos could claim is
  // nobody's.
  final photoLinks = <PhotoLink>[];
  for (final recorded in [true, false]) {
    final claims = <String, List<Photo>>{};
    for (final p in photos) {
      if (p.postId != null) continue;
      if (p.isShared != recorded) continue;
      final found = near(p, recorded ? p.sharedAt! : p.timestamp);
      if (found.length == 1) {
        (claims[found.single.id] ??= []).add(p);
      } else if (recorded) {
        left++;
      }
    }
    for (final entry in claims.entries) {
      if (entry.value.length != 1) {
        if (recorded) left += entry.value.length;
        continue;
      }
      final p = entry.value.single;
      final post = sessionPosts.firstWhere((s) => s.id == entry.key);
      photoLinks.add((
        photoId: p.id,
        postId: post.id,
        sharedAt: recorded ? null : post.createdAt!.microsecondsSinceEpoch,
      ));
      taken.add(post.id);
    }
  }
  already += photos.where((p) => p.postId != null).length;

  // Milestones: one post with the task's name and the hours, posted on or
  // after the day the milestone was reached.
  final claims = <String, List<Collage>>{};
  for (final c in collages) {
    if (c.postId != null) {
      already++;
      continue;
    }
    final task = tasks.where((t) => t.id == c.taskId).firstOrNull;
    if (task == null) {
      if (c.isShared) left++;
      continue;
    }
    final reached = milestoneReachedDay(task, c.milestoneHours) ?? c.createdAt;
    final found = [
      for (final m in milestonePosts)
        if (!taken.contains(m.id) &&
            m.taskName == task.name &&
            m.milestoneHours == c.milestoneHours &&
            m.createdAt != null &&
            (reached == null || !m.createdAt!.isBefore(reached)))
          m,
    ];
    if (found.length == 1) {
      (claims[found.single.id] ??= []).add(c);
    } else if (c.isShared) {
      left++;
    }
  }
  final milestoneLinks = <MilestoneLink>[];
  for (final entry in claims.entries) {
    if (entry.value.length != 1) {
      left += entry.value.where((c) => c.isShared).length;
      continue;
    }
    final c = entry.value.single;
    final post = milestonePosts.firstWhere((m) => m.id == entry.key);
    milestoneLinks.add((
      taskId: c.taskId,
      milestoneHours: c.milestoneHours,
      postId: post.id,
      // The shared record, where there was none.
      coverUrl: c.coverUrl == null ? post.coverUrl : null,
      thumbUrl: c.thumbUrl == null ? post.thumbUrl : null,
    ));
  }

  return LinkPlan(
    photos: photoLinks,
    milestones: milestoneLinks,
    leftUnlinked: left,
    alreadyLinked: already,
  );
}

/// What the backfill reads and writes, behind one seam.
abstract interface class WorkLinkData {
  Future<List<Photo>> photos();
  Future<List<Collage>> collages();

  /// Every post of mine, and whether the server answered.
  Future<({List<Post> posts, bool fromServer})> posts();
  Future<void> linkPhoto(PhotoLink link);
  Future<void> linkMilestone(MilestoneLink link);
}

/// Whether this account's pass has run on this phone.
abstract interface class WorkLinkFlag {
  Future<bool> done(String uid);
  Future<void> setDone(String uid);
}

class PrefsWorkLinkFlag implements WorkLinkFlag {
  static String key(String uid) => 'sondr.workLinksDone.$uid';

  @override
  Future<bool> done(String uid) async =>
      (await SharedPreferences.getInstance()).getBool(key(uid)) ?? false;

  @override
  Future<void> setDone(String uid) async =>
      (await SharedPreferences.getInstance()).setBool(key(uid), true);
}

/// The pass. Returns the plan it carried out, or null when it did not run
/// to the end — already done, the server not answering, or a write that
/// failed — in which case the flag stays unset and the next launch tries
/// again. Never throws.
Future<LinkPlan?> runWorkLinks({
  required String uid,
  required WorkLinkData data,
  required WorkLinkFlag flag,
  required List<Task> tasks,
}) async {
  try {
    if (await flag.done(uid)) return null;
    final mine = await data.posts();
    // Only the server can say which posts exist.
    if (!mine.fromServer) return null;
    final plan = planLinks(
      photos: await data.photos(),
      collages: await data.collages(),
      posts: mine.posts,
      tasks: tasks,
    );
    for (final link in plan.photos) {
      await data.linkPhoto(link);
    }
    for (final link in plan.milestones) {
      await data.linkMilestone(link);
    }
    await flag.setDone(uid);
    debugPrint(
      'SONDR work links: linked ${plan.linked} / left unlinked '
      '${plan.leftUnlinked} / already linked ${plan.alreadyLinked}',
    );
    return plan;
  } catch (e) {
    debugPrint('SONDR work links: will retry ($e)');
    return null;
  }
}

class FirestoreWorkLinkData implements WorkLinkData {
  FirestoreWorkLinkData({
    required this.photosRepo,
    required this.collagesRepo,
    required this.postsRepo,
  });

  final PhotosRepository photosRepo;
  final CollagesRepository collagesRepo;
  final PostsRepository postsRepo;

  @override
  Future<List<Photo>> photos() => photosRepo.allPhotosFrom();

  @override
  Future<List<Collage>> collages() => collagesRepo.allCollagesFrom();

  @override
  Future<({List<Post> posts, bool fromServer})> posts() => postsRepo.myPosts();

  @override
  Future<void> linkPhoto(PhotoLink link) => photosRepo.linkPost(
    link.photoId,
    postId: link.postId,
    sharedAt: link.sharedAt,
  );

  @override
  Future<void> linkMilestone(MilestoneLink link) => collagesRepo.setCover(
    link.taskId,
    link.milestoneHours,
    coverUrl: link.coverUrl,
    thumbUrl: link.thumbUrl,
    postId: link.postId,
  );
}

final workLinkFlagProvider = Provider<WorkLinkFlag>((ref) => PrefsWorkLinkFlag());

/// Held by main() on the container, like the presence writer: once the
/// account and its tasks are there, the pass runs once in the background.
final workLinksProvider = FutureProvider<LinkPlan?>((ref) async {
  final uid = ref.watch(currentUidProvider);
  final photos = ref.watch(photosRepositoryProvider);
  final collages = ref.watch(collagesRepositoryProvider);
  final posts = ref.watch(postsRepositoryProvider);
  if (uid == null || photos == null || collages == null || posts == null) {
    return null;
  }
  final tasks = await ref.watch(tasksProvider.future);
  return runWorkLinks(
    uid: uid,
    data: FirestoreWorkLinkData(
      photosRepo: photos,
      collagesRepo: collages,
      postsRepo: posts,
    ),
    flag: ref.read(workLinkFlagProvider),
    tasks: tasks,
  );
});
