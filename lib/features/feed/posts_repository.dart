import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import '../photos/local_first.dart';
import '../notifications/notifications_repository.dart';
import 'models/comment.dart';
import '../friends/friends_repository.dart';
import '../reports/report.dart';
import 'band_story.dart' show SegmentUnit;
import 'feed_days.dart';
import 'models/post.dart';

/// Reads the friends-only feed and creates posts. Posts live in a top-level
/// `posts` collection; each carries an `audience` array (the author's accepted
/// friends at post time + self) so the feed is a single array-contains query and
/// the read rule needs no per-post friendship lookup.
/// The comment a reply was for is not there any more. Thrown by
/// [PostsRepository.addComment] before it writes anything.
class CommentGone implements Exception {
  const CommentGone();
}

/// What the sheet says for [CommentGone].
const String kCommentGone = 'This comment was deleted.';

class PostsRepository {
  PostsRepository({
    required this.db,
    required this.uid,
    NotificationsWriter? notifier,
  }) : notifier = notifier ?? FirestoreNotificationsWriter(db: db, uid: uid);

  /// Puts a notice beside each action: a like, a comment, a reply, a
  /// milestone shared.
  final NotificationsWriter notifier;

  final FirebaseFirestore db;
  final String uid;

  CollectionReference<Map<String, dynamic>> get _posts =>
      db.collection('posts');

  /// Everything posted since [since] that this user is in the audience of
  /// — their friends' and their own — newest first, at most [limit]: the
  /// feed's days are built from it. The audience filter is what makes the read
  /// rule provable. Index: (audience array-contains, createdAt desc).
  Stream<List<Post>> watchSince(DateTime since, {int limit = kFeedWeekLimit}) {
    return _posts
        .where('audience', arrayContains: uid)
        .where('createdAt', isGreaterThan: Timestamp.fromDate(since))
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots()
        .map(
          (snap) => withoutPending([for (final d in snap.docs) Post.fromMap(d.id, d.data())]),
        );
  }

  /// The newest [limit] milestones this user is in the audience of. They
  /// stay in the feed for good, so they are paged: the limit grows as the
  /// feed is scrolled. Index: (type, audience array-contains, createdAt
  /// desc).
  Stream<List<Post>> watchMilestones(int limit) {
    return _posts
        .where('type', isEqualTo: PostType.milestone.name)
        .where('audience', arrayContains: uid)
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots()
        .map(
          (snap) => withoutPending([for (final d in snap.docs) Post.fromMap(d.id, d.data())]),
        );
  }

  /// Delete one photo's page from my milestone: the photo stays in the
  /// collage — the cover, the thumbnail, its file — and only its page goes.
  Future<void> hidePhotoPage(MilestonePost post, int photoIndex) async {
    if (post.authorUid != uid) throw StateError('not my post');
    final photos = [
      for (var i = 0; i < post.photos.length; i++)
        (i == photoIndex ? post.photos[i].withoutPage() : post.photos[i]).toMap(),
    ];
    await _posts.doc(post.id).update({'photos': photos});
  }

  /// Someone's posts that I am in the audience of, newest first — what their
  /// profile shows. Bounded: a profile is a glance at what they have been
  /// doing, not an archive, and the count beside each heading is the length
  /// of this list (capped, so it can read "100+").
  ///
  /// The `audience array-contains` is not a nicety. The read rule requires
  /// the reader to be in the audience, and a query whose rule leans on
  /// per-document data it does not constrain fails WHOLESALE rather than
  /// omitting rows — so without this filter a profile does not show fewer
  /// posts, it errors. Needs the (authorUid, audience, createdAt) composite
  /// index. See test/rules/rules.test.mjs.
  Future<List<Post>> postsByAuthor(
    String authorUid, {
    int limit = kProfilePostsLimit,
    Source source = Source.serverAndCache,
  }) async {
    final snap = await _posts
        .where('authorUid', isEqualTo: authorUid)
        .where('audience', arrayContains: uid)
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .get(GetOptions(source: source));
    return withoutPending([for (final d in snap.docs) Post.fromMap(d.id, d.data())]);
  }

