import 'package:flutter/foundation.dart';

import '../feed/models/post.dart';
import '../photos/your_work.dart';

/// A friend's shared work, as the grid on their profile draws it.
///
/// Built from the posts I am already allowed to read — the one bounded
/// query their profile has always made — and from nothing else: their
/// photos, tasks and collages are theirs alone. So the grid is what they
/// chose to put in front of people: each photo of each session they
/// shared, and a tile for each milestone or finished task they posted.
///
/// Every shape a post has ever had lands here: a session post from before
/// posts carried several photos (one tile), a day's sessions posted one by
/// one (a tile each), a milestone post with no photos of its own (its
/// cover, or the plain tile with its ring).

sealed class FriendTile {
  const FriendTile(this.post);

  /// The post a tap opens.
  final Post post;
}

/// One photo of a post.
class FriendPhotoTile extends FriendTile {
  const FriendPhotoTile(super.post, this.photo);
  final PostPhoto photo;
}

/// A milestone reached or a task finished: a collage tile with a ring.
class FriendMomentTile extends FriendTile {
  const FriendMomentTile(MilestonePost super.post);

  MilestonePost get moment => post as MilestonePost;
  bool get finished => post is FinishedPost;

  /// What the ring says.
  String get ring {
    final p = post;
    if (p is FinishedPost) return finishedRingLabel(p.totalSeconds);
    return '${hours}h';
  }

  /// The milestone's hours. A post from before the field was written
  /// carries none; the task's total at the time stands in.
  int get hours =>
      moment.milestoneHours > 0 ? moment.milestoneHours : moment.totalHours;
}

@immutable
class FriendMonth {
  const FriendMonth({required this.month, required this.tiles, required this.summary});

  final DateTime month;
  final List<FriendTile> tiles;
  final String summary;
}

/// Their posts by month, newest first, each post's tiles in its own order.
/// [now] places a post whose time has not landed yet.
List<FriendMonth> friendMonths(List<Post> posts, {DateTime? now}) {
  final sorted = [...posts];
  final fallback = now ?? DateTime.now();
  DateTime at(Post p) => p.createdAt ?? fallback;
  // Stable: the query's own order breaks a tie.
  final order = {for (var i = 0; i < sorted.length; i++) sorted[i].id: i};
  sorted.sort((a, b) {
    final c = at(b).compareTo(at(a));
    return c != 0 ? c : order[a.id]!.compareTo(order[b.id]!);
  });

  final byMonth = <DateTime, List<FriendTile>>{};
  for (final p in sorted) {
    final month = DateTime(at(p).year, at(p).month);
    final into = byMonth[month] ??= [];
    switch (p) {
      case MilestonePost():
        into.add(FriendMomentTile(p));
      case SessionPost():
        for (final photo in p.photos) {
          if (photo.url.isEmpty) continue;
          into.add(FriendPhotoTile(p, photo));
        }
    }
  }
  final months = byMonth.keys.where((m) => byMonth[m]!.isNotEmpty).toList()
    ..sort((a, b) => b.compareTo(a));
  return [
    for (final m in months)
      FriendMonth(
        month: m,
        tiles: byMonth[m]!,
        summary: workSummaryLine(
          photos: byMonth[m]!.whereType<FriendPhotoTile>().length,
          finished: byMonth[m]!
              .whereType<FriendMomentTile>()
              .where((t) => t.finished)
              .length,
          milestones: byMonth[m]!
              .whereType<FriendMomentTile>()
              .where((t) => !t.finished)
              .length,
        ),
      ),
  ];
}

/// How many milestones, and how many finished tasks, they have shared.
({int milestones, int finished}) friendFigures(List<Post> posts) {
  var milestones = 0;
  var finished = 0;
  for (final p in posts) {
    if (p is FinishedPost) {
      finished++;
    } else if (p is MilestonePost) {
      milestones++;
    }
  }
  return (milestones: milestones, finished: finished);
}

/// "Friends since November" — or with its year, once it is not this one's
/// November any more. Null when nobody knows when.
String? friendsSinceLabel(DateTime? since, {DateTime? now}) {
  if (since == null) return null;
  const months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July',
    'August', 'September', 'October', 'November', 'December',
  ];
  final today = now ?? DateTime.now();
  final monthsAgo = (today.year - since.year) * 12 + today.month - since.month;
  final name = months[since.month - 1];
  return monthsAgo >= 12 ? 'Friends since $name ${since.year}' : 'Friends since $name';
}
