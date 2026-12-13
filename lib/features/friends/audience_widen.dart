import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_foundation/shared_preferences_foundation.dart';

import '../timer/session_store.dart' show kSessionAppGroup;
import 'content_prune.dart';
import 'friends_repository.dart';

/// Letting a new friend into what was posted before they were one.
///
/// A post's audience is frozen when it is shared, and until now it only
/// ever narrowed (a block, an unfriend — see content_prune.dart). So a
/// friend accepted today saw nothing from yesterday. This is the other
/// direction: for each of MY posts, add whoever is missing; then set each
/// of MY comments' audience to its post's, which is the one widening the
/// rules allow a comment. Posts first, comments second — a comment may
/// only follow a post that has already let the person in.
///
/// Idempotent: arrayUnion adds nothing twice, and a comment already equal
/// to its post is skipped. Batched under Firestore's limit, and under the
/// rules' own (see [commentBatchLimit]). Never adds anyone this user has
/// blocked. One post that cannot be read, or one write that is refused,
/// costs that one and nothing after it.
class AudienceWidener {
  AudienceWidener({
    required this.uid,
    required this.audiences,
    required this.blocked,
    this.former,
  });

  final String uid;
  final WidenableAudiences audiences;

  /// Whom this user has blocked — never let back in by this path.
  final Future<Set<String>> Function() blocked;

  /// Whom this user was friends with and no longer is. A post never takes
  /// them back (only current friends are added), but a comment follows its
  /// post EXACTLY, and the post may be a mutual friend's that still reaches
  /// them — so a comment that would bring one of them back stays as it is.
  final Future<Set<String>> Function()? former;

  static const int batchLimit = 450;

  /// Comments go 19 to a write. Setting a comment to its post's audience
  /// makes the rules read that post, and one write may read 20 documents
  /// at most: 21 comments under 21 posts in one batch were refused whole,
  /// on every launch, for anyone who comments much.
  static const int commentBatchLimit = 19;

  /// Let [others] into everything of mine. The acceptor calls this for
  /// the person they accepted; the reconcile calls it with the friends it
  /// has seen arrive.
  Future<void> widenFor(Set<String> others) async {
    await widen(others);
  }

  /// The same, answering whether it is DONE: false when something that may
  /// work next time did not go through (a read that failed, a write the
  /// network dropped). A post that can no longer be read and a write the
  /// rules refuse are not that — they will be refused next time too — so
  /// they are skipped and the run still counts.
  Future<bool> widen(Set<String> others) async {
    try {
      return await _widen(others);
    } catch (e) {
      // Nothing on screen depends on it; the reconcile retries.
      debugPrint('SONDR audience widen error: ${e.runtimeType}');
      return false;
    }
  }

  Future<bool> _widen(Set<String> others) async {
    final blocks = await blocked();
    final people = {
      for (final o in others)
        if (o.isNotEmpty && o != uid && !blocks.contains(o)) o,
    };
    if (people.isEmpty) return true;
    var done = true;

    // Posts: add whoever is missing from each — one person at a time. The
    // rules let an author's audience grow by exactly one accepted friend
    // per write, so each person goes in their own batches. Every write for
    // one person reads the same friendship, so these are not held to 19.
    final posts = await audiences.myPosts();
    for (final o in people) {
      final postUpdates = <(String path, List<String> add)>[
        for (final p in posts)
          if (!p.audience.contains(o)) (p.path, [o]),
      ];
      for (var i = 0; i < postUpdates.length; i += batchLimit) {
        final chunk = postUpdates.skip(i).take(batchLimit).toList();
        if (!await _each(chunk, audiences.addToPosts)) done = false;
      }
    }

    // Comments: each follows its post, exactly.
    final never = {...blocks, ...?await former?.call()};
    final comments = await audiences.myComments();
    final postAudience = <String, List<String>?>{};
    final commentUpdates = <(String path, List<String> audience)>[];
    for (final c in comments) {
      if (!postAudience.containsKey(c.postPath)) {
        try {
          postAudience[c.postPath] = await audiences.audienceOf(c.postPath);
        } catch (e) {
          // A post I can no longer read — its author unfriended me, or
          // took it down. One of those used to end the whole run, for
          // every comment after it, on every launch.
          postAudience[c.postPath] = null;
          if (!_refused(e)) done = false;
        }
      }
      final target = postAudience[c.postPath];
      if (target == null || _sameSet(target, c.audience)) continue;
      if (target.any((u) => never.contains(u) && !c.audience.contains(u))) {
        continue;
      }
      commentUpdates.add((c.path, target));
    }
    for (var i = 0; i < commentUpdates.length; i += commentBatchLimit) {
      final chunk = commentUpdates.skip(i).take(commentBatchLimit).toList();
      if (!await _each(chunk, audiences.setComments)) done = false;
    }
    return done;
  }