  /// Every post of mine, newest first, uncapped — what "Your work" opens
  /// a shared photo or milestone as, and what the one-time link backfill
  /// matches against. [fromServer] is false when the answer is the cache's
  /// alone: only a server answer may say a post has gone.
  ///
  /// The author is always in their own post's audience (the create rule
  /// insists), so the same provable query a profile uses reaches all of
  /// them, on the same (authorUid, audience, createdAt) index.
  Future<({List<Post> posts, bool fromServer})> myPosts() async {
    final snap = await _posts
        .where('authorUid', isEqualTo: uid)
        .where('audience', arrayContains: uid)
        .orderBy('createdAt', descending: true)
        .get();
    return (
      posts: [for (final d in snap.docs) Post.fromMap(d.id, d.data())],
      fromServer: !snap.metadata.isFromCache,
    );
  }

  /// The newest [count] comments under one of my posts, newest first. The
  /// post's author may list every comment under it (see the rules), so no
  /// audience filter is needed — or wanted: one narrowed away from them is
  /// still theirs to see under their own post.
  Future<List<Comment>> latestComments(String postId, {int count = 2}) async {
    final snap = await _posts
        .doc(postId)
        .collection('comments')
        .orderBy('createdAt', descending: true)
        .limit(count)
        .get();
    return [for (final d in snap.docs) Comment.fromMap(d.id, d.data())];
  }

  /// A fresh post id, made on the client, so a post can be written by id
  /// and a share retried without a second post.
  String newPostId() => _posts.doc().id;

  /// Who I am, as a post names its author.
  Future<PostAuthor> author() => _author();

  /// Who my posts reach: my accepted friends, and me.
  Future<List<String>> audience() => _audience();

  Future<PostAuthor> _author() async {
    final doc = await db
        .collection('users')
        .doc(uid)
        .collection('meta')
        .doc('profile')
        .get();
    return PostAuthor(
      username: (doc.data()?['username'] as String?) ?? '',
      displayName: (doc.data()?['displayName'] as String?) ?? '',
    );
  }

  /// The audience for a new post: the author's accepted friends plus self (so
  /// the author's own posts surface in their feed). A post-time snapshot.
  Future<List<String>> _audience() async {
    final snap = await db
        .collection('friendships')
        .where('users', arrayContains: uid)
        .get();
    final ids = <String>{uid};
    for (final d in snap.docs) {
      final data = d.data();
      if (data['status'] != 'accepted') continue;
      for (final u in (data['users'] as List? ?? const [])) {
        if ('$u' != uid) ids.add('$u');
      }
    }
    return ids.toList();
  }

  /// Returns the new post's id. [photos] are the post's attached images (already
  /// uploaded to the posts space via [uploadPostPhoto]); [caption] is written
  /// straight through (today's flows pass null, but the field is live).
  Future<String> _create(
    String type,
    Map<String, dynamic> payload, {
    String? caption,
    List<PostPhoto> photos = const [],
  }) async {
    final author = await _author();
    final audience = await _audience();
    final ref = await _posts.add({
      'authorUid': uid,
      'author': author.toMap(),
      'type': type,
      'createdAt': FieldValue.serverTimestamp(),
      'caption': caption,
      'photos': [for (final p in photos) p.toMap()],
      'audience': audience,
      'likeCount': 0,
      'commentCount': 0,
      ...payload,
    });
    // A milestone's notices are the server's to write, once the post
    // lands (functions/src/milestone.ts): the rules now take a notice only
    // in the same write as what it announces, and this write is the post.
    return ref.id;
  }

  /// One post by id, or null if it is gone or does not reach this user.
  /// What a notification opens.
  Future<Post?> fetchPost(String postId) async {
    try {
      final doc = await _posts.doc(postId).get();
      final data = doc.data();
      if (data == null) return null;
      return Post.fromMap(doc.id, data);
    } catch (e) {
      debugPrint('SONDR post fetch error: ${e.runtimeType}');
      return null;
    }
  }

  // --- Likes -------------------------------------------------------------

  /// The post ids this user has liked — one stream off their own `likes`
  /// mirror, so cards can fill the heart without a per-post existence check.
  Stream<Set<String>> watchMyLikes() {
    return db
        .collection('users')
        .doc(uid)
        .collection('likes')
        .snapshots()
        .map((snap) => snap.docs.map((d) => d.id).toSet());
  }

