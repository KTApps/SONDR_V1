import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/friends/audience_widen.dart';

/// Letting a new friend into what was posted before they were one.
void main() {
  const me = 'me';
  late _Audiences store;
  late Set<String> blocked;
  late Set<String> former;

  AudienceWidener widener() => AudienceWidener(
    uid: me,
    audiences: store,
    blocked: () async => blocked,
    former: () async => former,
  );

  setUp(() {
    blocked = {};
    former = {};
    store = _Audiences(
      posts: {
        'posts/p1': [me, 'old'],
        'posts/p2': [me, 'old', 'new'],
      },
      comments: {
        'posts/p1/comments/c1': ('posts/p1', [me, 'old']),
        // My comment on somebody else's post — follows THAT post.
        'posts/x9/comments/c2': ('posts/x9', [me, 'other']),
      },
      others: {'posts/x9': [me, 'other']},
    );
  });

  test('a new friend is added to every post that lacks them', () async {
    await widener().widenFor({'new'});
    expect(store.posts['posts/p1'], [me, 'old', 'new']);
    expect(store.posts['posts/p2'], [me, 'old', 'new'], reason: 'already in');
    expect(store.postBatches, 1);
  });

  test('my comments follow their posts, exactly', () async {
    await widener().widenFor({'new'});
    expect(store.comments['posts/p1/comments/c1']!.$2, [me, 'old', 'new']);
    // The other person's post did not change, so neither does my comment on it.
    expect(store.comments['posts/x9/comments/c2']!.$2, [me, 'other']);
  });

  test('running it again changes nothing', () async {
    await widener().widenFor({'new'});
    final after = store.snapshot();
    final batches = store.postBatches + store.commentBatches;
    await widener().widenFor({'new'});
    expect(store.snapshot(), after);
    expect(store.postBatches + store.commentBatches, batches);
  });

  test('the launch reconcile fixes drift for everyone at once', () async {
    await widener().widenFor({'old', 'new', 'newer'});
    expect(store.posts['posts/p1'], [me, 'old', 'new', 'newer']);
    expect(store.posts['posts/p2'], [me, 'old', 'new', 'newer']);
    // The rules let an audience grow by one accepted friend per write.
    expect(store.widestAdd, 1);
  });

  test('someone I have blocked is never let in', () async {
    blocked = {'new'};
    await widener().widenFor({'new'});
    expect(store.posts['posts/p1'], [me, 'old']);
    expect(store.postBatches, 0);
  });

  test('myself and nobody are not additions', () async {
    await widener().widenFor({me, ''});
    expect(store.postBatches, 0);
  });

  test('large sets are batched under the limit', () async {
    store = _Audiences(
      posts: {for (var i = 0; i < 1000; i++) 'posts/p$i': [me]},
      comments: const {},
      others: const {},
    );
    await widener().widenFor({'new'});
    expect(store.postBatches, 3);
    expect(store.largestBatch, lessThanOrEqualTo(AudienceWidener.batchLimit));
  });

  /// From the audit of build 117 (#21): "comments follow their post" went
  /// out as ONE batch, each comment made the rules read its post, and a
  /// write may read 20 — so 21 comments were refused whole on every launch,
  /// and one post that could not be read ended the run before any write.
  group('comments follow their posts, whatever happens to one of them', () {
    /// [n] comments of mine, each under its own post by somebody else, each
    /// post having since let 'late' in.
    _Audiences many(int n) => _Audiences(
      posts: const {},
      comments: {
        for (var i = 0; i < n; i++) 'posts/x$i/comments/c': ('posts/x$i', [me, 'a']),
      },
      others: {for (var i = 0; i < n; i++) 'posts/x$i': [me, 'a', 'late']},
    );

    test('19 to a write — the rules read one post per comment, 20 at most',
        () async {
      store = many(45);
      expect(await widener().widen({'new'}), isTrue);
      expect(AudienceWidener.commentBatchLimit, 19);
      expect(store.commentBatchSizes, [19, 19, 7]);
      for (var i = 0; i < 45; i++) {
        expect(store.comments['posts/x$i/comments/c']!.$2, [me, 'a', 'late']);
      }
    });

    test('a post I can no longer read is skipped, and the rest go through',
        () async {
      store = many(5)..unreadable.add('posts/x1');
      expect(await widener().widen({'new'}), isTrue,
          reason: 'refused today is refused tomorrow: nothing to retry');
      expect(store.comments['posts/x1/comments/c']!.$2, [me, 'a']);
      for (final i in [0, 2, 3, 4]) {
        expect(store.comments['posts/x$i/comments/c']!.$2, [me, 'a', 'late']);
      }
    });

    test('a post that is gone leaves its comment alone', () async {
      store = many(3)..gone.add('posts/x0');
      expect(await widener().widen({'new'}), isTrue);
      expect(store.comments['posts/x0/comments/c']!.$2, [me, 'a']);
      expect(store.comments['posts/x2/comments/c']!.$2, [me, 'a', 'late']);
    });

    test('one refused comment costs that one, not its batch nor the next',
        () async {
      store = many(45)..refusedComments.add('posts/x3/comments/c');
      expect(await widener().widen({'new'}), isFalse,
          reason: 'refused is not done: the next launch comes back for it');
      expect(store.comments['posts/x3/comments/c']!.$2, [me, 'a']);
      for (var i = 0; i < 45; i++) {
        if (i == 3) continue;
        expect(store.comments['posts/x$i/comments/c']!.$2, [me, 'a', 'late'],
            reason: 'comment $i');
      }
    });

    test('a batch the network dropped: the others still go, and it is not done',
        () async {
      store = many(45)..droppedCommentBatches.add(1);
      expect(await widener().widen({'new'}), isFalse,
          reason: 'the reconcile must come back for it');
      expect(store.comments['posts/x0/comments/c']!.$2, [me, 'a', 'late']);
      expect(store.comments['posts/x44/comments/c']!.$2, [me, 'a', 'late'],
          reason: 'the batch after the dropped one');
    });

    test('a post read the network dropped is not done either', () async {
      store = many(3)..droppedReads.add('posts/x1');
      expect(await widener().widen({'new'}), isFalse);
      expect(store.comments['posts/x2/comments/c']!.$2, [me, 'a', 'late']);
    });

    test('one refused post costs that one', () async {
      store = _Audiences(
        posts: {for (var i = 0; i < 6; i++) 'posts/p$i': [me]},
        comments: const {},
        others: const {},
      )..refusedPosts.add('posts/p2');
      expect(await widener().widen({'new'}), isFalse,
          reason: 'refused is not done');
      expect(store.posts['posts/p2'], [me]);
      for (final i in [0, 1, 3, 4, 5]) {
        expect(store.posts['posts/p$i'], [me, 'new']);
      }
    });

    // Audit before build 122: after three refusals in a row the rest of
    // the chunk was never tried, and the run still answered "done" — so
    // the reconcile saved the friend list and never came back.
    test('three refusals in a row stop the chunk, and that is not "done"',
        () async {
      store = _Audiences(
        posts: {for (var i = 0; i < 8; i++) 'posts/p$i': [me]},
        comments: const {},
        others: const {},
      )..refusedPosts.addAll(['posts/p0', 'posts/p1', 'posts/p2']);
      expect(await widener().widen({'new'}), isFalse);
      expect(store.posts['posts/p7'], [me], reason: 'never tried');

      // Next launch the refusals have passed: everything goes through.
      store.refusedPosts.clear();
      expect(await widener().widen({'new'}), isTrue);
      for (var i = 0; i < 8; i++) {
        expect(store.posts['posts/p$i'], [me, 'new']);
      }
    });

    test('a document that has gone is nothing to come back for', () async {
      store = many(4)..missingComments.add('posts/x2/comments/c');
      expect(await widener().widen({'new'}), isTrue);
      expect(store.comments['posts/x0/comments/c']!.$2, [me, 'a', 'late']);
      expect(store.comments['posts/x3/comments/c']!.$2, [me, 'a', 'late']);
    });

    test('a comment never follows its post back to somebody I blocked or lost',
        () async {
      // A mutual friend's post still reaches both of them.
      store = _Audiences(
        posts: const {},
        comments: {
          'posts/x/comments/c1': ('posts/x', [me, 'a']),
          'posts/y/comments/c2': ('posts/y', [me, 'a']),
          'posts/z/comments/c3': ('posts/z', [me, 'a']),
        },
        others: {
          'posts/x': [me, 'a', 'ex'],
          'posts/y': [me, 'a', 'blockedOne'],
          'posts/z': [me, 'a', 'late'],
        },
      );
      former = {'ex'};
      blocked = {'blockedOne'};
      expect(await widener().widen({'new'}), isTrue);
      expect(store.comments['posts/x/comments/c1']!.$2, [me, 'a']);
      expect(store.comments['posts/y/comments/c2']!.$2, [me, 'a']);
      expect(store.comments['posts/z/comments/c3']!.$2, [me, 'a', 'late']);
    });
  });
}

