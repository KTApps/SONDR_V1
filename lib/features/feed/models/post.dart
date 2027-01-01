import 'package:flutter/foundation.dart';

import '../band_story.dart' show SegmentUnit;
import '../collage_layout.dart' show PhotoFraming;

/// Feed posts. Two kinds give the feed its rhythm (big milestone cards and
/// tiny session logs); a sealed hierarchy parsed by `type` lets the feed
/// switch on the kind cleanly. A third, a habit streak, was carried here
/// unbuilt for long enough to be worth removing — nothing ever created one,
/// and a `type` the app does not write parses as a session log. All share an author, timestamp,
/// optional caption and a list of attached [photos], and an `audience` (the
/// author's accepted friends at post time + self) that scopes who can read it —
/// see the friends-only feed rules.
///
/// `finished` (build 123) is a task finished: a [FinishedPost], which IS a
/// [MilestonePost] in every way but its words — a collage, a cover, a ring —
/// so everything that draws or opens a milestone draws and opens it. A
/// build before 123 reads the unknown type as a session log, and the post
/// carries `sessionSeconds` so what that build says is at least true.
enum PostType { milestone, session, finished }

/// Denormalized author identity stored on each post so the feed renders without
/// extra profile reads (which the rules keep private).
class PostAuthor {
  const PostAuthor({required this.username, required this.displayName});

  final String username;
  final String displayName;

  String get label => displayName.isNotEmpty ? displayName : '@$username';

  Map<String, dynamic> toMap() => {
    'username': username,
    'displayName': displayName,
  };

  factory PostAuthor.fromMap(Map<String, dynamic> map) => PostAuthor(
    username: (map['username'] as String?) ?? '',
    displayName: (map['displayName'] as String?) ?? '',
  );
}

/// One photo attached to a post: the friends-readable download [url] plus the
/// Storage [storagePath] it lives at (under the author's posts space). The path
/// is kept so the binary can be deleted when the post is — it points at the
/// post's own copy, never the private gallery original. Posts are multi-photo
/// (the [Post.photos] list); today's flows attach at most one, but this schema
/// is the keystone the multi-photo feed rebuild turns on.
class PostPhoto {
  const PostPhoto({
    required this.url,
    required this.storagePath,
    this.sessionIndex,
    this.framing = PhotoFraming.none,
    this.page = true,
  });

  final String url;
  final String storagePath;

  /// Which of the post's [MilestonePost.segments] this photo belongs to —
  /// the session it was taken at the end of. Null on a session post, and
  /// on milestone posts written before stories.
  final int? sessionIndex;

  /// How the photo is framed in its collage tile — the zoom and nudge the
  /// author set when arranging. The plain cover crop when they set none,
  /// and on every post from before.
  final PhotoFraming framing;

  /// Whether the photo has a page of its own in a milestone's story. False
  /// once its author deletes the page: the photo stays in the collage —
  /// the cover, the thumbnail and the drawn fallback — and only its page
  /// goes. Written only when false; every photo before it has a page.
  final bool page;

  PostPhoto withoutPage() => PostPhoto(
    url: url,
    storagePath: storagePath,
    sessionIndex: sessionIndex,
    framing: framing,
    page: false,
  );

  Map<String, dynamic> toMap() => {
    'url': url,
    'storagePath': storagePath,
    if (sessionIndex != null) 'sessionIndex': sessionIndex,
    if (framing != PhotoFraming.none) 'framing': framing.toMap(),
    if (!page) 'page': false,
  };

  factory PostPhoto.fromMap(Map<String, dynamic> map) => PostPhoto(
    url: (map['url'] as String?) ?? '',
    storagePath: (map['storagePath'] as String?) ?? '',
    sessionIndex: map['sessionIndex'] is num
        ? (map['sessionIndex'] as num).toInt()
        : null,
    framing: PhotoFraming.fromMap(map['framing']),
    page: map['page'] != false,
  );