  /// Like or unlike [postId]. One batch, three writes, all or none: the
  /// user's own mirror (what fills the heart), the post's copy
  /// (`posts/{id}/likes/{uid}`, what the author's Likes sheet lists), and
  /// the counter on the post.
  ///
  /// [authorUid] is who to tell; the writer says nothing to yourself.
  ///
  /// [audience] is who the caller's copy of the post reaches, when it has
  /// one. Outside it, nothing is sent: the rules take a like — and an
  /// unlike — only from somebody the post still reaches, so the batch
  /// would go out only to be refused.
  Future<void> setLike(
    String postId,
    bool liked, {
    String? authorUid,
    List<String>? audience,
  }) async {
    if (audience != null && !audience.contains(uid)) return;
    final me = await _author();
    final likeRef = db
        .collection('users')
        .doc(uid)
        .collection('likes')
        .doc(postId);
    final postRef = _posts.doc(postId);
    final onPost = postRef.collection('likes').doc(uid);
    final batch = db.batch();
    if (liked) {
      batch.set(likeRef, {'createdAt': FieldValue.serverTimestamp()});
      batch.set(onPost, {'at': FieldValue.serverTimestamp()});
      batch.update(postRef, {'likeCount': FieldValue.increment(1)});
      if (authorUid != null) {
        notifier.add(
          batch,
          recipientUid: authorUid,
          type: NotificationType.like,
          actorHandle: me.username,
          postId: postId,
        );
      }
    } else {
      batch.delete(likeRef);
      batch.delete(onPost);
      batch.update(postRef, {'likeCount': FieldValue.increment(-1)});
    }
    await batch.commit();
  }

  /// Who liked [postId], newest first. Readable by anyone the post
  /// reaches; the author opens it from the word "Likes" on their own post.
  /// Likes made before the post kept its own copy are not here — the sheet
  /// starts from the day it existed.
  Stream<List<PostLike>> watchLikes(String postId) {
    return _posts
        .doc(postId)
        .collection('likes')
        .orderBy('at', descending: true)
        .snapshots()
        .map(
          (snap) => [
            for (final d in snap.docs)
              PostLike(uid: d.id, at: _toTime(d.data()['at'])),
          ],
        );
  }

  static DateTime? _toTime(dynamic v) {
    if (v == null) return null;
    try {
      return (v as dynamic).toDate() as DateTime;
    } catch (_) {
      return null;
    }
  }

  // --- Comments ----------------------------------------------------------

  /// A post's comments, oldest first — the ones this reader is still in.
  ///
  /// The `array-contains` is not a nicety: the read rule requires the reader
  /// to be in the comment's audience, and a query whose rule leans on
  /// per-document data it does not constrain fails WHOLESALE rather than
  /// omitting rows. Without this filter the thread does not shorten, it
  /// errors. See test/rules/rules.test.mjs.
  Stream<List<Comment>> watchComments(String postId) {
    return _posts
        .doc(postId)
        .collection('comments')
        .where('audience', arrayContains: uid)
        .orderBy('createdAt')
        .snapshots()
        .map(
          (snap) =>
              snap.docs.map((d) => Comment.fromMap(d.id, d.data())).toList(),
        );
  }

  /// Add a comment — or a reply, when [parentId] names a top-level
  /// comment on this post. A reply to a reply attaches to the same parent;
  /// the rules refuse anything deeper. Batched with the post's commentCount
  /// bump, and with the notices: the post's author hears of a comment, the
  /// parent's author of a reply (and the post's author too, if different).
  Future<void> addComment(String postId, String text, {String? parentId}) async {
    final t = text.trim();
    if (t.isEmpty) return;
    final author = await _author();
    // The comment's audience is the post's, exactly — the rules check it
    // against the post and refuse anything else. A copy rather than a
    // reference because the commenter does not own the post and so could
    // never prune its audience; they can prune their own comment's.
    final post = await _posts.doc(postId).get();
    final audience = [
      for (final u in (post.data()?['audience'] as List? ?? const [])) '$u',
    ];
    final postAuthor = (post.data()?['authorUid'] as String?) ?? '';
    String? parentAuthor;
    if (parentId != null) {
      // The comment being answered may have gone while its replies stayed
      // on screen — a reply outlives its parent as a top-level row (see
      // threadOf), with Reply still under it. The rules take a reply only
      // under a parent that exists, so that one was sent to be refused and
      // reported as "Couldn't post comment", which no retry could fix. Say
      // what happened instead, before anything is written.
      //
      // To anyone but the post's author a missing comment reads as a
      // refusal, not as "not there" (the read rule looks at the document),
      // so both are the same answer here.
      final DocumentSnapshot<Map<String, dynamic>> parent;
      try {
        parent = await _posts
            .doc(postId)
            .collection('comments')
            .doc(parentId)
            .get();
      } on FirebaseException catch (e) {
        if (e.code == 'permission-denied') throw const CommentGone();
        rethrow;
      }
      if (!parent.exists) throw const CommentGone();
      parentAuthor = parent.data()?['authorUid'] as String?;
    }
    final commentRef = _posts.doc(postId).collection('comments').doc();
    final batch = db.batch();
    batch.set(commentRef, {
      'authorUid': uid,
      'author': author.toMap(),
      'text': t,
      'audience': audience,
      'createdAt': FieldValue.serverTimestamp(),
      'parentId': ?parentId,
    });
    batch.update(_posts.doc(postId), {'commentCount': FieldValue.increment(1)});
    if (parentId == null) {
      notifier.add(
        batch,
        recipientUid: postAuthor,
        type: NotificationType.comment,
        actorHandle: author.username,
        postId: postId,
        commentId: commentRef.id,
      );
    } else {
      // Only to a friend. The post's audience is its AUTHOR's friends, so
      // the comment being answered may be by somebody who is no friend of
      // mine — and a notice to a non-friend is refused, which took the
      // whole batch, reply included, down with it.
      if (parentAuthor != null &&
          parentAuthor != uid &&
          (await _audience()).contains(parentAuthor)) {
        notifier.add(
          batch,
          recipientUid: parentAuthor,
          type: NotificationType.reply,
          actorHandle: author.username,
          postId: postId,
          commentId: commentRef.id,
        );
      }
      if (postAuthor != parentAuthor) {
        notifier.add(
          batch,
          recipientUid: postAuthor,
          type: NotificationType.comment,
          actorHandle: author.username,
          postId: postId,
          commentId: commentRef.id,
        );
      }
    }
    await batch.commit();
  }