  /// Write [chunk]; one failure never ends the run. A chunk the rules
  /// refuse is tried again one document at a time, so the one that cannot
  /// go does not hold back the others. Anything else — the network — is
  /// left for the next run. Answers whether nothing is left to retry.
  Future<bool> _each<T>(
    List<T> chunk,
    Future<void> Function(List<T>) write,
  ) async {
    try {
      await write(chunk);
      return true;
    } catch (e) {
      debugPrint('SONDR audience widen chunk error: ${e.runtimeType}');
      if (!_refused(e)) return false;
    }
    if (chunk.length == 1) return true;
    var done = true;
    var refusedInARow = 0;
    for (final one in chunk) {
      try {
        await write([one]);
        refusedInARow = 0;
      } catch (e) {
        if (!_refused(e)) done = false;
        // Refused again and again is one refusal for all of them (a
        // friendship that has gone): stop paying for more of it.
        if (++refusedInARow >= 3) break;
      }
    }
    return done;
  }

  /// A refusal that will be the same next time: the rules said no, or the
  /// document is gone.
  static bool _refused(Object e) =>
      e is FirebaseException &&
      (e.code == 'permission-denied' || e.code == 'not-found');

  static bool _sameSet(List<String> a, List<String> b) =>
      a.length == b.length && a.toSet().containsAll(b);
}

/// One of my posts, and whom it reaches.
@immutable
class OwnPost {
  const OwnPost({required this.path, required this.audience});
  final String path;
  final List<String> audience;
}

/// One of my comments, whom it reaches, and the post it sits under.
@immutable
class OwnComment {
  const OwnComment({
    required this.path,
    required this.postPath,
    required this.audience,
  });
  final String path;
  final String postPath;
  final List<String> audience;
}

abstract class WidenableAudiences {
  Future<List<OwnPost>> myPosts();
  Future<List<OwnComment>> myComments();

  /// The post's audience as it stands now — null when the post is gone.
  /// Throws when it cannot be read (permission-denied once its author has
  /// taken me out of it).
  Future<List<String>?> audienceOf(String postPath);

  /// arrayUnion each post's additions. Never more than
  /// [AudienceWidener.batchLimit] at once.
  Future<void> addToPosts(List<(String path, List<String> add)> updates);

  /// Set each comment's audience outright.
  Future<void> setComments(List<(String path, List<String> audience)> updates);
}

class FirestoreWidenableAudiences implements WidenableAudiences {
  FirestoreWidenableAudiences({required this.db, required this.uid});

  final FirebaseFirestore db;
  final String uid;

  @override
  Future<List<OwnPost>> myPosts() async {
    // The same query the pruner uses, which the rules can prove.
    final snap = await db
        .collection('posts')
        .where('authorUid', isEqualTo: uid)
        .where('audience', arrayContains: uid)
        .orderBy('createdAt', descending: true)
        .get();
    return [
      for (final d in snap.docs)
        OwnPost(
          path: d.reference.path,
          audience: [for (final u in (d.data()['audience'] as List? ?? const [])) '$u'],
        ),
    ];
  }

