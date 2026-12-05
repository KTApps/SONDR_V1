import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/models/collage.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/photos/work_links.dart';
import 'package:sondr/features/tasks/models/task.dart';

/// The one-time link of older shares to their posts: only where exactly
/// one post could be the one, and that post only one photo's or
/// milestone's; never overwriting; once; and safe to stop half-way.
void main() {
  final t0 = DateTime(2026, 10, 1, 12);
  int us(DateTime d) => d.microsecondsSinceEpoch;

  Photo photo(String id, DateTime taken, {DateTime? shared, String? postId, String task = 'Golf'}) => Photo(
    taskId: task.toLowerCase(),
    taskName: task,
    dayKey: '2026-10-01',
    timestamp: us(taken) + id.hashCode % 1000,
    sessionSeconds: 600,
    photoUrl: 'https://x/$id.jpg',
    storagePath: '',
    sharedAt: shared == null ? null : us(shared),
    postId: postId,
  );

  SessionPost session(String id, DateTime at, {String task = 'Golf'}) => SessionPost(
    id: id,
    authorUid: 'me',
    author: const PostAuthor(username: 'me', displayName: ''),
    createdAt: at,
    caption: null,
    taskName: task,
    sessionSeconds: 600,
  );

  MilestonePost milestonePost(String id, DateTime at, {int hours = 20, String task = 'Golf'}) => MilestonePost(
    id: id,
    authorUid: 'me',
    author: const PostAuthor(username: 'me', displayName: ''),
    createdAt: at,
    caption: null,
    taskName: task,
    milestoneHours: hours,
    totalHours: hours,
    coverUrl: 'https://x/$id/cover.jpg',
    thumbUrl: 'https://x/$id/thumb.jpg',
  );

  // Golf crossed 20h on 1 October.
  final golf = Task(id: 'golf', name: 'Golf', secondsByDay: const {'2026-09-30': 19 * 3600, '2026-10-01': 2 * 3600});

  Collage collage({String? postId, String? coverUrl, int hours = 20}) => Collage(
    taskId: 'golf',
    milestoneHours: hours,
    photoIds: const ['golf_1'],
    edited: false,
    postId: postId,
    coverUrl: coverUrl,
  );

  group('the rule', () {
    test('exactly one: a shared photo and the one post 3 minutes off; a milestone and its one post', () {
      final plan = planLinks(
        photos: [photo('a', t0, shared: t0)],
        collages: [collage(coverUrl: 'c')],
        posts: [session('p1', t0.add(const Duration(minutes: 3))), milestonePost('m1', t0)],
        tasks: [golf],
      );
      expect(plan.photos.single.postId, 'p1');
      expect(plan.photos.single.sharedAt, isNull, reason: 'it has its own shared time');
      expect(plan.milestones.single.postId, 'm1');
      expect(plan.milestones.single.coverUrl, isNull, reason: 'its own cover is kept');
      expect((plan.linked, plan.leftUnlinked, plan.alreadyLinked), (2, 0, 0));
    });

    test('zero: no post within 10 minutes, another task, or a milestone posted before it was reached', () {
      final plan = planLinks(
        photos: [photo('a', t0, shared: t0)],
        collages: [collage(coverUrl: 'c')],
        posts: [
          session('late', t0.add(const Duration(minutes: 11))),
          session('chess', t0, task: 'Chess'),
          milestonePost('early', DateTime(2026, 9, 29)),
        ],
        tasks: [golf],
      );
      expect(plan.photos, isEmpty);
      expect(plan.milestones, isEmpty);
      expect((plan.linked, plan.leftUnlinked, plan.alreadyLinked), (0, 2, 0));
    });

    test('many: two posts could be the one — or one post, two photos — and nothing is linked', () {
      final twoPosts = planLinks(
        photos: [photo('a', t0, shared: t0)],
        collages: [collage(coverUrl: 'c')],
        posts: [
          session('p1', t0.add(const Duration(minutes: 1))),
          session('p2', t0.add(const Duration(minutes: 2))),
          milestonePost('m1', t0),
          milestonePost('m2', t0.add(const Duration(days: 1))),
        ],
        tasks: [golf],
      );
      expect(twoPosts.linked, 0);
      expect(twoPosts.leftUnlinked, 2);

      final twoPhotos = planLinks(
        photos: [photo('a', t0, shared: t0), photo('b', t0, shared: t0.add(const Duration(minutes: 1)))],
        collages: const [],
        posts: [session('p1', t0.add(const Duration(minutes: 2)))],
        tasks: [golf],
      );
      expect(twoPhotos.linked, 0);
      expect(twoPhotos.leftUnlinked, 2);
    });

    test('already linked: never overwritten, and its post is spoken for', () {
      final plan = planLinks(
        photos: [photo('a', t0, shared: t0, postId: 'p1'), photo('b', t0, shared: t0)],
        collages: [collage(postId: 'm1')],
        posts: [session('p1', t0), milestonePost('m1', t0)],
        tasks: [golf],
      );
      expect(plan.photos, isEmpty, reason: 'p1 is a\'s; b has no other post');
      expect(plan.milestones, isEmpty);
      expect((plan.linked, plan.leftUnlinked, plan.alreadyLinked), (0, 1, 2));
    });

    test('a share from before the shared record: matched by when it was taken, then marked shared', () {
      final plan = planLinks(
        photos: [photo('old', t0)],
        collages: [collage()],
        posts: [session('p1', t0.add(const Duration(minutes: 4))), milestonePost('m1', t0)],
        tasks: [golf],
      );
      expect(plan.photos.single.postId, 'p1');
      expect(plan.photos.single.sharedAt, us(t0.add(const Duration(minutes: 4))));
      expect(plan.milestones.single.coverUrl, 'https://x/m1/cover.jpg');
      expect(plan.milestones.single.thumbUrl, 'https://x/m1/thumb.jpg');
    });

    test('a photo never shared, with no post near it, is left as it is and not counted', () {
      final plan = planLinks(photos: [photo('kept', t0)], collages: const [], posts: const [], tasks: [golf]);
      expect((plan.linked, plan.leftUnlinked, plan.alreadyLinked), (0, 0, 0));
    });
  });

  group('the pass', () {
    test('runs once: the flag is set after a whole pass, and the next launch does nothing', () async {
      final data = _Data(
        photos: [photo('a', t0, shared: t0)],
        collages: [collage(coverUrl: 'c')],
        posts: [session('p1', t0), milestonePost('m1', t0)],
      );
      final flag = _Flag();
      final plan = await runWorkLinks(uid: 'me', data: data, flag: flag, tasks: [golf]);
      expect(plan!.linked, 2);
      expect(flag.set, {'me'});
      expect(data.photoLinks.single.postId, 'p1');
      expect(data.milestoneLinks.single.postId, 'm1');
      expect(await runWorkLinks(uid: 'me', data: data, flag: flag, tasks: [golf]), isNull);
      expect(data.writes, 2, reason: 'nothing written again');
    });

    test('interrupted: a write fails, nothing is flagged, and the next launch finishes without touching the first', () async {
      final data = _Data(
        photos: [photo('a', t0, shared: t0), photo('b', t0.add(const Duration(hours: 1)), shared: t0.add(const Duration(hours: 1)))],
        collages: const [],
        posts: [session('p1', t0), session('p2', t0.add(const Duration(hours: 1)))],
        failAt: 2,
      );
      final flag = _Flag();
      expect(await runWorkLinks(uid: 'me', data: data, flag: flag, tasks: [golf]), isNull);
      expect(flag.set, isEmpty);
      expect(data.photoLinks, hasLength(1));
      // The next launch: what landed is linked now, and is left alone.
      data.failAt = null;
      final plan = await runWorkLinks(uid: 'me', data: data, flag: flag, tasks: [golf]);
      expect(plan!.alreadyLinked, 1);
      expect(plan.linked, 1);
      expect(data.photoLinks.map((l) => l.photoId).toSet(), hasLength(2));
      expect(flag.set, {'me'});
    });

    test('only on the server\'s word: a cached answer runs nothing and flags nothing', () async {
      final data = _Data(photos: [photo('a', t0, shared: t0)], collages: const [], posts: [session('p1', t0)], fromServer: false);
      final flag = _Flag();
      expect(await runWorkLinks(uid: 'me', data: data, flag: flag, tasks: [golf]), isNull);
      expect(data.writes, 0);
      expect(flag.set, isEmpty);
    });

    test('against Firestore: the counts on a mixed account', () async {
      final db = FakeFirebaseFirestore();
      final photos = PhotosRepository(db: db, uid: 'me');
      final collages = CollagesRepository(db: db, uid: 'me');
      final posts = PostsRepository(db: db, uid: 'me');
      Future<void> savePost(Post p, Map<String, dynamic> extra) => db.collection('posts').doc(p.id).set({
        'authorUid': 'me',
        'audience': ['me'],
        'createdAt': p.createdAt,
        'caption': null,
        'taskName': (p as dynamic).taskName,
        'author': {'username': 'me', 'displayName': ''},
        ...extra,
      });
      // Linked: a (shared, one post); old (no record, one post); the milestone.
      // Left unlinked: c (shared, two posts near it). Already linked: d.
      for (final p in [
        photo('a', t0, shared: t0),
        photo('old', DateTime(2026, 8, 1, 9)),
        photo('c', DateTime(2026, 9, 1, 9), shared: DateTime(2026, 9, 1, 9)),
        photo('d', DateTime(2026, 7, 1, 9), shared: DateTime(2026, 7, 1, 9), postId: 'pd'),
      ]) {
        await photos.savePhoto(p);
      }
      await db.collection('users').doc('me').collection('collages').doc('golf_20').set({
        'taskId': 'golf', 'milestoneHours': 20, 'photoIds': ['golf_1'], 'edited': false,
      });
      await savePost(session('pa', t0.add(const Duration(minutes: 2))), {'type': 'session', 'sessionSeconds': 600});
      await savePost(session('pold', DateTime(2026, 8, 1, 9, 5)), {'type': 'session', 'sessionSeconds': 600});
      await savePost(session('pc1', DateTime(2026, 9, 1, 9, 1)), {'type': 'session', 'sessionSeconds': 600});
      await savePost(session('pc2', DateTime(2026, 9, 1, 9, 2)), {'type': 'session', 'sessionSeconds': 600});
      await savePost(session('pd', DateTime(2026, 7, 1, 9)), {'type': 'session', 'sessionSeconds': 600});
      await savePost(milestonePost('pm', t0), {
        'type': 'milestone', 'milestoneHours': 20, 'totalHours': 20,
        'coverUrl': 'https://x/pm/cover.jpg', 'thumbUrl': 'https://x/pm/thumb.jpg',
      });

      final flag = _Flag();
      final plan = await runWorkLinks(
        uid: 'me',
        data: FirestoreWorkLinkData(photosRepo: photos, collagesRepo: collages, postsRepo: posts),
        flag: flag,
        tasks: [golf],
      );
      // ignore: avoid_print
      print('BACKFILL linked ${plan!.linked} / left unlinked ${plan.leftUnlinked} / already linked ${plan.alreadyLinked}');
      expect((plan.linked, plan.leftUnlinked, plan.alreadyLinked), (3, 1, 1));

      final after = {for (final p in await photos.allPhotosFrom()) p.taskName + p.photoUrl: p};
      Photo byUrl(String id) => after.values.firstWhere((p) => p.photoUrl == 'https://x/$id.jpg');
      expect(byUrl('a').postId, 'pa');
      expect(byUrl('old').postId, 'pold');
      expect(byUrl('old').isShared, isTrue, reason: 'marked shared when linked');
      expect(byUrl('c').postId, isNull);
      expect(byUrl('d').postId, 'pd');
      final c = (await db.collection('users').doc('me').collection('collages').doc('golf_20').get()).data()!;
      expect(c['postId'], 'pm');
      expect(c['coverUrl'], 'https://x/pm/cover.jpg');
      expect(flag.set, {'me'});
    });
  });
}