  /// Delete one of the user's own comments, and the replies under it. See
  /// [deleteCommentThread].
  Future<void> deleteComment(String postId, String commentId) =>
      deleteCommentThread(db, uid, postId, commentId);

  /// Upload a photo to the user's own posts space and return both its download
  /// [url] and its Storage [storagePath], to wrap in a [PostPhoto] for a
  /// `create*` call. The path is retained on the post so [deletePost] can later
  /// remove the binary. Keyed by a fresh id so each attachment gets its own file.
  Future<({String url, String storagePath})> uploadPostPhoto(File file) async {
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final path = 'users/$uid/posts/$id.jpg';
    final ref = FirebaseStorage.instance.ref(path);
    await ref.putFile(file, SettableMetadata(contentType: 'image/jpeg'));
    final url = await ref.getDownloadURL();
    return (url: url, storagePath: path);
  }

  /// Copy an existing owner-only Storage object (a gallery original at
  /// [sourceStoragePath]) into the friends-readable posts space, returning the
  /// new copy's {url, storagePath}. Download the bytes then re-upload via
  /// [uploadPostPhoto] — the private original is never referenced by the post.
  /// This is how a milestone share reuses prior in-app captures (the band pool)
  /// without exposing the gallery path (the same copy-first pattern as the
  /// day-detail session share).
  Future<({String url, String storagePath})> copyToPostsSpace(
    String sourceStoragePath,
  ) async {
    final bytes = await photoBytes(sourceStoragePath);
    final dir = Directory.systemTemp.createTempSync('sondr_postcopy');
    final file = File('${dir.path}/copy.jpg')..writeAsBytesSync(bytes);
    return uploadPostPhoto(file);
  }

  /// The bytes of an owner-only Storage object — a gallery original — for
  /// a share that both copies it to the posts space and draws it into the
  /// cover, so it is fetched once.
  Future<Uint8List> photoBytes(String sourceStoragePath) async {
    final bytes = await FirebaseStorage.instance
        .ref(sourceStoragePath)
        .getData(10 * 1024 * 1024);
    if (bytes == null) throw StateError('no photo bytes at $sourceStoragePath');
    return bytes;
  }