  @override
  Future<List<OwnComment>> myComments() async {
    final snap = await db
        .collectionGroup('comments')
        .where('authorUid', isEqualTo: uid)
        .get();
    return [
      for (final d in snap.docs)
        OwnComment(
          path: d.reference.path,
          postPath: d.reference.parent.parent!.path,
          audience: [for (final u in (d.data()['audience'] as List? ?? const [])) '$u'],
        ),
    ];
  }

  @override
  Future<List<String>?> audienceOf(String postPath) async {
    final doc = await db.doc(postPath).get();
    if (!doc.exists) return null;
    return [for (final u in (doc.data()?['audience'] as List? ?? const [])) '$u'];
  }

  @override
  Future<void> addToPosts(List<(String, List<String>)> updates) async {
    if (updates.isEmpty) return;
    final batch = db.batch();
    for (final (path, add) in updates) {
      batch.update(db.doc(path), {'audience': FieldValue.arrayUnion(add)});
    }
    await batch.commit();
  }

  @override
  Future<void> setComments(List<(String, List<String>)> updates) async {
    if (updates.isEmpty) return;
    final batch = db.batch();
    for (final (path, audience) in updates) {
      batch.update(db.doc(path), {'audience': audience});
    }
    await batch.commit();
  }
}

/// The friend list this phone last brought its audiences into line with,
/// per account — and who has left it since.
///
/// The list itself rather than a hash of it: knowing THAT it changed is not
/// enough, the reconcile has to name who arrived (to let in) and who left
/// (to take out). A few hundred short ids at most.
abstract class FriendSetStore {
  /// Null when no reconcile has ever finished for [uid] on this phone.
  Future<Set<String>?> friends(String uid);
  Future<void> saveFriends(String uid, Set<String> friends);

  /// Everyone [uid] was friends with and is not now.
  Future<Set<String>> former(String uid);
  Future<void> saveFormer(String uid, Set<String> former);
}

/// [FriendSetStore] in the App Group container, beside the pending prunes.
/// Keyed by uid, so switching accounts never reads the other one's list.
class PrefsFriendSetStore implements FriendSetStore {
  PrefsFriendSetStore({SharedPreferencesAsync? prefs}) : _given = prefs;

  final SharedPreferencesAsync? _given;

  /// Opened on first use, not when the repository is built: most of what
  /// builds a repository never reconciles.
  late final SharedPreferencesAsync _prefs =
      _given ??
      SharedPreferencesAsync(
        options: SharedPreferencesAsyncFoundationOptions(
          suiteName: kSessionAppGroup,
        ),
      );

  static String friendsKey(String uid) => 'sondr.audienceFriends.$uid';
  static String formerKey(String uid) => 'sondr.formerFriends.$uid';

  @override
  Future<Set<String>?> friends(String uid) async {
    try {
      return (await _prefs.getStringList(friendsKey(uid)))?.toSet();
    } catch (e) {
      // Unreadable is "never ran": one full run, not a skipped one.
      debugPrint('SONDR friend set read error: ${e.runtimeType}');
      return null;
    }
  }

  @override
  Future<void> saveFriends(String uid, Set<String> friends) =>
      _prefs.setStringList(friendsKey(uid), friends.toList()..sort());

  @override
  Future<Set<String>> former(String uid) async {
    try {
      return (await _prefs.getStringList(formerKey(uid)))?.toSet() ?? {};
    } catch (e) {
      debugPrint('SONDR former friends read error: ${e.runtimeType}');
      return {};
    }
  }

  @override
  Future<void> saveFormer(String uid, Set<String> former) =>
      _prefs.setStringList(formerKey(uid), former.toList()..sort());
}

