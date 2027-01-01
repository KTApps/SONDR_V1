/// A milestone collage: an ordered set of photo references for one task's 20h
/// milestone. Cheap — it stores photo *ids* (not binaries); display composes
/// live from the referenced photos.
///
/// Auto-composed and saved at the milestone moment ([edited] == false). Once the
/// user curates it (tapping photos in/out) it becomes [edited] == true, which
/// protects it from being overwritten by a later auto-compose.
class Collage {
  const Collage({
    required this.taskId,
    required this.milestoneHours,
    required this.photoIds,
    required this.edited,
    this.createdAt,
    this.coverUrl,
    this.thumbUrl,
    this.postId,
    this.kind,
    this.taskName,
    this.totalSeconds,
    this.days,
    this.sessions,
  });

  /// The [milestoneHours] a finished task's record is kept under. No
  /// milestone is at 0 hours, so `{taskId}_0` is free, and everything
  /// keyed (task, hours) — the share in hand, the cover, the post link —
  /// works for a finished moment as it does for a milestone.
  static const int finishedHours = 0;

  /// What the record is of. `'finished'` for a task finished (build 123
  /// on); null on every milestone collage, before and since.
  final String? kind;

  /// A finished task's moment: its photos kept together, with the numbers
  /// it was finished with. Never a milestone — anything that reads a
  /// collage as "N hours" must leave these out.
  bool get isFinished => kind == kindFinished;

  static const String kindFinished = 'finished';

  /// The task's name when it was finished. Null on a milestone collage.
  final String? taskName;

  /// The task's whole time, first day to finish day counted, and how many
  /// sessions: what it was finished with. Null on a milestone collage.
  final int? totalSeconds;
  final int? days;
  final int? sessions;

  final String taskId;

  /// The milestone this collage belongs to (20, 40, …).
  final int milestoneHours;

  /// Ordered photo ids (`{taskId}_{timestamp}`) from [collageSelection].
  final List<String> photoIds;

  /// True once the user has edited the selection — guards against auto-compose
  /// clobbering a curated collage.
  final bool edited;

  /// Server timestamp of first composition. Null only briefly before it lands.
  final DateTime? createdAt;

  /// The milestone's cover as the post carried it — the collage, the scrim
  /// and the ring in one image — written when the milestone was shared.
  /// Null until then, or for a milestone never shared: the owner's own
  /// surfaces draw the collage instead.
  final String? coverUrl;

  /// The collage alone, small, as the post carried it — for the strip and
  /// the Milestones page. Null with [coverUrl].
  final String? thumbUrl;

  /// The milestone post this was shared as — written beside the cover from
  /// build 114, and linked once for older shares where exactly one post
  /// could be the one.
  final String? postId;

  /// Whether the milestone was shared: linked to its post, or carrying
  /// the cover it was shared with.
  bool get isShared => postId != null || coverUrl != null;

  /// Deterministic id — one collage per task+milestone.
  String get id => docId(taskId, milestoneHours);

  static String docId(String taskId, int milestoneHours) =>
      '${taskId}_$milestoneHours';

  factory Collage.fromMap(Map<String, dynamic> map) => Collage(
        taskId: (map['taskId'] as String?) ?? '',
        milestoneHours: (map['milestoneHours'] as num?)?.toInt() ?? 0,
        photoIds: [
          for (final e in (map['photoIds'] as List?) ?? const []) '$e',
        ],
        edited: (map['edited'] as bool?) ?? false,
        createdAt: _parseTime(map['createdAt']),
        coverUrl: map['coverUrl'] as String?,
        thumbUrl: map['thumbUrl'] as String?,
        postId: map['postId'] as String?,
        kind: map['kind'] as String?,
        taskName: map['taskName'] as String?,
        totalSeconds: (map['totalSeconds'] as num?)?.toInt(),
        days: (map['days'] as num?)?.toInt(),
        sessions: (map['sessions'] as num?)?.toInt(),
      );
}

/// Tolerates a Firestore `Timestamp` (duck-typed via `toDate()`), epoch millis,
/// or a `DateTime` — mirrors the feed post parser, keeping the model
/// Firestore-agnostic and testable.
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