  /// Delete a post: everything under it, then its posts-space photo
  /// binaries (best-effort — a missing object is fine), then the document.
  /// Touches **only** the post's own copies under the author's posts space;
  /// never the private gallery originals (`users/{uid}/photos`) or any logged
  /// time. Author-only is enforced at the rules layer.
  ///
  /// THE DOCUMENT IS LAST, and that is the whole of the ordering. Every
  /// rule that lets the author reach inside the post — its likes, its
  /// comments, each liker's mirror — is proved by a `get()` on the post
  /// itself, so while it stands an interrupted run can be run again and
  /// finish what it started. Delete it first and its subcollections are
  /// unreachable by anyone, for good.
  Future<void> deletePost(Post post) async {
    await deletePostContents(db, post.id);
    final binaries = [
      for (final photo in post.photos) photo.storagePath,
      // The cover and the thumbnail went up beside the photos and come
      // down with them.
      if (post is MilestonePost) ?post.coverStoragePath,
      if (post is MilestonePost) ?post.thumbStoragePath,
    ];
    for (final path in binaries) {
      if (path.isEmpty) continue;
      try {
        await FirebaseStorage.instance.ref(path).delete();
      } on FirebaseException catch (e) {
        if (e.code != 'object-not-found') rethrow;
      }
    }
    await _posts.doc(post.id).delete();
  }

  /// [segments] and [unit] are the story: the band's effort, session by
  /// session. [cover] is the cover drawn at share time and [thumb] the
  /// collage alone, small, both uploaded like photos. All additive: a post
  /// without them is an old one and still reads.
  Future<String> createMilestonePost({
    required String taskName,
    required int milestoneHours,
    required int totalHours,
    String? caption,
    List<PostPhoto> photos = const [],
    List<PostSegment> segments = const [],
    SegmentUnit? unit,
    ({String url, String storagePath})? cover,
    ({String url, String storagePath})? thumb,
  }) => _create(
    'milestone',
    {
      'taskName': taskName,
      'milestoneHours': milestoneHours,
      'totalHours': totalHours,
      if (segments.isNotEmpty && unit != null) ...{
        'sessions': [for (final s in segments) s.toMap()],
        'unit': unit.name,
      },
      if (cover != null) ...{
        'coverUrl': cover.url,
        'coverStoragePath': cover.storagePath,
      },
      if (thumb != null) ...{
        'thumbUrl': thumb.url,
        'thumbStoragePath': thumb.storagePath,
      },
    },
    caption: caption,
    photos: photos,
  );

  /// [bandSeconds]: the task's seconds into its band after this session,
  /// for the card's ring.
  Future<String> createSessionPost({
    required String taskName,
    required int sessionSeconds,
    String? caption,
    List<PostPhoto> photos = const [],
    int? bandSeconds,
  }) => _create(
    'session',
    {
      'taskName': taskName,
      'sessionSeconds': sessionSeconds,
      'bandSeconds': ?bandSeconds,
    },
    caption: caption,
    photos: photos,
  );
}

/// Everything that lives under a post, taken down before the post is:
/// every like, the mirror each liker keeps of it in their own space, and
/// every comment and reply.
///
/// Called by the author — deleting their post — and by the account
/// cascade, which is the author too. The post document itself is NOT
/// deleted here: it is what the rules for all of this are proved
/// against, so it has to outlive its own contents and go last.
///
/// EVERY READ HAPPENS FIRST, then the writes. Each batch carries its own
/// documents AND the counter they are counted by, so an interrupted
/// delete leaves a post whose counts still match what is under it —
/// never a post claiming a like with no like left to show. A batch that
/// fails lands nothing, so running again reads what remains and carries
/// on; a batch that landed has already taken its share off the counter,
/// and the documents behind it are gone, so nothing is counted off
/// twice.
///
/// A counter is only touched where the post has one: `increment` on a
/// field that was never there would write a negative count onto a post
/// from before counters existed.
Future<void> deletePostContents(
  FirebaseFirestore db,
  String postId, {
  int batchLimit = 450,
}) async {
  final postRef = db.collection('posts').doc(postId);

  // The reads.
  final post = await postRef.get();
  if (!post.exists) return;
  final fields = post.data() ?? const <String, dynamic>{};
  final countsLikes = fields.containsKey('likeCount');
  final countsComments = fields.containsKey('commentCount');
  final likes = (await postRef.collection('likes').get()).docs;
  final comments = (await postRef.collection('comments').get()).docs;

  // The writes. A like is two documents — the copy under the post and
  // the liker's own mirror of it — so a batch holds half as many of
  // them, and one counter write for the lot.
  final likesPerBatch = (batchLimit - 1) ~/ 2;
  for (var i = 0; i < likes.length; i += likesPerBatch) {
    final page = likes.skip(i).take(likesPerBatch).toList();
    final batch = db.batch();
    for (final like in page) {
      batch.delete(like.reference);
      batch.delete(db.collection('users').doc(like.id).collection('likes').doc(postId));
    }
    if (countsLikes) {
      batch.update(postRef, {'likeCount': FieldValue.increment(-page.length)});
    }
    await batch.commit();
  }

  // Replies live in the same collection as the comments they answer, so
  // one sweep takes both.
  final commentsPerBatch = batchLimit - 1;
  for (var i = 0; i < comments.length; i += commentsPerBatch) {
    final page = comments.skip(i).take(commentsPerBatch).toList();
    final batch = db.batch();
    for (final comment in page) {
      batch.delete(comment.reference);
    }
    if (countsComments) {
      batch.update(postRef, {'commentCount': FieldValue.increment(-page.length)});
    }
    await batch.commit();
  }
}