/// Bringing what I have written into line with who my friends are — only
/// when that has changed.
///
/// This used to run on every launch, for everyone: all of my posts, all of
/// my comments and every post those sit under, re-read to find nothing to
/// do. Now the accepted-friends set is compared with the one the last
/// finished run saw, on this phone, which costs no reads at all; the work
/// happens only on a difference — at launch for a change made while the app
/// was closed, and as it happens while the app is open.
///
/// A friend who ARRIVED is let into my posts (see [AudienceWidener]). A
/// friend who LEFT is taken out of my posts and comments — whoever did the
/// unfriending, and the same for a block, which is what closes the hole
/// where the one who unfriends kept reading the other's old posts: only
/// the unfriender's own content was ever pruned.
///
/// The set is saved only for what went through, so a run that failed is a
/// difference again at the next launch.
class AudienceReconciler {
  AudienceReconciler({
    required this.uid,
    required this.store,
    required this.confirmed,
    required this.widener,
    required this.pruner,
  });

  final String uid;
  final FriendSetStore store;

  /// My accepted friends, read from the SERVER — it throws rather than
  /// answer from the cache. An offline launch can show an empty friend
  /// list, and pruning on that would take everybody out of everything the
  /// moment the phone came back online.
  final Future<Set<String>> Function() confirmed;

  final AudienceWidener widener;
  final ContentPruner pruner;

  Future<void> _tail = Future<void>.value();

  /// Compare [seen] — the friend list as the app currently shows it — with
  /// the last finished run, and act on a difference. One at a time, never
  /// throws.
  Future<void> reconcile(Set<String> seen) {
    final run = _tail.then((_) async {
      try {
        await _run(seen);
      } catch (e) {
        debugPrint('SONDR audience reconcile error: ${e.runtimeType}');
      }
    });
    _tail = run;
    return run;
  }

  Future<void> _run(Set<String> seen) async {
    final last = await store.friends(uid);
    if (last != null && setEquals(last, seen)) return;

    final now = {
      for (final u in await confirmed())
        if (u.isNotEmpty && u != uid) u,
    };
    if (last != null && setEquals(last, now)) return;

    final gains = last == null ? now : now.difference(last);
    final losses = last == null ? <String>{} : last.difference(now);

    // Written down before anything is pruned, so the widener can never
    // bring a comment back to somebody this run is busy taking out.
    final former = await store.former(uid);
    final formerNow = {...former, ...losses}..removeAll(now);
    if (!setEquals(former, formerNow)) await store.saveFormer(uid, formerNow);

    // Out before in.
    final stillIn = <String>{};
    if (last == null) {
      // The first run on this phone has no earlier list to name who left,
      // so it asks the posts instead: anybody in one who is not a friend
      // now is somebody who left before this existed.
      await _pruneStrangers(now);
    } else {
      for (final gone in losses) {
        try {
          await pruner.pruneMyContentFor(gone);
        } catch (e) {
          debugPrint('SONDR audience reconcile prune error: ${e.runtimeType}');
          stillIn.add(gone);
        }
      }
    }

    final widened = gains.isEmpty || await widener.widen(gains);
    if (last == null && !widened) return;
    // Whoever could not be taken out is still "a friend" as far as the
    // next comparison goes, and whoever could not be let in is not yet —
    // so each is a difference again next time.
    await store.saveFriends(uid, {
      ...(widened ? now : now.difference(gains)),
      ...stillIn,
    });
  }

  Future<void> _pruneStrangers(Set<String> friends) async {
    final byStranger = <String, List<String>>{};
    for (final p in await widener.audiences.myPosts()) {
      for (final u in p.audience) {
        if (u != uid && !friends.contains(u)) {
          (byStranger[u] ??= []).add(p.path);
        }
      }
    }
    for (final e in byStranger.entries) {
      for (var i = 0; i < e.value.length; i += ContentPruner.batchLimit) {
        await pruner.audiences.removeFrom(
          e.value.skip(i).take(ContentPruner.batchLimit).toList(),
          e.key,
        );
      }
    }
  }
}

/// Run the reconcile against the friend list as it is now seen. Called at
/// launch and whenever that list changes; silent on failure, and nothing on
/// screen depends on it.
final audienceReconcileProvider =
    Provider<Future<void> Function(Set<String> seen)>((ref) {
  final friends = ref.watch(friendsRepositoryProvider);
  if (friends == null) return (_) async {};
  return friends.reconciler.reconcile;
});