FirebaseException _denied() =>
    FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
FirebaseException _dropped() =>
    FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

class _Audiences implements WidenableAudiences {
  _Audiences({
    required this.posts,
    required Map<String, (String, List<String>)> comments,
    required this.others,
  }) : comments = {for (final e in comments.entries) e.key: (e.value.$1, [...e.value.$2])};

  final Map<String, List<String>> posts;
  final Map<String, (String postPath, List<String> audience)> comments;

  /// Posts that are not mine, by path.
  final Map<String, List<String>> others;

  /// Posts that answer permission-denied, that do not exist, and whose read
  /// the network drops.
  final Set<String> unreadable = {};
  final Set<String> gone = {};
  final Set<String> droppedReads = {};

  /// Documents the rules refuse a write to — and with them, as the rules
  /// do, the whole batch they are in.
  final Set<String> refusedComments = {};
  final Set<String> refusedPosts = {};

  /// Comments deleted since they were listed: the write answers not-found.
  final Set<String> missingComments = {};

  /// Comment batches (by order of arrival, from 0) the network drops.
  final Set<int> droppedCommentBatches = {};
  final List<int> commentBatchSizes = [];

  int postBatches = 0;
  int commentBatches = 0;
  int largestBatch = 0;
  int widestAdd = 0;