  /// Value equality so a photo list round-trips (write → read → equal).
  @override
  bool operator ==(Object other) =>
      other is PostPhoto &&
      other.url == url &&
      other.storagePath == storagePath &&
      other.sessionIndex == sessionIndex &&
      other.framing == framing &&
      other.page == page;

  @override
  int get hashCode => Object.hash(url, storagePath, sessionIndex, framing, page);
}

/// One segment of a milestone band's effort, as stored on the post.
///
/// A session — or, on a post whose task predates the session log, a day.
/// Which it is, is the post's [MilestonePost.unit]; never both in one post.
@immutable
class PostSegment {
  const PostSegment({
    required this.at,
    required this.seconds,
    this.photo = false,
  });

  /// Epoch milliseconds: the session's start, or the day's midnight.
  final int at;
  final int seconds;

  /// Whether one of the post's photos belongs to it.
  final bool photo;

  Map<String, dynamic> toMap() => {'at': at, 'seconds': seconds, 'photo': photo};

  static PostSegment? fromMap(Map<String, dynamic> map) {
    final at = map['at'];
    final seconds = map['seconds'];
    if (at is! num || seconds is! num) return null;
    return PostSegment(
      at: at.toInt(),
      seconds: seconds.toInt(),
      photo: map['photo'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PostSegment &&
      other.at == at &&
      other.seconds == seconds &&
      other.photo == photo;

  @override
  int get hashCode => Object.hash(at, seconds, photo);
}

sealed class Post {
  const Post({
    required this.id,
    required this.authorUid,
    required this.author,
    required this.createdAt,
    required this.caption,
    this.photos = const [],
    this.likeCount = 0,
    this.commentCount = 0,
    this.pending = false,
    this.audience,
  });

  final String id;
  final String authorUid;
  final PostAuthor author;

  /// From a build before posts were written once, complete: a post written
  /// the moment Share was tapped and never finished. Read so it can be
  /// kept out of every list; nothing writes it any more.
  final bool pending;

  /// Null only briefly between a local write and the server timestamp landing.
  final DateTime? createdAt;
  final String? caption;

  /// The post's attached photos, in display order; empty for a photoless post.
  /// Replaces the old single `photoUrl` — the multi-photo schema is the pivot of
  /// the feed rebuild.
  final List<PostPhoto> photos;

  /// Denormalized interaction counts, bumped ±1 via batched writes alongside the
  /// like mirror / comment doc. They ride the feed stream, so cards show live
  /// counts with no extra reads.
  final int likeCount;
  final int commentCount;

  /// Who the post reaches, as this copy of it says. Null where there is no
  /// such list to read — a mock, a card drawn before its post is written.
  final List<String>? audience;

  /// Whether [uid] may still like and unlike this post, as far as this
  /// copy can tell.
  ///
  /// The rules take a like only from somebody in the audience. A post can
  /// stay on screen after its author has taken me out of it — a page left
  /// open, a profile's list read a moment before — and a Like tapped there
  /// was a write sent only to be refused, the unlike included. True when
  /// the copy carries no audience: not knowing is not a reason to refuse.
  bool reaches(String? uid) {
    final list = audience;
    return list == null || (uid != null && list.contains(uid));
  }

  PostType get type;

  factory Post.fromMap(String id, Map<String, dynamic> map) {
    final author = PostAuthor.fromMap(
      Map<String, dynamic>.from((map['author'] as Map?) ?? const {}),
    );
    final authorUid = (map['authorUid'] as String?) ?? '';
    final createdAt = _parseTime(map['createdAt']);
    final caption = map['caption'] as String?;
    final photos = _parsePhotos(map['photos']);
    final likeCount = _int(map['likeCount']);
    final commentCount = _int(map['commentCount']);
    final pending = map['pending'] == true;
    final audience = map['audience'] is List
        ? [for (final u in map['audience'] as List) '$u']
        : null;

    switch (map['type']) {
      case 'finished':
        final total = _int(map['totalSeconds']);
        return FinishedPost(
          id: id,
          authorUid: authorUid,
          author: author,
          createdAt: createdAt,
          caption: caption,
          photos: photos,
          likeCount: likeCount,
          commentCount: commentCount,
          pending: pending,
          audience: audience,
          taskName: (map['taskName'] as String?) ?? '',
          totalSeconds: total,
          days: _intOrNull(map['days']),
          sessionCount: _intOrNull(map['sessionCount']),
          photoCount: _intOrNull(map['photoCount']),
          coverUrl: map['coverUrl'] as String?,
          coverStoragePath: map['coverStoragePath'] as String?,
          thumbUrl: map['thumbUrl'] as String?,
          thumbStoragePath: map['thumbStoragePath'] as String?,
        );
      case 'milestone':
        return MilestonePost(
          id: id,
          authorUid: authorUid,
          author: author,
          createdAt: createdAt,
          caption: caption,
          photos: photos,
          likeCount: likeCount,
          commentCount: commentCount,
          pending: pending,
          audience: audience,
          taskName: (map['taskName'] as String?) ?? '',
          milestoneHours: _int(map['milestoneHours']),
          totalHours: _int(map['totalHours']),
          coverUrl: map['coverUrl'] as String?,
          coverStoragePath: map['coverStoragePath'] as String?,
          thumbUrl: map['thumbUrl'] as String?,
          thumbStoragePath: map['thumbStoragePath'] as String?,
          segments: _parseSegments(map['sessions']),
          unit: switch (map['unit']) {
            'session' => SegmentUnit.session,
            _ => null,
          },
          days: _intOrNull(map['days']),
          sessionCount: _intOrNull(map['sessionCount']),
        );
      default:
        return SessionPost(
          id: id,
          authorUid: authorUid,
          author: author,
          createdAt: createdAt,
          caption: caption,
          photos: photos,
          likeCount: likeCount,
          commentCount: commentCount,
          pending: pending,
          audience: audience,
          taskName: (map['taskName'] as String?) ?? '',
          sessionSeconds: _int(map['sessionSeconds']),
          bandSeconds: map['bandSeconds'] is num
              ? (map['bandSeconds'] as num).toInt()
              : null,
          firstSession: map['firstSession'] == true,
        );
    }
  }
}

/// Milestone reached — the hero is the completed dual ring + big hours figure.
class MilestonePost extends Post {
  const MilestonePost({
    required super.id,
    required super.authorUid,
    required super.author,
    required super.createdAt,
    required super.caption,
    super.photos,
    super.likeCount,
    super.commentCount,
    super.pending,
    super.audience,
    required this.taskName,
    required this.milestoneHours,
    required this.totalHours,
    this.segments = const [],
    this.unit,
    this.coverUrl,
    this.coverStoragePath,
    this.thumbUrl,
    this.thumbStoragePath,
    this.days,
    this.sessionCount,
  });

  final String taskName;

  /// How long the task had been going when this was posted — its first
  /// day of work to this one, both counted — and how many sessions it had
  /// taken. Written from build 123; null on every post before, which
  /// shows no such line.
  final int? days;
  final int? sessionCount;

  /// The milestone band reached (20, 40, 60, …).
  final int milestoneHours;

  /// Lifetime hours on the task at post time.
  final int totalHours;

  /// The band's effort, segment by segment, chronological — the story's
  /// bar. Empty on posts written before stories existed; they render as
  /// a single page with no bar.
  final List<PostSegment> segments;

  /// What a segment is: a session, or a day where the task predates the
  /// session log. Null when there are no segments.
  final SegmentUnit? unit;

  /// Whether this post carries a story at all.
  bool get hasStory => segments.isNotEmpty && unit != null;

  /// The cover as one image — the collage, the scrim and the ring, drawn
  /// at share time and uploaded beside the photos. The feed shows it for
  /// the first page when it is there and draws the collage when it is not
  /// (every post from before covers were made). What a share to another
  /// app would send.
  final String? coverUrl;

  /// Where the cover's binary lives, so deleting the post removes it.
  final String? coverStoragePath;

  /// The collage alone, small — no ring, no scrim, no text — rendered at
  /// share time beside the cover, for the strips and the thumbs. Null on
  /// a post from before; those draw the collage from their photos.
  final String? thumbUrl;
  final String? thumbStoragePath;

  @override
  PostType get type => PostType.milestone;
}

/// A task finished: its photos as one collage, a ring with the whole time.
///
/// A [MilestonePost] so that every place a milestone is drawn, opened,
/// commented on or deleted takes it as it is — with no hours to its name
/// ([milestoneHours] is 0), no story, and [totalSeconds] in the ring. Ask
/// `is FinishedPost` before calling a [MilestonePost] "N hours".
class FinishedPost extends MilestonePost {
  const FinishedPost({
    required super.id,
    required super.authorUid,
    required super.author,
    required super.createdAt,
    required super.caption,
    super.photos,
    super.likeCount,
    super.commentCount,
    super.pending,
    super.audience,
    required super.taskName,
    required this.totalSeconds,
    super.days,
    super.sessionCount,
    this.photoCount,
    super.coverUrl,
    super.coverStoragePath,
    super.thumbUrl,
    super.thumbStoragePath,
  }) : super(milestoneHours: 0, totalHours: totalSeconds ~/ 3600);

  /// Everything ever logged on the task when it was finished.
  final int totalSeconds;

  /// How many photos the task had, all told — the collage shows some.
  final int? photoCount;

  @override
  PostType get type => PostType.finished;
}

/// Session log — deliberately tiny ("logged 2h 15m · Spanish").
class SessionPost extends Post {
  const SessionPost({
    required super.id,
    required super.authorUid,
    required super.author,
    required super.createdAt,
    required super.caption,
    super.photos,
    super.likeCount,
    super.commentCount,
    super.pending,
    super.audience,
    required this.taskName,
    required this.sessionSeconds,
    this.bandSeconds,
    this.firstSession = false,
  });

  final String taskName;
  final int sessionSeconds;

  /// The task's seconds into its current 20-hour band once this session
  /// was credited — what the card's ring fills to. Null on posts written
  /// before it was stored; they show no ring.
  final int? bandSeconds;

  /// The task's first time ever: it had no seconds before this one.
  /// Stored once, when the post is written, and never worked out again.
  final bool firstSession;

  @override
  PostType get type => PostType.session;
}

int _int(dynamic v) => v is num ? v.toInt() : 0;

int? _intOrNull(dynamic v) => v is num ? v.toInt() : null;

/// Parse the stored `sessions` array, tolerating a missing or malformed
/// field (→ empty) so old docs never throw.
List<PostSegment> _parseSegments(dynamic v) {
  if (v is! List) return const [];
  return [
    for (final e in v)
      if (e is Map) ?PostSegment.fromMap(Map<String, dynamic>.from(e)),
  ];
}

/// Parse the stored `photos` array into [PostPhoto]s, tolerating a missing or
/// malformed field (→ empty) so old/partial docs never throw.
List<PostPhoto> _parsePhotos(dynamic v) {
  if (v is! List) return const [];
  return [
    for (final e in v)
      if (e is Map) PostPhoto.fromMap(Map<String, dynamic>.from(e)),
  ];
}

/// Tolerates a Firestore `Timestamp` (duck-typed via `toDate()` so this model
/// stays Firestore-agnostic and testable), epoch millis, or a `DateTime`.
DateTime? _parseTime(dynamic v) {
  if (v == null) return null;
  if (v is DateTime) return v;
  if (v is int) return DateTime.fromMillisecondsSinceEpoch(v);
  try {
    return (v as dynamic).toDate() as DateTime;
  } catch (_) {
    return null;
  }
}
