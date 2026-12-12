import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/feed/cover_render.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/share_job.dart';
import 'package:sondr/features/photos/models/photo.dart';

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
}