/// Delete a comment and the replies under it, as [uid]: the comment's
/// writer, or the post's author.
///
/// ONE COMMENT PER WRITE. Someone who is not the post's author may move
/// its commentCount by one at a time only, so each reply goes in a batch
/// of its own with its own −1, and the comment goes last with its own.
/// Last because the rules let a comment's writer take down the replies
/// under it by reading that comment, so it has to still be there.
///
/// Every batch is a document and the −1 that counted it, so an
/// interruption leaves a count that still matches what is under the post.
/// Running it again reads what is left and carries on; a reply already
/// gone is not found again, so nothing is counted off twice. A comment
/// already gone means the last batch landed: nothing to do.
///
/// The replies are looked up the way the rules can prove: the post's
/// author lists everything under their post; anyone else lists only the
/// replies that reach them. A reply whose writer narrowed it away from
/// them is not theirs to see, so it stays, still counted.
Future<void> deleteCommentThread(
  FirebaseFirestore db,
  String uid,
  String postId,
  String commentId,
) async {
  final postRef = db.collection('posts').doc(postId);
  final comments = postRef.collection('comments');

  // The reads.
  final post = await postRef.get();
  if (!post.exists) return;
  final fields = post.data() ?? const <String, dynamic>{};
  final counts = fields.containsKey('commentCount');
  // Gone already: the last batch landed. To anyone but the post's author
  // the rules answer a read of a missing comment with a refusal rather
  // than "not there" (their rule reads the document), so that is the same
  // answer. Nothing has been written yet, so stopping here is safe.
  final DocumentSnapshot<Map<String, dynamic>> comment;
  try {
    comment = await comments.doc(commentId).get();
  } on FirebaseException catch (e) {
    if (e.code == 'permission-denied') return;
    rethrow;
  }
  if (!comment.exists) return;
  var replies = comments.where('parentId', isEqualTo: commentId);
  if (fields['authorUid'] != uid) {
    replies = replies.where('audience', arrayContains: uid);
  }
  final found = (await replies.get()).docs;

  // The writes, one comment each.
  Future<void> take(DocumentReference<Map<String, dynamic>> ref) async {
    final batch = db.batch();
    batch.delete(ref);
    if (counts) {
      batch.update(postRef, {'commentCount': FieldValue.increment(-1)});
    }
    await batch.commit();
  }

  for (final r in found) {
    await take(r.reference);
  }
  await take(comment.reference);
}

/// One like on a post: who, and when. The name comes from their public
/// profile, looked up by the sheet.
class PostLike {
  const PostLike({required this.uid, required this.at});

  final String uid;

  /// Null only between the local write and the server stamp landing.
  final DateTime? at;
}

/// Null on the local/offline backend or before a uid exists.
final postsRepositoryProvider = Provider<PostsRepository?>((ref) {
  final uid = ref.watch(currentUidProvider);
  if (!ref.watch(firebaseReadyProvider) || uid == null) return null;
  return PostsRepository(db: FirebaseFirestore.instance, uid: uid);
});

/// Everything in [posts] that is finished. A post is written once, complete,
/// so none is pending now; a build from before wrote one at the moment of
/// Share and finished it later, and one it never finished is still there,
/// marked. Nobody is shown it — its own job finishes it on the next launch.
List<Post> withoutPending(List<Post> posts) => [for (final p in posts) if (!p.pending) p];

/// Everything in [items] whose author is not in [blockedUids].
///
/// Pure, so the filter — and above all its FAIL-OPEN behaviour — can be
/// tested without Firestore. An empty [blockedUids] must return everything:
/// the set is empty while the blocks stream loads and whenever it errors,
/// and a blank feed would be far worse than a visible blocked post.
List<T> withoutBlockedAuthors<T>(
  Iterable<T> items,
  Set<String> blockedUids,
  String Function(T) authorOf,
) =>
    blockedUids.isEmpty
        ? items.toList()
        : [
            for (final item in items)
              if (!blockedUids.contains(authorOf(item))) item,
          ];