  Map<String, Object> snapshot() => {
    'posts': {for (final e in posts.entries) e.key: [...e.value]},
    'comments': {for (final e in comments.entries) e.key: [...e.value.$2]},
  };

  @override
  Future<List<OwnPost>> myPosts() async => [
    for (final e in posts.entries) OwnPost(path: e.key, audience: [...e.value]),
  ];

  @override
  Future<List<OwnComment>> myComments() async => [
    for (final e in comments.entries)
      OwnComment(path: e.key, postPath: e.value.$1, audience: [...e.value.$2]),
  ];

  @override
  Future<List<String>?> audienceOf(String postPath) async {
    if (unreadable.contains(postPath)) throw _denied();
    if (droppedReads.contains(postPath)) throw _dropped();
    if (gone.contains(postPath)) return null;
    return [...?(posts[postPath] ?? others[postPath])];
  }

  @override
  Future<void> addToPosts(List<(String, List<String>)> updates) async {
    if (updates.any((u) => refusedPosts.contains(u.$1))) throw _denied();
    postBatches++;
    if (updates.length > largestBatch) largestBatch = updates.length;
    for (final (path, add) in updates) {
      if (add.length > widestAdd) widestAdd = add.length;
      final a = posts[path]!;
      for (final u in add) {
        if (!a.contains(u)) a.add(u);
      }
    }
  }

  @override
  Future<void> setComments(List<(String, List<String>)> updates) async {
    if (updates.any((u) => refusedComments.contains(u.$1))) throw _denied();
    if (updates.any((u) => missingComments.contains(u.$1))) {
      throw FirebaseException(plugin: 'cloud_firestore', code: 'not-found');
    }
    final nth = commentBatchSizes.length;
    commentBatchSizes.add(updates.length);
    if (droppedCommentBatches.contains(nth)) throw _dropped();
    commentBatches++;
    for (final (path, audience) in updates) {
      comments[path] = (comments[path]!.$1, [...audience]);
    }
  }
}