class _Data implements WorkLinkData {
  _Data({
    required List<Photo> photos,
    required List<Collage> collages,
    required List<Post> posts,
    this.fromServer = true,
    this.failAt,
  }) : _photos = List.of(photos),
       _collages = List.of(collages),
       _postList = posts;

  final List<Photo> _photos;
  final List<Collage> _collages;
  final List<Post> _postList;
  final bool fromServer;

  /// The write (1-based) that throws, once.
  int? failAt;
  int writes = 0;
  final List<PhotoLink> photoLinks = [];
  final List<MilestoneLink> milestoneLinks = [];

  @override
  Future<List<Photo>> photos() async => List.of(_photos);
  @override
  Future<List<Collage>> collages() async => List.of(_collages);
  @override
  Future<({List<Post> posts, bool fromServer})> posts() async => (posts: _postList, fromServer: fromServer);

  void _write() {
    if (failAt != null && writes + 1 == failAt) throw StateError('offline');
    writes++;
  }

  @override
  Future<void> linkPhoto(PhotoLink link) async {
    _write();
    photoLinks.add(link);
    final i = _photos.indexWhere((p) => p.id == link.photoId);
    final p = _photos[i];
    _photos[i] = Photo(
      taskId: p.taskId, taskName: p.taskName, dayKey: p.dayKey, timestamp: p.timestamp,
      sessionSeconds: p.sessionSeconds, photoUrl: p.photoUrl, storagePath: p.storagePath,
      sharedAt: p.sharedAt ?? link.sharedAt, postId: link.postId,
    );
  }

  @override
  Future<void> linkMilestone(MilestoneLink link) async {
    _write();
    milestoneLinks.add(link);
  }
}

class _Flag implements WorkLinkFlag {
  final Set<String> set = {};
  @override
  Future<bool> done(String uid) async => set.contains(uid);
  @override
  Future<void> setDone(String uid) async => set.add(uid);
}