/// Everything in [items] by [myUid] or by someone in [friendUids].
///
/// A post's audience is frozen when it is written, and unfriending takes
/// the other person out of MY posts only — I stay in theirs. So their old
/// day cards and milestones keep arriving; this keeps them off my screen,
/// and lets them back the moment we are friends again. Null [friendUids]
/// (not known yet, or unreadable) filters nothing: fails open, like
/// [withoutBlockedAuthors].
List<T> fromMeAndFriends<T>(
  Iterable<T> items,
  String? myUid,
  Set<String>? friendUids,
  String Function(T) authorOf,
) =>
    friendUids == null
        ? items.toList()
        : [
            for (final item in items)
              if (authorOf(item) == myUid || friendUids.contains(authorOf(item))) item,
          ];

/// Where the feed's week starts: [kFeedWindow] before it was last asked.
/// Asked again on the way back into the app and every [kFeedRefresh]
/// while it is open — a listener never drops a post as it ages, so the
/// feed hides anything past the week as it draws, and the query itself
/// is re-made only on the hour (see [feedQueryCutoffProvider]).
class FeedCutoff extends Notifier<DateTime> {
  Timer? _timer;
  AppLifecycleListener? _lifecycle;

  @override
  DateTime build() {
    _timer = Timer.periodic(kFeedRefresh, (_) => refresh());
    try {
      _lifecycle = AppLifecycleListener(onResume: refresh);
    } catch (_) {
      // No binding (a plain unit test): the timer alone.
    }
    ref.onDispose(() {
      _timer?.cancel();
      _lifecycle?.dispose();
    });
    return _cutoff();
  }

  DateTime _cutoff() => ref.read(feedNowProvider)().subtract(kFeedWindow);

  void refresh() => state = _cutoff();
}

final feedCutoffProvider = NotifierProvider<FeedCutoff, DateTime>(FeedCutoff.new);

/// [cutoff] on the hour before it. What the week's query asks from.
DateTime feedQueryCutoff(DateTime cutoff) =>
    DateTime(cutoff.year, cutoff.month, cutoff.day, cutoff.hour);

/// Where the week's QUERY starts: the cutoff, on the hour. A new cutoff is
/// a new query, and a new query reads every post of the week again — at
/// every [kFeedRefresh] that would be the whole week twelve times an
/// hour. On the hour, the listener stands for the hour and only what
/// changes is read; the up-to-an-hour more it brings is hidden by
/// [feedItems], which cuts at the exact moment.
final feedQueryCutoffProvider = Provider<DateTime>(
  (ref) => feedQueryCutoff(ref.watch(feedCutoffProvider)),
);

/// How many milestones the feed reads: a page more each time it is
/// scrolled to the end.
class MilestoneLimit extends Notifier<int> {
  @override
  int build() => kMilestonePageSize;

  void more() => state = state + kMilestonePageSize;
}

final milestoneLimitProvider =
    NotifierProvider<MilestoneLimit, int>(MilestoneLimit.new);

final _recentStreamProvider = StreamProvider<List<Post>>((ref) {
  final repo = ref.watch(postsRepositoryProvider);
  if (repo == null) return Stream.value(const <Post>[]);
  return repo.watchSince(ref.watch(feedQueryCutoffProvider));
});

final _milestonesStreamProvider = StreamProvider<List<Post>>((ref) {
  final repo = ref.watch(postsRepositoryProvider);
  if (repo == null) return Stream.value(const <Post>[]);
  return repo.watchMilestones(ref.watch(milestoneLimitProvider));
});

/// Whether scrolling on could bring older milestones: the last page read
/// came back full.
final moreMilestonesProvider = Provider<bool>((ref) {
  final got = ref.watch(_milestonesStreamProvider).value;
  return got != null && got.length >= ref.watch(milestoneLimitProvider);
});

/// The raw friends-only feed: the last week's posts and the milestones,
/// merged, newest first (empty on the local backend).
///
/// Private: everything reads [feedProvider], which is this with blocked
/// authors removed. Kept separate so changing the blocked set re-filters
/// without tearing down and re-establishing the Firestore subscriptions.
/// Loading until both have answered once; a page of milestones being read
/// keeps what is already shown.
final _feedStreamProvider = Provider<AsyncValue<List<Post>>>((ref) {
  final recent = ref.watch(_recentStreamProvider);
  final milestones = ref.watch(_milestonesStreamProvider);
  if (recent.hasError) return AsyncValue.error(recent.error!, recent.stackTrace!);
  if (milestones.hasError) {
    return AsyncValue.error(milestones.error!, milestones.stackTrace!);
  }
  final r = recent.value;
  final m = milestones.value;
  if (r == null || m == null) return const AsyncValue.loading();
  return AsyncValue.data(mergeFeedPosts(r, m, now: ref.read(feedNowProvider)()));
});

