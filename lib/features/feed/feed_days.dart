import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/duration_format.dart';
import '../../core/utils/relative_time.dart';
import 'models/post.dart';

/// The Posts tab as days: the last week of each friend's photos, one card
/// per person per calendar day, and every milestone on a card of its own.
/// Pure, so the grouping, the order and the lines are tested without a
/// widget.

/// How long a photo stays in the feed after it was posted. It is not
/// deleted when it leaves: the post is kept, and still opens from a
/// profile or a notice.
const Duration kFeedWindow = Duration(days: 7);

/// How often the feed is drawn again while the app is open, so a photo
/// past the week goes and "20m ago" moves on.
const Duration kFeedRefresh = Duration(minutes: 5);

/// The most session posts the week's query reads, newest first. A bound on
/// what one open can cost, far above what a week of friends posts today;
/// past it the oldest of the week are the ones left out.
const int kFeedWeekLimit = 300;

/// How many milestones a page of the feed reads.
const int kMilestonePageSize = 20;

/// The clock the feed reads. A provider so a test can hold it still.
final feedNowProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// When a post sorts, and how old it is. A post whose server time has not
/// come back yet is the one just written here: it is now.
DateTime feedTimeOf(Post post, DateTime now) => post.createdAt ?? now;

/// The last day's posts and the paged milestones as one list, newest
/// first. A milestone in both appears once.
List<Post> mergeFeedPosts(
  List<Post> recent,
  List<Post> milestones, {
  required DateTime now,
}) {
  final seen = <String>{};
  final all = <Post>[
    for (final p in [...recent, ...milestones])
      if (seen.add(p.id)) p,
  ];
  all.sort((a, b) => feedTimeOf(b, now).compareTo(feedTimeOf(a, now)));
  return all;
}

/// One card in the feed.
sealed class FeedItem {
  const FeedItem();

  /// Where it sorts: a day by its newest photo, a milestone by its own.
  DateTime timeAt(DateTime now);

  /// What keys it in the list.
  String get key;
}

/// The calendar day [when] falls on, where the phone is: midnight of it.
DateTime dayOf(DateTime when) {
  final local = when.toLocal();
  return DateTime(local.year, local.month, local.day);
}

/// How many calendar days [day] is before [now]'s: 0 today, 1 yesterday.
/// Counted on the calendar, not in hours, so a clock change cannot make a
/// day 23 hours short and lose it.
int daysBefore(DateTime day, {required DateTime now}) {
  final a = dayOf(day);
  final b = dayOf(now);
  return DateTime.utc(b.year, b.month, b.day)
      .difference(DateTime.utc(a.year, a.month, a.day))
      .inDays;
}

/// One person's photos from one calendar day, newest first.
@immutable
class DayItem extends FeedItem {
  const DayItem(this.posts, {this.day});

  final List<SessionPost> posts;

  /// The calendar day the photos were posted on; null for a post shown on
  /// its own, away from the feed, where the line says no day.
  final DateTime? day;

  String get authorUid => posts.first.authorUid;
  PostAuthor get author => posts.first.author;

  @override
  DateTime timeAt(DateTime now) => feedTimeOf(posts.first, now);

  @override
  String get key {
    final d = day;
    if (d == null) return 'day-$authorUid';
    String two(int n) => n.toString().padLeft(2, '0');
    return 'day-$authorUid-${d.year}${two(d.month)}${two(d.day)}';
  }
}

@immutable
class MilestoneItem extends FeedItem {
  const MilestoneItem(this.post);

  final MilestonePost post;

  @override
  DateTime timeAt(DateTime now) => feedTimeOf(post, now);

  @override
  String get key => 'milestone-${post.id}';
}

/// The cards: for each person, a card for each calendar day they posted on
/// in the last [kFeedWindow], newest first within the day; every milestone
/// on its own. Ordered by time, a day by its newest post — so the newest
/// day is first, and a new post brings its person's card for today to the
/// top. A post older than the week is not shown (it is kept, not deleted);
/// a day with none left is gone.
///
/// Every session post goes through here whatever build wrote it: the
/// grouping reads only who posted it and when.
List<FeedItem> feedItems(List<Post> posts, {required DateTime now}) {
  final cutoff = now.subtract(kFeedWindow);
  final days = <(String, DateTime), List<SessionPost>>{};
  final items = <FeedItem>[];
  for (final p in posts) {
    switch (p) {
      case final MilestonePost m:
        items.add(MilestoneItem(m));
      case final SessionPost s:
        if (!feedTimeOf(s, now).isAfter(cutoff)) continue;
        days.putIfAbsent((s.authorUid, dayOf(feedTimeOf(s, now))), () => []).add(s);
    }
  }
  for (final MapEntry(key: (_, day), value: shots) in days.entries) {
    shots.sort((a, b) => feedTimeOf(b, now).compareTo(feedTimeOf(a, now)));
    items.add(DayItem(shots, day: day));
  }
  items.sort((a, b) => b.timeAt(now).compareTo(a.timeAt(now)));
  return items;
}

/// How long ago, as the line above a card says it: "20m ago", or "now".
String timeSince(DateTime when, {required DateTime now}) {
  final at = RelativeTime.of(when, now: now);
  return at == 'now' ? at : '$at ago';
}

const List<String> _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// The day a card is for, as its line says it: "Today", "Yesterday", then
/// the weekday — "Tue". The feed holds a week, so a weekday names one day:
/// the same weekday as today is the one a week back, today being "Today".
String dayLabel(DateTime day, {required DateTime now}) =>
    switch (daysBefore(day, now: now)) {
      <= 0 => 'Today',
      1 => 'Yesterday',
      _ => _weekdays[dayOf(day).weekday - 1],
    };

/// The line above a day: "Today · 3 photos · 4h 30m · 20m ago", and for a
/// day gone by "Tue · 3 photos · 4h 30m" — the day says when, so "3d ago"
/// after it would only say it twice. A post on its own, with no day, keeps
/// the line it always had: "3 photos · 4h 30m · 20m ago".
String dayLine(DayItem day, {required DateTime now}) {
  final n = day.posts.length;
  final seconds = day.posts.fold<int>(0, (sum, p) => sum + p.sessionSeconds);
  final on = day.day;
  final today = on == null || daysBefore(on, now: now) <= 0;
  return [
    if (on != null) dayLabel(on, now: now),
    n == 1 ? '1 photo' : '$n photos',
    DurationFormat.hm(Duration(seconds: seconds)),
    if (today) timeSince(day.timeAt(now), now: now),
  ].join(' · ');
}

/// The line above a milestone: "Guitar · 4w ago". The ring says the hours.
String milestoneLine(MilestonePost post, {required DateTime now}) =>
    '${post.taskName} · ${timeSince(feedTimeOf(post, now), now: now)}';

/// The name above a card: the handle without "@", or the name they gave.
String feedName(PostAuthor author) {
  final handle = author.username.startsWith('@')
      ? author.username.substring(1)
      : author.username;
  return handle.isNotEmpty ? handle : author.displayName;
}
