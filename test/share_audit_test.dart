import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/feed/cover_render.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/feed/share_job.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/models/collage.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/photos/your_work.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';

import 'fake_share_backend.dart';
import 'tiny_png.dart';

/// What the share job must never do, each of which it once did: lose the
/// only copy of a photo, take down the files of a post that is live, leave
/// a post unlinked from the photo it was made of, and lose a waiting share
/// because the app's folder moved.
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('share_audit_test'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Directory jobDir(String postId, {String root = 'jobs'}) => Directory('${dir.path}/$root/$postId');

  /// The shot where the app writes it: in the job's own folder.
  File shotIn(Directory d) {
    d.createSync(recursive: true);
    return File('${d.path}/shot.jpg')..writeAsBytesSync(tinyPng);
  }

  ShareJob session(File shot) => ShareJob(
    postId: 'post-1',
    uid: 'me',
    type: PostType.session,
    taskId: 't',
    taskName: 'Spanish',
    sessionSeconds: 3600,
    cumulativeSeconds: 7200,
    createdAtMs: 1000,
    shotTimestamp: 999,
    photos: [ShareJobPhoto(id: Photo.docId('t', 999), localPath: shot.path, isNew: true)],
  );

  ShareJobRunner runner(FakeShareBackend b, {ShareJobStore? store, String root = 'jobs'}) => ShareJobRunner(
    store: store ?? MemoryShareJobStore(),
    backend: b,
    dirFor: (id) async => jobDir(id, root: root)..createSync(recursive: true),
    encoder: NoEncode(),
    cached: (_) async => null,
    coverStyles: const CoverTextStyles(figure: null, unit: null),
    backoff: const [Duration.zero, Duration.zero, Duration.zero],
  );

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 300 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'timed out waiting');
  }

  const privatePath = 'users/me/photos/t_999.jpg';
  const postPath = 'users/me/posts/post-1/0.jpg';

  group('Discard never deletes the only copy of a photo', () {
    test('a share that never uploaded, discarded: the shot is saved privately first, then the phone is cleared', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend()..failAt = 'upload'..failTimes = 999;
      final store = MemoryShareJobStore();
      final r = runner(backend, store: store);
      await r.begin(session(shot));
      await until(() => r.stateOf('post-1')?.status == ShareJobStatus.failed);
      expect(backend.savedPhotos, isEmpty, reason: 'nothing reached the gallery while it failed');

      backend.failAt = null; // the connection is back
      await r.discardFailed();

      expect(backend.savedPhotos.single.id, 't_999', reason: 'its photo stays in the gallery');
      expect(backend.uploads.keys, [privatePath], reason: 'the private copy, and nothing of the post');
      expect(backend.posts, isEmpty, reason: 'the post is what was discarded');
      expect(backend.deleted.single, [postPath]);
      expect(store.jobs, isEmpty);
      expect(shot.existsSync(), isFalse, reason: 'safe on the server: the phone is cleared');
      expect(r.states.value, isEmpty);
    });

    test('still no connection: nothing on the phone is deleted, and the next launch saves the shot — without posting', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend()..failAt = 'upload'..failTimes = 999;
      final store = MemoryShareJobStore();
      final r = runner(backend, store: store);
      await r.begin(session(shot));
      await until(() => r.stateOf('post-1')?.status == ShareJobStatus.failed);

      await r.discardFailed();

      expect(shot.existsSync(), isTrue, reason: 'the only copy is kept');
      expect(backend.savedPhotos, isEmpty);
      expect(store.jobs['post-1']?.discarded, isTrue, reason: 'kept for its shot alone');
      expect(r.states.value, isEmpty, reason: 'the line no longer asks about it');
      // Thrown away is thrown away: nothing tries to post it again.
      await r.retry('post-1');
      expect(backend.posts, isEmpty);

      // The next launch, with a connection.
      final healthy = FakeShareBackend();
      final next = runner(healthy, store: store);
      await next.resume();
      expect(healthy.savedPhotos.single.id, 't_999');
      expect(healthy.uploads.keys, [privatePath]);
      expect(healthy.posts, isEmpty, reason: 'a discarded post is never posted');
      expect(healthy.calls, isNot(contains('createPost')));
      expect(store.jobs, isEmpty);
      expect(shot.existsSync(), isFalse);
      expect(next.states.value, isEmpty, reason: 'and nothing is said');
    });

    test('launch finds a file missing but the shot still there: the shot is saved before the job is thrown away', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend();
      final store = MemoryShareJobStore();
      // Prepared, with a second photo whose copy has gone from the phone.
      await store.save(session(shot).copyWith(
        step: ShareStep.prepared,
        photos: [
          session(shot).photos.single,
          const ShareJobPhoto(id: 't_1', localPath: '1.jpg'),
        ],
      ));
      final r = runner(backend, store: store);
      await r.resume();
      expect(r.stateOf('post-1')?.status, ShareJobStatus.discarded);
      expect(r.stateOf('post-1')?.lastError, 'files missing');
      expect(backend.savedPhotos.single.id, 't_999');
      expect(backend.posts, isEmpty);
      expect(store.jobs, isEmpty);
      expect(shot.existsSync(), isFalse);
    });
  });

  group('a post that is live keeps its files', () {
    test('the linking fails after the post is written: "Posted", never "Couldn\'t post", and nothing to discard', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend()..failAt = 'markShared'..failTimes = 99;
      final store = MemoryShareJobStore();
      final r = runner(backend, store: store);
      final seen = <ShareJobStatus>[];
      r.states.addListener(() {
        final s = r.stateOf('post-1');
        if (s != null) seen.add(s.status);
      });
      await r.begin(session(shot));
      await until(() => backend.calls.where((c) => c == 'markShared').length >= kShareAttempts);
      await until(() => r.states.value.isEmpty);

      expect(backend.posts.keys, ['post-1'], reason: 'the post is live');
      expect(seen, contains(ShareJobStatus.posted), reason: 'the line says Posted');
      expect(seen, isNot(contains(ShareJobStatus.failed)));
      expect(seen.skipWhile((s) => s != ShareJobStatus.posted), everyElement(ShareJobStatus.posted),
          reason: 'nothing after Posted: no waiting, no retrying, no failure');

      // There is nothing for Discard to act on, and nothing is taken down.
      await r.discardFailed();
      expect(backend.deleted, isEmpty);
      expect(backend.posts.keys, ['post-1']);
      // The record waits, at "posted", for the next launch.
      expect(store.jobs['post-1']?.step, ShareStep.posted);

      final healthy = FakeShareBackend()..posts['post-1'] = backend.posts['post-1']!;
      final next = runner(healthy, store: store);
      await next.resume();
      expect(healthy.taggedPosts, ['post-1']);
      expect(healthy.deleted, isEmpty);
      expect(store.jobs, isEmpty);
    });

    test('Discard on a job whose post landed without the record knowing: the post keeps its files and is linked', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend();
      final store = MemoryShareJobStore();
      // As the record stood when the write was confirmed but not yet kept.
      await store.save(session(shot).copyWith(
        step: ShareStep.uploaded,
        attempts: kShareAttempts,
        photos: [session(shot).photos.single.uploaded('https://x/0.jpg', postPath).copyWith(privateSaved: true)],
      ));
      backend.posts['post-1'] = {'audience': ['me'], 'photos': [{'url': 'https://x/0.jpg'}]};
      final r = runner(backend, store: store);
      await r.cancel('post-1');
      await until(() => store.jobs.isEmpty);
      expect(backend.deleted, isEmpty, reason: 'a live post\'s files are never taken down');
      expect(backend.taggedPosts, ['post-1']);
      expect(backend.writes, isEmpty, reason: 'and it is not written again');
    });

    test('Discard with no answer from the server about a post that may be there: what went up is left alone', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend()..failAt = 'checkPost'..failTimes = 99;
      final store = MemoryShareJobStore();
      await store.save(session(shot).copyWith(
        step: ShareStep.uploaded,
        attempts: kShareAttempts,
        photos: [session(shot).photos.single.uploaded('https://x/0.jpg', postPath).copyWith(privateSaved: true)],
      ));
      final r = runner(backend, store: store);
      await r.cancel('post-1');
      expect(backend.deleted, isEmpty);
      expect(store.jobs, isEmpty);
    });
  });

  // Audit before build 122, listed and not fixed (see the round's report).
  // Older than the round: the friends are kept on the job before the write
  // so a rerun reaches the same people — which is also what lets somebody
  // who left in between back into a post that did not exist when they did.
  group('audit 122', () {
    test('audit 122: a share finished later goes to who my friends are then, not when it began', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = _FriendsNow(['me', 'a']);
      final store = MemoryShareJobStore();
      // Uploaded, the friends read (b among them), the post not written:
      // the write failed, and b was unfriended before it was tried again.
      await store.save(session(shot).copyWith(
        step: ShareStep.uploaded,
        audience: ['me', 'a', 'b'],
        photos: [session(shot).photos.single.uploaded('https://x/0.jpg', postPath).copyWith(privateSaved: true)],
      ));
      final r = runner(backend, store: store);
      await r.resume();
      await until(() => backend.posts.containsKey('post-1'));
      expect(backend.posts['post-1']!['audience'], ['me', 'a']);
    });
  });

  group('closed right after posting', () {
    test('the app killed after the post landed: the relaunch links the photo to its post', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend();
      final store = MemoryShareJobStore();
      await store.save(session(shot).copyWith(
        step: ShareStep.posted,
        audience: ['me'],
        photos: [session(shot).photos.single.uploaded('https://x/0.jpg', postPath).copyWith(privateSaved: true)],
      ));
      backend.posts['post-1'] = {'audience': ['me'], 'photos': [{'url': 'https://x/0.jpg'}]};
      final r = runner(backend, store: store);
      await r.resume();
      expect(backend.tagged, [['t_999']]);
      expect(backend.taggedPosts, ['post-1'], reason: 'shared, and linked to its post');
      expect(backend.calls, ['checkPost', 'markShared'], reason: 'the linking alone: no upload, no post');
      expect(store.jobs, isEmpty);
      expect(jobDir('post-1').existsSync(), isFalse);
      expect(r.states.value, isEmpty, reason: 'nothing is said');
    });

    test('the record never reached "posted" but the post is there: linked all the same', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend();
      final store = MemoryShareJobStore();
      await store.save(session(shot).copyWith(
        step: ShareStep.uploaded,
        photos: [session(shot).photos.single.uploaded('https://x/0.jpg', postPath).copyWith(privateSaved: true)],
      ));
      backend.posts['post-1'] = {'audience': ['me'], 'photos': [{'url': 'https://x/0.jpg'}]};
      final r = runner(backend, store: store);
      await r.resume();
      expect(backend.taggedPosts, ['post-1']);
      expect(backend.writes, isEmpty);
      expect(store.jobs, isEmpty);
    });
  });

  group('the app\'s folder moves', () {
    test('the record keeps file names, not full paths', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend()..failAt = 'upload'..failTimes = 999;
      final lists = MemoryStringLists();
      final store = PrefsShareJobStore(uid: 'me', lists: lists);
      final r = runner(backend, store: store);
      await r.begin(session(shot));
      await until(() => r.stateOf('post-1')?.status == ShareJobStatus.failed);
      final kept = (await store.load()).single;
      expect(kept.photos.single.localPath, 'shot.jpg');
      expect(lists.data.values.single.single, isNot(contains(dir.path)),
          reason: 'nothing in the record names where the app\'s folder is');
    });

    test('a waiting share is finished after the folder has moved', () async {
      final shot = shotIn(jobDir('post-1', root: 'before'));
      final offline = FakeShareBackend()..failAt = 'upload'..failTimes = 999;
      final store = PrefsShareJobStore(uid: 'me', lists: MemoryStringLists());
      final r = runner(offline, store: store, root: 'before');
      await r.begin(session(shot));
      await until(() => r.stateOf('post-1')?.status == ShareJobStatus.failed);

      // The update: the same files, under a different path.
      Directory('${dir.path}/before').renameSync('${dir.path}/after');
      expect(shot.existsSync(), isFalse);

      final backend = FakeShareBackend();
      final next = runner(backend, store: store, root: 'after');
      await next.resume();
      await until(() => backend.posts.isNotEmpty && next.states.value.isEmpty);
      expect(backend.posts.keys, ['post-1']);
      expect(backend.savedPhotos.single.id, 't_999');
      expect(next.states.value, isEmpty, reason: 'not discarded as "files missing"');
      expect(await store.load(), isEmpty);
    });

    test('a record from the build before, with full paths, still finds its files after the folder moved — and is rewritten by name', () async {
      final shot = shotIn(jobDir('post-1', root: 'before'));
      final lists = MemoryStringLists();
      final store = PrefsShareJobStore(uid: 'me', lists: lists);
      // As a build before wrote it: the full path of the folder as it was.
      await store.save(session(shot).copyWith(step: ShareStep.prepared));
      expect(lists.data.values.single.single, contains('${dir.path}/before/post-1/shot.jpg'));

      Directory('${dir.path}/before').renameSync('${dir.path}/after');

      final backend = FakeShareBackend()..failAt = 'createPost'..failTimes = 999;
      final next = runner(backend, store: store, root: 'after');
      await next.resume();
      await until(() => next.stateOf('post-1')?.status == ShareJobStatus.failed);
      expect(next.stateOf('post-1')?.lastError, isNot('files missing'));
      expect(backend.uploads.keys, containsAll([postPath, privatePath]), reason: 'the bytes were found and sent');
      // Migrated: the record no longer names the old folder, or any.
      expect(lists.data.values.single.single, isNot(contains(dir.path)));
      expect((await store.load()).single.photos.single.localPath, 'shot.jpg');

      backend.failAt = null;
      await next.retry('post-1');
      expect(backend.posts.keys, ['post-1']);
      expect(await store.load(), isEmpty);
    });

    test('names and paths', () {
      expect(nameShareFile('/a/jobs/p/shot.jpg', '/a/jobs/p'), 'shot.jpg');
      expect(nameShareFile('/elsewhere/shot.jpg', '/a/jobs/p'), '/elsewhere/shot.jpg');
      expect(locateShareFile('cover.jpg', '/a/jobs/p'), '/a/jobs/p/cover.jpg');
      expect(locateShareFile('/gone/nowhere.jpg', '/a/jobs/p'), '/gone/nowhere.jpg',
          reason: 'found nowhere: left as it says, and read as missing');
    });
  });

  group('a milestone is shared once', () {
    const spanish = Task(id: 't', name: 'Spanish', secondsByDay: {'2026-10-01': 72000});
    final reached = DateTime(2026, 10, 1, 23, 59, 59);

    Photo bandPhoto(int ts) => Photo(
      taskId: 't', taskName: 'Spanish', dayKey: '2026-10-01', timestamp: ts,
      sessionSeconds: 60, photoUrl: 'https://x/$ts.jpg', storagePath: '', cumulativeSeconds: 3600 + ts,
    );

    WorkMilestone only(List<Collage> collages, {List<Photo> photos = const []}) =>
        workMilestones(tasks: const [spanish], allPhotos: photos, collages: collages).single;

    /// A milestone's share: the new shot alone.
    ShareJob milestone(File shot, {String postId = 'post-1', int? reachedAtMs}) => ShareJob(
      postId: postId,
      uid: 'me',
      type: PostType.milestone,
      taskId: 't',
      taskName: 'Spanish',
      sessionSeconds: 3600,
      cumulativeSeconds: 72000,
      createdAtMs: 1000,
      milestoneHours: 20,
      milestoneAtMs: reachedAtMs,
      totalHours: 20,
      shotTimestamp: 999,
      photos: [ShareJobPhoto(id: Photo.docId('t', 999), localPath: shot.path, isNew: true)],
    );

    test('audit 122: deleting a shared milestone\'s only photo keeps the record that says it was shared', () async {
      final db = FakeFirebaseFirestore();
      final repo = CollagesRepository(db: db, uid: 'me');
      final one = bandPhoto(1);
      await repo.setCover(
        't', 20,
        coverUrl: 'c', thumbUrl: 'th', postId: 'post-1',
        compose: () async => [one.id],
        reachedAt: reached,
      );
      await repo.removePhoto('t', one.id);
      final records = await repo.allCollagesFrom();
      expect(records.map((c) => c.postId), ['post-1']);
      expect(milestoneShare(only(records), {'post-1': _post('post-1')}), WorkShare.linked,
          reason: 'Share is offered again while the post is live');
    });

    test('no collage record: the share makes one, and the milestone reads as shared (audit F4)', () async {
      final db = FakeFirebaseFirestore();
      final repo = CollagesRepository(db: db, uid: 'me');
      final band = [bandPhoto(1), bandPhoto(2)];
      // Before: nothing on record, and Share is offered.
      expect(milestoneShare(only(await repo.allCollagesFrom(), photos: band), const {}), WorkShare.none);

      await repo.setCover(
        't', 20,
        coverUrl: 'c', thumbUrl: 'th', postId: 'post-1',
        compose: () async => [for (final p in band) p.id],
        reachedAt: reached,
      );

      final stored = (await db.doc('users/me/collages/t_20').get()).data()!;
      expect(stored['photoIds'], [band[0].id, band[1].id], reason: 'the stretch, as a crossing composes it');
      expect(stored['edited'], isFalse);
      expect(stored['postId'], 'post-1');
      final m = only(await repo.allCollagesFrom(), photos: band);
      expect(milestoneShare(m, {'post-1': _post('post-1')}), WorkShare.linked);
      expect(milestoneShare(m, null), WorkShare.linked);
      expect(m.photos.map((p) => p.id), [band[0].id, band[1].id], reason: 'it shows what it showed');
      expect(m.at, reached, reason: 'and stays where it happened, not where it was shared');
      // Its post deleted: offered again, as any milestone's is.
      expect(milestoneShare(m, const {}), WorkShare.none);
    });

    test('a record that was there keeps its photos, its date and its curation', () async {
      final db = FakeFirebaseFirestore();
      final repo = CollagesRepository(db: db, uid: 'me');
      await repo.saveEdited('t', 20, ['t_7']);
      final before = (await db.doc('users/me/collages/t_20').get()).data()!;
      var composed = 0;
      await repo.setCover(
        't', 20,
        coverUrl: 'c', thumbUrl: 'th', postId: 'post-1',
        compose: () async {
          composed++;
          return ['t_1'];
        },
        reachedAt: reached,
      );
      final after = (await db.doc('users/me/collages/t_20').get()).data()!;
      expect(composed, 0);
      expect(after['photoIds'], ['t_7']);
      expect(after['edited'], isTrue);
      expect(after['createdAt'], before['createdAt']);
      expect(after['postId'], 'post-1');
    });

    test('linking an older share makes no record where there is none', () async {
      final db = FakeFirebaseFirestore();
      final repo = CollagesRepository(db: db, uid: 'me');
      await repo.setCover('t', 20, coverUrl: 'c', thumbUrl: 'th', postId: 'post-1');
      expect((await db.doc('users/me/collages/t_20').get()).exists, isFalse);
    });

    test('a milestone with no photos: its record holds none, and it still reads as shared', () async {
      final db = FakeFirebaseFirestore();
      final repo = CollagesRepository(db: db, uid: 'me');
      await repo.setCover(
        't', 20,
        coverUrl: 'c', thumbUrl: 'th', postId: 'post-1',
        compose: () async => const [],
        reachedAt: reached,
      );
      final records = await repo.allCollagesFrom();
      expect(records.single.photoIds, isEmpty);
      final m = only(records);
      expect(milestoneShare(m, {'post-1': _post('post-1')}), WorkShare.linked);
      expect(m.photos, isEmpty);
      expect(m.at, reached);
    });

    test('a record with no photos shows the stretch and dates nothing, as with no record', () {
      final band = [bandPhoto(1), bandPhoto(2)];
      final empty = Collage(
        taskId: 't', milestoneHours: 20, photoIds: const [], edited: false,
        createdAt: DateTime(2026, 12, 1), postId: 'post-1',
      );
      final m = only([empty], photos: band);
      expect(m.photos.map((p) => p.id), [band[0].id, band[1].id]);
      expect(m.at, reached, reason: 'the day it was crossed, not the day the record was made');
      expect(m.collage?.postId, 'post-1');
    });

    test('the page reads every record, the ones with no photos too; the strip still leaves them out', () async {
      final empty = Collage(
        taskId: 't', milestoneHours: 20, photoIds: const [], edited: false,
        createdAt: reached, postId: 'post-1', coverUrl: 'c',
      );
      final container = ProviderContainer(overrides: [
        collagesRepositoryProvider.overrideWithValue(_Records([empty])),
        photosRepositoryProvider.overrideWithValue(null),
        postsRepositoryProvider.overrideWithValue(null),
        tasksProvider.overrideWith(() => _Tasks(const [spanish])),
      ]);
      addTearDown(container.dispose);
      final data = await container.read(workDataProvider.future);
      expect(milestoneShare(data.milestones.single, data.posts), WorkShare.linked);
      expect(await container.read(collagesListProvider.future), isEmpty);
    });

    test('while it uploads the milestone is in hand; done, it is let go only after the pages were told', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend()..holdUploads = Completer<void>();
      final told = Completer<void>();
      var asked = 0;
      final r = ShareJobRunner(
        store: MemoryShareJobStore(),
        backend: backend,
        dirFor: (id) async => jobDir(id)..createSync(recursive: true),
        encoder: NoEncode(),
        cached: (_) async => null,
        coverStyles: const CoverTextStyles(figure: null, unit: null),
        backoff: const [Duration.zero, Duration.zero, Duration.zero],
        onLinked: () {
          asked++;
          return told.future;
        },
      );
      expect(r.sharingMilestones.value, isEmpty);
      await r.begin(milestone(shot, reachedAtMs: reached.millisecondsSinceEpoch));
      expect(r.sharingMilestones.value, {'t|20'});

      backend.holdUploads!.complete();
      await until(() => asked == 1);
      expect(backend.coverPosts, ['post-1'], reason: 'the record is written');
      expect(backend.coverDates, [reached]);
      expect(r.sharingMilestones.value, {'t|20'}, reason: 'not before the pages have read it');
      told.complete();
      await until(() => r.sharingMilestones.value.isEmpty);
    });

    test('a photo\'s own share is in hand from Share until the pages have read it, and after a discard is not', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend()..holdUploads = Completer<void>();
      final told = Completer<void>();
      var asked = 0;
      final r = ShareJobRunner(
        store: MemoryShareJobStore(),
        backend: backend,
        dirFor: (id) async => jobDir(id)..createSync(recursive: true),
        encoder: NoEncode(),
        cached: (_) async => null,
        backoff: const [Duration.zero, Duration.zero, Duration.zero],
        onLinked: () {
          asked++;
          return told.future;
        },
      );
      expect(r.sharingPhotos.value, isEmpty);
      final job = session(shot);
      await r.begin(job);
      expect(r.sharingPhotos.value, {job.photos.single.id});
      expect(r.sharingMilestones.value, isEmpty);
      backend.holdUploads!.complete();
      await until(() => asked == 1);
      expect(backend.posts, hasLength(1));
      expect(r.sharingPhotos.value, {job.photos.single.id}, reason: 'not before the pages have read it');
      told.complete();
      await until(() => r.sharingPhotos.value.isEmpty);

      // Given up: still in hand. Discarded with no post: not.
      final shot2 = shotIn(jobDir('post-1'));
      final failing = FakeShareBackend()..failAt = 'upload'..failTimes = 999;
      final r2 = runner(failing);
      await r2.begin(session(shot2));
      await until(() => r2.stateOf('post-1')?.status == ShareJobStatus.failed);
      expect(r2.sharingPhotos.value, {job.photos.single.id});
      await r2.discardFailed();
      expect(r2.sharingPhotos.value, isEmpty);
    });

    test('shared at the crossing, the record is dated the moment of Share', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend();
      final r = runner(backend);
      await r.begin(milestone(shot));
      await until(() => r.sharingMilestones.value.isEmpty);
      expect(backend.coverDates, [DateTime.fromMillisecondsSinceEpoch(1000)]);
    });

    test('waiting, given up: still in hand. Discarded with no post: Share comes back', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend()..failAt = 'upload'..failTimes = 999;
      final r = runner(backend);
      final seen = <ShareJobStatus>{};
      r.states.addListener(() {
        final s = r.stateOf('post-1');
        if (s == null) return;
        seen.add(s.status);
        expect(r.sharingMilestones.value, {'t|20'}, reason: 'in hand while ${s.status.name}');
      });
      await r.begin(milestone(shot));
      await until(() => r.stateOf('post-1')?.status == ShareJobStatus.failed);
      expect(seen, containsAll([ShareJobStatus.running, ShareJobStatus.waiting, ShareJobStatus.failed]));
      expect(r.sharingMilestones.value, {'t|20'}, reason: 'Retry would post it');

      await r.discardFailed();
      expect(backend.posts, isEmpty);
      expect(r.sharingMilestones.value, isEmpty);
    });

    test('the post live and its linking not landed: not offered again, now or at the next launch, until linked', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend()..failAt = 'setCover'..failTimes = 99;
      final store = MemoryShareJobStore();
      final r = runner(backend, store: store);
      await r.begin(milestone(shot));
      await until(() => backend.calls.where((c) => c == 'setCover').length >= kShareAttempts);
      await until(() => r.states.value.isEmpty);
      expect(backend.posts.keys, ['post-1']);
      expect(r.sharingMilestones.value, {'t|20'}, reason: 'a second share would be a second post');
      await r.discardFailed();
      expect(r.sharingMilestones.value, {'t|20'}, reason: 'nothing to discard: the post is live');

      // The next launch: in hand while the server is asked, let go once linked.
      final healthy = FakeShareBackend()..posts['post-1'] = backend.posts['post-1']!;
      final next = runner(healthy, store: store);
      final during = <Set<String>>[];
      next.sharingMilestones.addListener(() => during.add(next.sharingMilestones.value));
      await next.resume();
      expect(during.first, {'t|20'});
      expect(healthy.coverPosts, ['post-1']);
      expect(next.sharingMilestones.value, isEmpty);
    });

    test('a waiting share found at launch whose post was deleted: thrown away, and Share comes back', () async {
      final shot = shotIn(jobDir('post-1'));
      final store = MemoryShareJobStore();
      await store.save(milestone(shot).copyWith(step: ShareStep.posted, audience: ['me']));
      final r = runner(FakeShareBackend(), store: store);
      await r.resume();
      expect(r.stateOf('post-1')?.status, ShareJobStatus.discarded);
      expect(r.sharingMilestones.value, isEmpty);
    });

    test('a session share holds no milestone', () async {
      final shot = shotIn(jobDir('post-1'));
      final backend = FakeShareBackend()..holdUploads = Completer<void>();
      final r = runner(backend);
      await r.begin(session(shot));
      expect(r.sharingMilestones.value, isEmpty);
      backend.holdUploads!.complete();
      await until(() => r.states.value.isEmpty);
    });

    test('the record keeps when the milestone was reached', () {
      final job = ShareJob.fromJson(milestone(File('/x/shot.jpg'), reachedAtMs: 123).toJson());
      expect(job.milestoneAtMs, 123);
      expect(job.milestoneKey, 't|20');
      expect(ShareJob.fromJson(milestone(File('/x/shot.jpg')).toJson()).milestoneAtMs, isNull);
      expect(session(File('/x/shot.jpg')).milestoneKey, isNull);
    });
  });
}

MilestonePost _post(String id) => MilestonePost(
  id: id, authorUid: 'me', author: const PostAuthor(username: 'me', displayName: 'Me'),
  createdAt: DateTime(2026, 10, 1), caption: null, likeCount: 0, commentCount: 0,
  photos: const [], taskName: 'Spanish', milestoneHours: 20, totalHours: 20,
);

class _Tasks extends TasksController {
  _Tasks(this._tasks);
  final List<Task> _tasks;
  @override
  Future<List<Task>> build() async => _tasks;
}

/// The collage store, answering with [records] from wherever it is asked.
class _Records implements CollagesRepository {
  _Records(this.records);
  final List<Collage> records;
  @override
  Future<List<Collage>> allCollagesFrom({Source source = Source.serverAndCache}) async => records;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A backend whose friend list is whatever it is now.
class _FriendsNow extends FakeShareBackend {
  _FriendsNow(this.now);
  final List<String> now;
  @override
  Future<List<String>> audience() async => now;
}
