import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/profile/friend_work.dart';

/// A friend's profile is drawn from their posts, and from nothing else —
/// so every shape a post has been stored in has to land in the grid. Each
/// map here is a post document as some build wrote it; none is rewritten.
void main() {
  Map<String, dynamic> base(DateTime at) => {
    'authorUid': 'them',
    'author': {'username': 'cass', 'displayName': 'Cass'},
    'createdAt': at.millisecondsSinceEpoch,
  };

  // Before 112: a session post with one photo, and no `type` at all.
  final oldSession = Post.fromMap('s-old', {
    ...base(DateTime(2026, 3, 4, 9)),
    'photos': [
      {'url': 'https://x/old.jpg', 'storagePath': 'p/old'},
    ],
    'taskName': 'Piano',
    'sessionSeconds': 1800,
  });
  // A day's sessions, as 112 on posts them: several photos on one post.
  final daySession = Post.fromMap('s-day', {
    ...base(DateTime(2026, 3, 9, 9)),
    'type': 'session',
    'photos': [
      for (final n in ['a', 'b', 'c']) {'url': 'https://x/$n.jpg', 'storagePath': 'p/$n'},
    ],
    'taskName': 'Piano',
    'sessionSeconds': 5400,
    'audience': ['me', 'them'],
  });
  // A session shared with no photo: nothing to picture.
  final bareSession = Post.fromMap('s-bare', {
    ...base(DateTime(2026, 3, 10, 9)),
    'type': 'session',
    'taskName': 'Piano',
    'sessionSeconds': 600,
  });
  // The first milestone posts: the hours, and no cover, thumb or photos.
  final oldMilestone = Post.fromMap('m-old', {
    ...base(DateTime(2026, 2, 1, 9)),
    'type': 'milestone',
    'taskName': 'Piano',
    'milestoneHours': 20,
    'totalHours': 20,
  });
  // One written before `milestoneHours`: the task's total stands in.
  final olderMilestone = Post.fromMap('m-older', {
    ...base(DateTime(2026, 1, 1, 9)),
    'type': 'milestone',
    'taskName': 'Piano',
    'totalHours': 40,
  });
  // A milestone as it is posted now: a cover, a thumb, its photos.
  final newMilestone = Post.fromMap('m-new', {
    ...base(DateTime(2026, 3, 20, 9)),
    'type': 'milestone',
    'taskName': 'Piano',
    'milestoneHours': 60,
    'totalHours': 61,
    'coverUrl': 'https://x/cover.jpg',
    'thumbUrl': 'https://x/thumb.jpg',
    'photos': [
      {'url': 'https://x/m1.jpg', 'storagePath': 'p/m1'},
      {'url': 'https://x/m2.jpg', 'storagePath': 'p/m2'},
    ],
  });
  // Build 123: a task finished.
  final finished = Post.fromMap('f-1', {
    ...base(DateTime(2026, 3, 21, 9)),
    'type': 'finished',
    'taskName': 'The Hobbit',
    'totalSeconds': 27780,
    'milestoneHours': 0,
  });

  final all = [finished, newMilestone, bareSession, daySession, oldSession, oldMilestone, olderMilestone];

  test('every stored shape parses as what it is', () {
    expect(oldSession, isA<SessionPost>());
    expect(daySession, isA<SessionPost>());
    expect(oldMilestone, isA<MilestonePost>());
    expect(oldMilestone, isNot(isA<FinishedPost>()));
    expect(finished, isA<FinishedPost>());
  });

  test('months newest first; a tile per shared photo, one per milestone or finished task', () {
    final months = friendMonths(all);
    expect([for (final m in months) m.month], [DateTime(2026, 3), DateTime(2026, 2), DateTime(2026, 1)]);
    String label(FriendTile t) => switch (t) {
      FriendPhotoTile(:final post, :final photo) => '${post.id} ${photo.url.split('/').last}',
      FriendMomentTile(:final post, :final finished) => '${post.id} ${finished ? 'finished' : 'milestone'}',
    };
    expect(months[0].tiles.map(label), [
      'f-1 finished',
      'm-new milestone',
      's-day a.jpg',
      's-day b.jpg',
      's-day c.jpg',
      's-old old.jpg',
    ]);
    expect(months[0].summary, '4 photos · 1 finished · 1 milestone');
    expect(months[1].tiles.map(label), ['m-old milestone']);
    expect(months[1].summary, '1 milestone');
    expect(months[2].summary, '1 milestone');
  });

  test('what a tile says: a milestone its hours, a finished task its own', () {
    FriendMomentTile of(Post p) => FriendMomentTile(p as MilestonePost);
    expect(of(newMilestone).ring, '60h');
    expect(of(newMilestone).hours, 60);
    expect(of(oldMilestone).ring, '20h');
    // No milestoneHours on the document: the total at the time.
    expect(of(olderMilestone).hours, 40);
    expect(of(olderMilestone).ring, '40h');
    expect(of(olderMilestone).finished, isFalse);
    // A finished post's milestoneHours is 0 — never "0 hours".
    expect(of(finished).finished, isTrue);
    expect(of(finished).ring, '7h');
  });

  test('the figures: finished tasks are not milestones', () {
    expect(friendFigures(all), (milestones: 3, finished: 1));
    expect(friendFigures(const []), (milestones: 0, finished: 0));
    expect(friendFigures([oldSession, daySession]), (milestones: 0, finished: 0));
  });

  test('a post whose time has not landed is placed now, not lost', () {
    final pending = Post.fromMap('s-now', {
      'authorUid': 'them',
      'author': {'username': 'cass', 'displayName': 'Cass'},
      'photos': [
        {'url': 'https://x/now.jpg', 'storagePath': 'p/now'},
      ],
      'taskName': 'Piano',
      'sessionSeconds': 60,
    });
    final months = friendMonths([pending, oldSession], now: DateTime(2026, 6, 2));
    expect(months.first.month, DateTime(2026, 6));
    expect(months.first.tiles.single.post.id, 's-now');
  });

  test('nothing shared, or nothing to picture: no months', () {
    expect(friendMonths(const []), isEmpty);
    expect(friendMonths([bareSession]), isEmpty);
  });

  test('"Friends since <Month>", with the year once it is a year back; nothing when unknown', () {
    final now = DateTime(2027, 1, 1);
    expect(friendsSinceLabel(DateTime(2026, 11, 9), now: now), 'Friends since November');
    expect(friendsSinceLabel(DateTime(2026, 2, 1), now: now), 'Friends since February');
    expect(friendsSinceLabel(DateTime(2026, 1, 31), now: now), 'Friends since January 2026');
    expect(friendsSinceLabel(DateTime(2024, 6, 1), now: now), 'Friends since June 2024');
    expect(friendsSinceLabel(DateTime(2027, 1, 1), now: now), 'Friends since January');
    expect(friendsSinceLabel(null, now: now), isNull);
  });
}