/// The feed: my posts and my current friends' — not an ex-friend's, whose
/// old posts still reach me — with blocked authors and hidden posts
/// removed.
///
/// `audience` is frozen at post time, so unfriending someone — which is what
/// blocking does — cannot retroactively remove you from posts that already
/// exist. They keep arriving; this drops them on the way to the screen.
///
/// Still an `AsyncValue`, so `.when`/`.isLoading` at the call sites are
/// unchanged. Fails open: see [blockedUidsProvider]. Your own posts are
/// never touched — your uid cannot be in your own blocked set.
final feedProvider = Provider<AsyncValue<List<Post>>>((ref) {
  final blocked = ref.watch(blockedUidsProvider);
  final hidden = ref.watch(hiddenKeysProvider);
  final me = ref.watch(currentUidProvider);
  final friends = ref.watch(currentFriendUidsProvider);
  return ref.watch(_feedStreamProvider).whenData(
        (posts) => withoutHidden(
          withoutBlockedAuthors(
            fromMeAndFriends(posts, me, friends, (p) => p.authorUid),
            blocked,
            (p) => p.authorUid,
          ),
          hidden,
          (p) => hiddenKey(ReportTarget.post, p.id),
        ),
      );
});

/// The set of post ids the current user has liked (empty on the local backend).
final myLikedPostsProvider = StreamProvider<Set<String>>((ref) {
  final repo = ref.watch(postsRepositoryProvider);
  if (repo == null) return Stream.value(const <String>{});
  return repo.watchMyLikes();
});

/// A post's raw comments, oldest first (empty on the local backend).
/// Private — read [postCommentsProvider].
final _postCommentsStreamProvider =
    StreamProvider.family<List<Comment>, String>((ref, postId) {
  final repo = ref.watch(postsRepositoryProvider);
  if (repo == null) return Stream.value(const <Comment>[]);
  return repo.watchComments(postId);
});

/// A post's comments with blocked authors removed.
///
/// A blocked person can still comment on a mutual friend's post — the block
/// stops the two of you being friends, not their presence in someone else's
/// thread. This keeps them out of your view of it.
final postCommentsProvider =
    Provider.family<AsyncValue<List<Comment>>, String>((ref, postId) {
  final blocked = ref.watch(blockedUidsProvider);
  final hidden = ref.watch(hiddenKeysProvider);
  return ref.watch(_postCommentsStreamProvider(postId)).whenData(
        (list) => withoutHidden(
          withoutBlockedAuthors(list, blocked, (c) => c.authorUid),
          hidden,
          (c) => hiddenKey(ReportTarget.comment, '$postId/${c.id}'),
        ),
      );
});

/// How many of someone's posts a profile reads. Past this the count reads
/// "100+" — the figure stops being interesting long before the page does.
const int kProfilePostsLimit = 100;

/// Someone's posts, as their profile shows them: what I am allowed to see,
/// newest first, read local-first so a profile opened twice paints from the
/// cache. Empty rather than throwing when there is nothing to show.
final profilePostsProvider =
    FutureProvider.autoDispose.family<List<Post>, String>((ref, authorUid) async {
  final repo = ref.watch(postsRepositoryProvider);
  if (repo == null) return const [];
  final hidden = ref.watch(hiddenKeysProvider);
  ref.keepAlive();
  try {
    final posts = await localFirst<List<Post>>(
      ref,
      read: (source) => repo.postsByAuthor(authorUid, source: source),
      isEmpty: (list) => list.isEmpty,
      same: (a, b) => sameIds([for (final p in a) p.id], [for (final p in b) p.id]),
    );
    return withoutHidden(
      posts,
      hidden,
      (p) => hiddenKey(ReportTarget.post, p.id),
    );
  } on FirebaseException catch (e) {
    debugPrint('SONDR profile posts error: ${e.code}');
    return const [];
  }
});

/// The count beside a heading: the list's length, or "100+" at the cap.
String profileCountLabel(int n) => n >= kProfilePostsLimit ? '$n+' : '$n';
