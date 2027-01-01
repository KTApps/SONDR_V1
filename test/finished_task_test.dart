import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/core/utils/figma_scale.dart';
import 'package:sondr/features/feed/band_story.dart';
import 'package:sondr/features/feed/milestone_hints.dart';
import 'package:sondr/features/feed/milestone_pages.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/share_job.dart';
import 'package:sondr/features/feed/widgets/milestone_card.dart';
import 'package:sondr/features/feed/widgets/milestone_ring.dart';
import 'package:sondr/features/history/calendar_filter.dart';
import 'package:sondr/features/notifications/notifications_repository.dart';
import 'package:sondr/features/notifications/notifications_view.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/milestone_arrange_screen.dart';
import 'package:sondr/features/photos/milestone_arrangement.dart';
import 'package:sondr/features/photos/milestone_final_look_screen.dart';
import 'package:sondr/features/photos/models/collage.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/push/push_ask.dart';
import 'package:sondr/features/tasks/finish_task.dart';
import 'package:sondr/features/tasks/finished.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/session_log.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/features/timer/widgets/task_dropdown.dart';
import 'package:sondr/shared/blur_sheet.dart';
import 'package:sondr/shared/cached_photo.dart';
import 'package:sondr/shared/sondr_swipe_row.dart';

import 'tiny_png.dart';

/// Finishing a task (build 123).
///
/// The rule under every test here: nothing that exists is rewritten. A task
/// document from any build — no `finishedAt`, no `archived`, no
/// `creditedSessions` — finishes with numbers worked out from the seconds
/// it has always kept by day; an old milestone post and an old collage read
/// exactly as they did; and the only new things written are optional.

/// "The Hobbit" as a document from long before build 123: the fields the
/// first builds wrote, and nothing since. 7h 43m, begun 20 November.
Map<String, dynamic> hobbitDoc() => {
  'name': 'The Hobbit',
  'secondsByDay': {
    '2026-11-20': 3600,
    '2026-11-21': 3600,
    '2026-11-22': 3600,
    '2026-11-24': 3600,
    '2026-11-25': 3600,
    '2026-11-27': 3000,
    '2026-11-28': 3780,
    '2026-12-01': 3000,
  },
  'createdAt': 1795000000000,
};

/// Its session log: it begins on the 27th — the five days before it were
/// logged by a build that kept no sessions.
List<SessionRecord> hobbitLog() => [
  SessionRecord(taskId: 'hobbit', at: DateTime(2026, 11, 27, 20).millisecondsSinceEpoch, seconds: 3000),
  SessionRecord(taskId: 'hobbit', at: DateTime(2026, 11, 28, 8).millisecondsSinceEpoch, seconds: 2000),
  SessionRecord(taskId: 'hobbit', at: DateTime(2026, 11, 28, 21).millisecondsSinceEpoch, seconds: 1780),
  SessionRecord(taskId: 'hobbit', at: DateTime(2026, 12, 1, 19).millisecondsSinceEpoch, seconds: 3000),
  // Somebody else's sessions are not this task's.
  SessionRecord(taskId: 'guitar', at: DateTime(2026, 11, 29, 19).millisecondsSinceEpoch, seconds: 900),
];

final finishDay = DateTime(2026, 12, 1, 22, 15);

Photo hobbitPhoto(int i) => Photo(
  taskId: 'hobbit',
  taskName: 'The Hobbit',
  dayKey: '2026-11-2${i % 9}',
  timestamp: 1000 + i,
  sessionSeconds: 600,
  photoUrl: 'https://x/$i.jpg',
  storagePath: 'users/me/photos/hobbit_$i.jpg',
  cumulativeSeconds: 600 * (i + 1),
);

/// A repository that can only write whole tasks, seeded from documents.
class _Repo implements TasksRepository {
  _Repo(Map<String, Map<String, dynamic>> docs)
    : tasks = [for (final e in docs.entries) Task.fromMap(e.key, e.value)];

  List<Task> tasks;
  final List<Task> saved = [];

  @override
  Future<List<Task>> fetchAll() async => List.unmodifiable(tasks);
  @override
  Future<Task> create(String name) async {
    final t = Task(id: 'new-${tasks.length}', name: name);
    tasks = [...tasks, t];
    return t;
  }

  @override
  Future<void> save(Task task) async {
    saved.add(task);
    tasks = [for (final t in tasks) t.id == task.id ? task : t];
  }

  @override
  Future<void> rename(String taskId, String name) async {}
  @override
  Future<void> delete(String taskId) async {
    tasks = [for (final t in tasks) if (t.id != taskId) t];
  }
}

class _Log implements SessionLog {
  _Log(this.records);
  final List<SessionRecord> records;
  @override
  Future<void> record(SessionRecord session) async {}
  @override
  Future<List<SessionRecord>> forTask(String taskId) async =>
      [for (final r in records) if (r.taskId == taskId) r];
}

class _Store implements FinishedStore {
  _Store({this.photoCount = 14, this.existing});
  final int photoCount;
  Collage? existing;
  final List<({Task task, List<String> photoIds, FinishedStats stats, DateTime at})> saves = [];
  final List<String> drops = [];
  bool failSave = false;

  @override
  Future<List<Photo>> photos(String taskId) async =>
      [for (var i = 0; i < photoCount; i++) hobbitPhoto(i)];
  @override
  Future<Collage?> moment(String taskId) async => existing;
  @override
  Future<void> save(
    Task task, {
    required List<String> photoIds,
    required FinishedStats stats,
    required DateTime finishedAt,
  }) async {
    if (failSave) throw StateError('offline');
    saves.add((task: task, photoIds: photoIds, stats: stats, at: finishedAt));
  }

  @override
  Future<void> drop(String taskId) async => drops.add(taskId);
}

void main() {
  group('the task', () {
    test('a document from before the field existed is not finished, and says so nowhere', () {
      final t = Task.fromMap('hobbit', hobbitDoc());
      expect(t.finished, isFalse);
      expect(t.finishedAt, isNull);
      expect(t.archived, isFalse);
      expect(t.totalSeconds, 27780);
      // Written back, it is the document it was, plus the fields later
      // builds added — and still no finishedAt.
      expect(t.toMap().containsKey('finishedAt'), isFalse);
    });

    test('finished round-trips, and carries every second across', () {
      final t = Task.fromMap('hobbit', hobbitDoc()).finishedAs(finishDay);
      expect(t.finished, isTrue);
      expect(t.secondsByDay, Task.fromMap('hobbit', hobbitDoc()).secondsByDay);
      final back = Task.fromMap('hobbit', t.toMap());
      expect(back.finishedAt, finishDay);
      expect(back.totalSeconds, 27780);
      // Through JSON too: the local backend keeps tasks as JSON.
      final viaJson = Task.fromMap(
        'hobbit',
        Map<String, dynamic>.from(jsonDecode(jsonEncode(t.toMap())) as Map),
      );
      expect(viaJson.finishedAt, finishDay);
    });

    test('picked up again it is as it was', () {
      final t = Task.fromMap('hobbit', hobbitDoc()).finishedAs(finishDay).finishedAs(null);
      expect(t.finished, isFalse);
      expect(t.toMap().containsKey('finishedAt'), isFalse);
      expect(t.totalSeconds, 27780);
    });

    test('every other change to a task keeps it finished', () {
      final t = Task.fromMap('hobbit', hobbitDoc()).finishedAs(finishDay);
      expect(t.archivedAs(true).finishedAt, finishDay);
      expect(t.renamed('Hobbit').finishedAt, finishDay);
      expect(t.addingSeconds(60, DateTime(2026, 12, 2)).finishedAt, finishDay);
      expect(t.crediting('s1', 60, DateTime(2026, 12, 2)).finishedAt, finishDay);
      expect(t.creditingDays('s2', {'2026-12-02': 60}).finishedAt, finishDay);
    });

    test('a value that is not a time is not a finish', () {
      expect(Task.fromMap('t', {...hobbitDoc(), 'finishedAt': 'yes'}).finished, isFalse);
      expect(Task.fromMap('t', {...hobbitDoc(), 'finishedAt': true}).finished, isFalse);
    });

    test('days: first day of work to the finish day, both counted', () {
      final t = Task.fromMap('hobbit', hobbitDoc());
      expect(t.daysSpanned(finishDay), 12);
      expect(t.daysSpanned(DateTime(2026, 11, 20, 23, 59)), 1);
      expect(const Task(id: 'x', name: 'Empty').daysSpanned(finishDay), 0);
      // A day with nothing on it is not where it began.
      expect(
        const Task(id: 'x', name: 'x', secondsByDay: {'2026-11-01': 0, '2026-11-30': 60})
            .daysSpanned(finishDay),
        2,
      );
    });

    test('sessions: the log where it reaches, a day each before it', () {
      final t = Task.fromMap('hobbit', hobbitDoc());
      // Five days the log never saw, and four sessions it did.
      expect(sessionCountOf(t, hobbitLog(), until: finishDay), 9);
      // No log at all — a task from before there was one: its days.
      expect(sessionCountOf(t, const [], until: finishDay), 8);
      // A session after the finish is not one of them.
      expect(
        sessionCountOf(t, [
          ...hobbitLog(),
          SessionRecord(taskId: 'hobbit', at: DateTime(2026, 12, 5).millisecondsSinceEpoch, seconds: 60),
        ], until: finishDay),
        9,
      );
    });

    test('the numbers a task is finished with come from what it already holds', () {
      final stats = FinishedStats.of(Task.fromMap('hobbit', hobbitDoc()), hobbitLog(), at: finishDay, photos: 14);
      expect(stats, const FinishedStats(totalSeconds: 27780, days: 12, sessions: 9, photos: 14));
      expect(stats.ring, '7h 43m');
      expect(stats.line, '12 days · 9 sessions · 14 photos');
    });
  });

  group('the words', () {
    test('as the design has them', () {
      expect(finishQuestion('The Hobbit'), 'Finish The Hobbit?');
      expect(
        finishBody(totalSeconds: 27780, days: 12),
        '7h 43m over 12 days. It moves to Finished, with its photos kept together.',
      );
      expect(finishedTitle('The Hobbit'), 'Finished The Hobbit');
      expect(pickUpQuestion('The Hobbit'), 'Pick up The Hobbit again?');
      expect(formatFinishedTotal(27780), '7h 43m');
      expect(formatFinishedTotal(7 * 3600), '7h');
      expect(formatFinishedTotal(59), '0m');
    });

    test('one of anything is singular, and nothing is left out of the line', () {
      expect(finishBody(totalSeconds: 600, days: 1), startsWith('10m over 1 day. '));
      expect(finishedLine(days: 1, sessions: 1, photos: 1), '1 day · 1 session · 1 photo');
      expect(finishedLine(days: 12, sessions: 9, photos: 0), '12 days · 9 sessions');
      expect(finishedLine(days: 34, sessions: 21), '34 days · 21 sessions');
      expect(finishedLine(), isNull);
    });

    test('a task with no time at all still finishes: the body says only what happens', () {
      expect(
        finishBody(totalSeconds: 0, days: 0),
        'It moves to Finished, with its photos kept together.',
      );
    });
  });

  group('the lists', () {
    ProviderContainer container(_Repo repo) {
      final c = ProviderContainer(overrides: [tasksRepositoryProvider.overrideWithValue(repo)]);
      addTearDown(c.dispose);
      return c;
    }

    _Repo repo() => _Repo({
      'hobbit': hobbitDoc(),
      'guitar': {'name': 'Guitar', 'secondsByDay': {'2026-11-29': 900}},
      'spanish': {'name': 'Spanish', 'secondsByDay': {'2026-10-01': 60}, 'archived': true},
    });

    test('active, then finished, then archived: each task in exactly one', () async {
      final c = container(repo());
      await c.read(tasksProvider.future);
      expect([for (final t in c.read(activeTasksProvider)) t.name], ['Guitar', 'The Hobbit']);
      expect(c.read(finishedShelfProvider), isEmpty);

      await c.read(tasksProvider.notifier).finishTask('hobbit', at: finishDay);
      expect([for (final t in c.read(activeTasksProvider)) t.name], ['Guitar']);
      expect([for (final t in c.read(finishedShelfProvider)) t.name], ['The Hobbit']);
      expect([for (final t in c.read(archivedTasksProvider)) t.name], ['Spanish']);
      expect(c.read(finishedCountProvider), 1);
      // Not a second moved, on a repository that can only write whole tasks.
      expect(c.read(tasksProvider).value!.firstWhere((t) => t.id == 'hobbit').totalSeconds, 27780);
    });

    test('a finished task is never the chosen one, so it cannot be started', () async {
      final c = container(repo());
      await c.read(tasksProvider.future);
      c.read(selectedTaskIdProvider.notifier).select('hobbit');
      expect(c.read(selectedTaskProvider)?.id, 'hobbit');
      await c.read(tasksProvider.notifier).finishTask('hobbit', at: finishDay);
      expect(c.read(selectedTaskProvider), isNull);
      await c.read(tasksProvider.notifier).pickUpTask('hobbit');
      expect(c.read(selectedTaskProvider)?.id, 'hobbit');
    });

    test('picked up again it is active, with all its time', () async {
      final c = container(repo());
      await c.read(tasksProvider.future);
      await c.read(tasksProvider.notifier).finishTask('hobbit', at: finishDay);
      await c.read(tasksProvider.notifier).pickUpTask('hobbit');
      expect([for (final t in c.read(activeTasksProvider)) t.name], ['Guitar', 'The Hobbit']);
      expect(c.read(finishedCountProvider), 0);
      expect(c.read(tasksProvider).value!.firstWhere((t) => t.id == 'hobbit').totalSeconds, 27780);
    });

    test('finished and then archived: with the archived, and still counted as finished', () async {
      final c = container(repo());
      await c.read(tasksProvider.future);
      await c.read(tasksProvider.notifier).finishTask('hobbit', at: finishDay);
      await c.read(tasksProvider.notifier).setArchived('hobbit', true);
      expect(c.read(finishedShelfProvider), isEmpty);
      expect([for (final t in c.read(archivedTasksProvider)) t.name], ['Spanish', 'The Hobbit']);
      expect(c.read(finishedCountProvider), 1);
    });

    test('the local backend finishes by the field, as Firestore does', () async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final tasks = await c.read(tasksProvider.future);
      final golf = tasks.firstWhere((t) => t.name == 'Golf');
      await c.read(tasksProvider.notifier).finishTask(golf.id, at: finishDay);
      final after = c.read(tasksProvider).value!.firstWhere((t) => t.id == golf.id);
      expect(after.finishedAt, finishDay);
      expect(after.secondsByDay, golf.secondsByDay);
    });
  });

  group('the records', () {
    test('a milestone collage from before reads as it did, and is no finished moment', () {
      final c = Collage.fromMap({
        'taskId': 'hobbit',
        'milestoneHours': 20,
        'photoIds': ['hobbit_1', 'hobbit_2'],
        'edited': true,
        'createdAt': 1790000000000,
        'coverUrl': 'https://x/cover.jpg',
      });
      expect(c.isFinished, isFalse);
      expect(c.kind, isNull);
      expect(c.id, 'hobbit_20');
      expect(c.isShared, isTrue);
      expect((c.totalSeconds, c.days, c.sessions, c.taskName), (null, null, null, null));
    });

    test('a finished moment: kept under the task at 0 hours, with its numbers', () {
      final c = Collage.fromMap({
        'taskId': 'hobbit',
        'milestoneHours': 0,
        'kind': 'finished',
        'taskName': 'The Hobbit',
        'photoIds': ['hobbit_1'],
        'edited': false,
        'totalSeconds': 27780,
        'days': 12,
        'sessions': 9,
        'createdAt': finishDay,
      });
      expect(c.isFinished, isTrue);
      expect(c.id, 'hobbit_0');
      expect(c.id, Collage.docId('hobbit', Collage.finishedHours));
      expect(c.createdAt, finishDay);
      expect(c.isShared, isFalse);
    });

    test('the milestone list leaves finished moments out; the finished list is only them', () async {
      final records = [
        Collage.fromMap({'taskId': 'hobbit', 'milestoneHours': 0, 'kind': 'finished', 'photoIds': ['a'], 'edited': false}),
        Collage.fromMap({'taskId': 'golf', 'milestoneHours': 20, 'photoIds': ['b'], 'edited': false}),
        // Finished with no photos: still a moment, never a milestone.
        Collage.fromMap({'taskId': 'piano', 'milestoneHours': 0, 'kind': 'finished', 'photoIds': <String>[], 'edited': false}),
      ];
      final c = ProviderContainer(overrides: [
        collageRecordsProvider.overrideWith((ref) async => records),
      ]);
      addTearDown(c.dispose);
      expect([for (final x in await c.read(collagesListProvider.future)) x.id], ['golf_20']);
      expect([for (final x in await c.read(finishedMomentsProvider.future)) x.id], ['hobbit_0', 'piano_0']);
    });
  });

  group('the post', () {
    Map<String, dynamic> finishedDoc() => {
      'authorUid': 'a',
      'author': {'username': 'tansilver', 'displayName': 'Tan'},
      'type': 'finished',
      'createdAt': finishDay,
      'caption': null,
      'photos': [
        {'url': 'https://x/1.jpg', 'storagePath': 'p/1'},
        {'url': 'https://x/2.jpg', 'storagePath': 'p/2'},
      ],
      'audience': ['a', 'b'],
      'likeCount': 0,
      'commentCount': 0,
      'taskName': 'The Hobbit',
      'totalSeconds': 27780,
      'sessionSeconds': 27780,
      'days': 12,
      'sessionCount': 9,
      'photoCount': 14,
      'coverUrl': 'https://x/cover.jpg',
      'coverStoragePath': 'p/cover',
    };

    test('parses as a finished post, which is a milestone post with no hours', () {
      final p = Post.fromMap('f1', finishedDoc());
      expect(p, isA<FinishedPost>());
      expect(p, isA<MilestonePost>());
      expect(p.type, PostType.finished);
      p as FinishedPost;
      expect((p.taskName, p.totalSeconds, p.days, p.sessionCount, p.photoCount), ('The Hobbit', 27780, 12, 9, 14));
      expect((p.milestoneHours, p.totalHours, p.hasStory), (0, 7, false));
      expect(p.coverUrl, 'https://x/cover.jpg');
      expect(p.reaches('b'), isTrue);
    });

    test('every older shape reads exactly as it did', () {
      // A pre-112 session post: the phone's clock, one photoless log.
      final oldSession = Post.fromMap('s', {
        'authorUid': 'a', 'author': {'username': 'tan'}, 'type': 'session',
        'createdAt': 1790000000000, 'taskName': 'Golf', 'sessionSeconds': 5400, 'audience': ['a'],
      });
      expect(oldSession, isA<SessionPost>());
      expect((oldSession as SessionPost).sessionSeconds, 5400);
      expect(oldSession.bandSeconds, isNull);

      // A day-card era session post.
      final daySession = Post.fromMap('d', {
        'authorUid': 'a', 'author': {'username': 'tan'}, 'type': 'session', 'createdAt': finishDay,
        'taskName': 'Golf', 'sessionSeconds': 1800, 'bandSeconds': 7200, 'firstSession': true,
        'photos': [{'url': 'u', 'storagePath': 's'}], 'audience': ['a'],
      });
      expect((daySession as SessionPost).bandSeconds, 7200);
      expect(daySession.firstSession, isTrue);

      // A milestone post from before stories, covers and the line.
      final oldMilestone = Post.fromMap('m', {
        'authorUid': 'a', 'author': {'username': 'tan'}, 'type': 'milestone', 'createdAt': 1790000000000,
        'taskName': 'Golf', 'milestoneHours': 20, 'totalHours': 21, 'audience': ['a'],
      });
      expect(oldMilestone, isA<MilestonePost>());
      expect(oldMilestone, isNot(isA<FinishedPost>()));
      oldMilestone as MilestonePost;
      expect((oldMilestone.milestoneHours, oldMilestone.days, oldMilestone.sessionCount), (20, null, null));
      expect(pageStatsLine(milestonePages(oldMilestone).first, oldMilestone), isNull);
      expect(ringFigureOf(oldMilestone), isNull);

      // A story-era milestone: `sessions` is its segments, and stays so.
      final story = Post.fromMap('m2', {
        'authorUid': 'a', 'author': {'username': 'tan'}, 'type': 'milestone', 'createdAt': finishDay,
        'taskName': 'Golf', 'milestoneHours': 40, 'totalHours': 40, 'audience': ['a'],
        'sessions': [{'at': 1, 'seconds': 3600, 'photo': true}], 'unit': 'session',
      }) as MilestonePost;
      expect(story.segments.length, 1);
      expect(story.hasStory, isTrue);
      expect(story.sessionCount, isNull);
    });

    test('a milestone posted from 123 carries its line; its ring still says its hours', () {
      final p = Post.fromMap('m', {
        'authorUid': 'a', 'author': {'username': 'tan'}, 'type': 'milestone', 'createdAt': finishDay,
        'taskName': 'Golf', 'milestoneHours': 20, 'totalHours': 20, 'audience': ['a'],
        'days': 34, 'sessionCount': 21,
      }) as MilestonePost;
      expect(pageStatsLine(const MilestonePage(MilestonePageKind.noPhoto), p), '34 days · 21 sessions');
      expect(pageTaskLine(const MilestonePage(MilestonePageKind.noPhoto), p), 'Golf');
      expect(ringFigureOf(p), isNull);
    });

    test('the words on a finished post: the title, the line, the ring; a photo page says the task', () {
      final p = Post.fromMap('f1', finishedDoc()) as FinishedPost;
      const cover = MilestonePage(MilestonePageKind.cover);
      const page = MilestonePage(MilestonePageKind.photo, photoIndex: 0);
      expect(pageTaskLine(cover, p), 'Finished The Hobbit');
      expect(pageStatsLine(cover, p), '12 days · 9 sessions · 14 photos');
      expect(ringFigureOf(p), '7h 43m');
      expect(pageTaskLine(page, p), 'The Hobbit');
      expect(pageStatsLine(page, p), isNull);
    });

    test('what a build before 123 makes of it: a session log of that task and that time', () {
      // Those builds take any type they do not know for a session, and
      // read these two fields. They are there, and they are true.
      final doc = finishedDoc();
      expect(doc['taskName'], 'The Hobbit');
      expect(doc['sessionSeconds'], doc['totalSeconds']);
    });
  });

  group('the share job', () {
    ShareJob job({int? finishedSeconds, int? days, int? sessionCount, int? photoCount, int? hours}) => ShareJob(
      postId: 'post-1',
      uid: 'me',
      type: PostType.milestone,
      taskId: 'hobbit',
      taskName: 'The Hobbit',
      sessionSeconds: 0,
      cumulativeSeconds: 27780,
      createdAtMs: 1000,
      milestoneHours: hours ?? (finishedSeconds == null ? 20 : 0),
      totalHours: 7,
      photos: const [ShareJobPhoto(id: 'hobbit_1', url: 'https://x/1.jpg', storagePath: 'p/1')],
      coverUrl: 'https://x/cover.jpg',
      coverStoragePath: 'p/cover',
      finishedSeconds: finishedSeconds,
      days: days,
      sessionCount: sessionCount,
      photoCount: photoCount,
    );
    const author = PostAuthor(username: 'tan', displayName: 'Tan');

    test('a finished job writes a finished post, whole', () {
      final j = job(finishedSeconds: 27780, days: 12, sessionCount: 9, photoCount: 14);
      expect(j.isFinished, isTrue);
      expect(j.isMilestone, isTrue, reason: 'every step of the job is a milestone\'s');
      expect(j.milestoneKey, 'hobbit|0');
      final doc = j.document('me', author, ['me', 'b']);
      expect(doc['type'], 'finished');
      expect(doc['taskName'], 'The Hobbit');
      expect(doc['totalSeconds'], 27780);
      expect(doc['sessionSeconds'], 27780);
      expect((doc['days'], doc['sessionCount'], doc['photoCount']), (12, 9, 14));
      expect(doc['coverUrl'], 'https://x/cover.jpg');
      expect(doc.containsKey('milestoneHours'), isFalse);
      expect(doc.containsKey('sessions'), isFalse);
      expect(doc['audience'], ['me', 'b']);
      // And reads back as what it is.
      final back = Post.fromMap('post-1', {...doc, 'createdAt': DateTime(2026, 12, 1)});
      expect(back, isA<FinishedPost>());
      expect((back as FinishedPost).photoCount, 14);
    });

    test('a milestone job carries the line from 123, and is otherwise the post it was', () {
      final with123 = job(days: 34, sessionCount: 21).document('me', author, ['me']);
      expect(with123['type'], 'milestone');
      expect((with123['days'], with123['sessionCount']), (34, 21));
      expect(with123['milestoneHours'], 20);
      expect(with123.containsKey('totalSeconds'), isFalse);
      expect(with123.containsKey('sessionSeconds'), isFalse);

      // A job with no such numbers — one begun on a build before 123 and
      // finished on this one — writes exactly the old document.
      final old = job().document('me', author, ['me']);
      expect(old.containsKey('days'), isFalse);
      expect(old.containsKey('sessionCount'), isFalse);
      expect(old.keys.toSet(), {
        'authorUid', 'author', 'type', 'createdAt', 'caption', 'photos', 'audience', 'likeCount',
        'commentCount', 'taskName', 'milestoneHours', 'totalHours', 'coverUrl', 'coverStoragePath',
      });
    });

    test('kept across a relaunch: a finished job is still one, an older record still is not', () {
      final j = job(finishedSeconds: 27780, days: 12, sessionCount: 9, photoCount: 14);
      final back = ShareJob.fromJson(Map<String, dynamic>.from(jsonDecode(jsonEncode(j.toJson())) as Map));
      expect((back.isFinished, back.finishedSeconds, back.days, back.sessionCount, back.photoCount), (true, 27780, 12, 9, 14));
      expect(back.copyWith(attempts: 2).isFinished, isTrue);

      final older = Map<String, dynamic>.from(jsonDecode(jsonEncode(job().toJson())) as Map)
        ..remove('finishedSeconds')
        ..remove('days');
      final read = ShareJob.fromJson(older);
      expect((read.isFinished, read.days, read.sessionCount), (false, null, null));
    });
  });

  group('the notice', () {
    test('parses, says "finished <task>", and opens the post', () {
      final n = AppNotification.fromMap('f1', {
        'type': 'finished', 'actorUid': 'a', 'actorHandle': 'tan', 'postId': 'f1', 'taskName': 'The Hobbit',
      })!;
      expect(n.type, NotificationType.finished);
      expect(n.hours, isNull);
      expect(rowText(NotificationRow(lead: n, others: 0, at: finishDay)), 'finished The Hobbit');
      expect(destinationOf(NotificationType.finished), NotificationDestination.post);
      expect(pushDestinationOf('finished'), PushDestination.post);
    });

    test('a milestone notice is what it was', () {
      final n = AppNotification.fromMap('m1', {
        'type': 'milestone', 'actorUid': 'a', 'actorHandle': 'tan', 'postId': 'm1', 'taskName': 'Golf', 'hours': 20,
      })!;
      expect(rowText(NotificationRow(lead: n, others: 0, at: finishDay)), 'reached 20 hours of Golf');
    });

    test('a kind this build does not know is left out, as an older build leaves this one out', () {
      expect(AppNotification.fromMap('x', {'type': 'something-later', 'actorUid': 'a'}), isNull);
      expect(pushDestinationOf('something-later'), isNull);
    });
  });

  // --- the Tasks list ------------------------------------------------------

  group('the Tasks list', () {
    Future<void> tapSelector(WidgetTester tester) async {
      await tester.tap(find.byType(TaskDropdown));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
    }

    late _Repo repo;
    late _Store store;
    late List<({Task task, FinishedStats stats, List<Photo> photos, DateTime? at})> shares;

    Future<void> open(
      WidgetTester tester, {
      double textScale = 1.0,
      Map<String, Map<String, dynamic>>? docs,
      _Store? finishedStore,
      bool noStore = false,
    }) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      repo = _Repo(docs ?? {
        'guitar': {'name': 'Guitar', 'secondsByDay': {'2026-11-29': 900}},
        'hobbit': hobbitDoc(),
      });
      store = finishedStore ?? _Store();
      shares = [];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            tasksRepositoryProvider.overrideWithValue(repo),
            sessionLogProvider.overrideWithValue(_Log(hobbitLog())),
            finishedStoreProvider.overrideWithValue(noStore ? null : store),
            finishClockProvider.overrideWithValue(() => finishDay),
            collageRecordsProvider.overrideWith((ref) async => const <Collage>[]),
            finishShareProvider.overrideWithValue((
              context,
              ref, {
              required task,
              required stats,
              required photos,
              finishedAt,
            }) async {
              shares.add((task: task, stats: stats, photos: photos, at: finishedAt));
              return false;
            }),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: const Scaffold(body: Center(child: TaskDropdown())),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tapSelector(tester);
    }

    ProviderContainer containerOf(WidgetTester tester) =>
        ProviderScope.containerOf(tester.element(find.byType(TaskDropdown)));

    Finder row(String name) => find.descendant(
      of: find.byType(SondrSwipeRow),
      matching: find.text(name, findRichText: true),
    );

    Finder tray(String label) => find
        .descendant(of: find.byType(SondrSwipeRow), matching: find.text(label).hitTestable())
        .hitTestable();

    Future<void> swipe(WidgetTester tester, String name) async {
      await tester.drag(row(name), const Offset(-200, 0));
      await tester.pumpAndSettle();
    }

    /// Swipe The Hobbit, tap Finish in its tray, and answer the sheet.
    Future<void> finishHobbit(WidgetTester tester, {bool confirm = true}) async {
      await swipe(tester, 'The Hobbit');
      await tester.tap(tray(kFinishLabel));
      await tester.pumpAndSettle();
      if (!confirm) return;
      await tester.tap(find.widgetWithText(BlurAnswer, kFinishLabel));
      await tester.pumpAndSettle();
    }

    testWidgets('swiping a task reveals Finish beside Archive, in that order', (tester) async {
      await open(tester);
      expect(tray(kFinishLabel), findsNothing);
      await swipe(tester, 'The Hobbit');
      expect(tray('Rename'), findsOneWidget);
      expect(tray(kFinishLabel), findsOneWidget);
      expect(tray('Archive'), findsOneWidget);
      final rename = tester.getRect(tray('Rename'));
      final finish = tester.getRect(tray(kFinishLabel));
      final archive = tester.getRect(tray('Archive'));
      expect(rename.right, lessThanOrEqualTo(finish.left + 0.5));
      expect(finish.right, lessThanOrEqualTo(archive.left + 0.5), reason: 'beside Archive, before it');
      expect(finish.center.dy, moreOrLessEquals(archive.center.dy, epsilon: 0.5));
      // The same word in the same voice as the tray's others.
      final a = tester.widget<Text>(tray('Archive')).style!;
      final f = tester.widget<Text>(tray(kFinishLabel)).style!;
      expect((f.fontSize, f.fontWeight, f.color), (a.fontSize, a.fontWeight, a.color));
    });

    testWidgets('Finish asks first, in the sheet\'s own words, with the task\'s own numbers', (tester) async {
      await open(tester);
      await finishHobbit(tester, confirm: false);
      expect(find.text('Finish The Hobbit?'), findsOneWidget);
      expect(
        find.text('7h 43m over 12 days. It moves to Finished, with its photos kept together.'),
        findsOneWidget,
      );
      expect(find.widgetWithText(BlurAnswer, 'Finish'), findsOneWidget);
      expect(find.text('Back').hitTestable(), findsOneWidget);
      // Nothing has happened yet.
      expect(containerOf(tester).read(finishedShelfProvider), isEmpty);
      expect(repo.saved, isEmpty);
    });

    testWidgets('Back finishes nothing', (tester) async {
      await open(tester);
      await finishHobbit(tester, confirm: false);
      await tester.tap(find.text('Back').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Finish The Hobbit?'), findsNothing);
      expect(containerOf(tester).read(finishedShelfProvider), isEmpty);
      expect(repo.saved, isEmpty);
      expect(store.saves, isEmpty);
      expect(shares, isEmpty);
    });

    testWidgets('Finish: the task moves after the active ones, its photos are kept together, and the share is offered', (tester) async {
      await open(tester);
      await finishHobbit(tester);

      final c = containerOf(tester);
      expect([for (final t in c.read(activeTasksProvider)) t.name], ['Guitar']);
      expect([for (final t in c.read(finishedShelfProvider)) t.name], ['The Hobbit']);
      final task = c.read(tasksProvider).value!.firstWhere((t) => t.id == 'hobbit');
      expect(task.finishedAt, finishDay);
      expect(task.secondsByDay, Task.fromMap('hobbit', hobbitDoc()).secondsByDay, reason: 'not a second moved');

      // The record: every photo the task has, oldest first, and the
      // numbers worked out from a task that predates all of this.
      expect(store.saves.length, 1);
      final save = store.saves.single;
      expect(save.photoIds, [for (var i = 0; i < 14; i++) hobbitPhoto(i).id]);
      expect(save.stats, const FinishedStats(totalSeconds: 27780, days: 12, sessions: 9, photos: 14));
      expect(save.at, finishDay);

      // Then the same review a milestone gets, with the same numbers.
      expect(shares.length, 1);
      expect(shares.single.stats, save.stats);
      expect(shares.single.photos.length, 14);
      expect(shares.single.task.finished, isTrue);
      expect(shares.single.at, finishDay);
    });

    testWidgets('the finished row: after the active tasks, its name lighter, its time lighter still, no bar', (tester) async {
      await open(tester);
      await finishHobbit(tester);

      final label = find.text('The Hobbit · 7h 43m', findRichText: true);
      expect(label, findsOneWidget);
      expect(tester.getTopLeft(row('Guitar')).dy, lessThan(tester.getTopLeft(label).dy));

      final tokens = GreyscaleTokens.of(tester.element(label));
      // find.text(findRichText:) lands on the RichText a Text builds; the
      // Text itself is the one just above it.
      final text = tester.widget<Text>(find.ancestor(of: label, matching: find.byType(Text)).first);
      expect(text.style!.color, tokens.textSecondary);
      final span = text.textSpan! as TextSpan;
      expect(span.text, 'The Hobbit');
      final time = span.children!.single as TextSpan;
      expect(time.text, ' · 7h 43m');
      expect(time.style!.color, tokens.textTertiary);
      expect(time.style!.fontWeight, FontWeight.w400);
      // An active task keeps the white it had.
      expect(
        tester.widget<Text>(find.ancestor(of: row('Guitar'), matching: find.byType(Text)).first).style!.color,
        tokens.textPrimary,
      );
    });

    // Build 124: finished is a whole white ring, never a place in a band.
    group('the finished ring', () {
      Color barFill(GreyscaleTokens t) => Color.lerp(t.ringTrack, t.ringFillInner, 0.35)!;

      /// The progress bars drawn inside [name]'s row: boxes in the bar's
      /// own tone.
      Iterable<ColoredBox> bars(WidgetTester tester, String name, {bool rich = false}) {
        final label = rich ? find.text(name, findRichText: true) : row(name);
        final pill = find.ancestor(of: label, matching: find.byType(ClipRRect)).first;
        final tokens = GreyscaleTokens.of(tester.element(label));
        return tester
            .widgetList<ColoredBox>(find.descendant(of: pill, matching: find.byType(ColoredBox)))
            .where((b) => b.color == barFill(tokens));
      }

      testWidgets('an active task fills by its place in the band, in grey, and wears no ring', (tester) async {
        await open(tester);
        expect(find.byKey(kTaskPillFinishedRingKey), findsNothing);
        expect(bars(tester, 'The Hobbit'), hasLength(1), reason: '7h 43m of 20h: a grey bar');
      });

      testWidgets('finished: the whole pill ringed in the completed white, and no bar toward 20 hours', (tester) async {
        await open(tester);
        await finishHobbit(tester);

        final ring = find.byKey(kTaskPillFinishedRingKey);
        expect(ring, findsOneWidget);
        final box = tester.widget<DecoratedBox>(ring);
        final tokens = GreyscaleTokens.of(tester.element(ring));
        expect(tokens.ringFillOuter, const Color(0xFFFAFAFA));
        final decoration = box.decoration as BoxDecoration;
        final border = decoration.border! as Border;
        expect(border.top.color, tokens.ringFillOuter);
        expect(border.isUniform, isTrue, reason: 'whole: every side, one weight');
        expect(border.top.width, closeTo(1.5 * figmaScale(tester.element(ring)), 0.001));
        expect(decoration.color, isNull, reason: 'white is the ring, never a fill');
        expect(box.position, DecorationPosition.foreground);
        // The ring is the pill's own edge.
        final label = find.text('The Hobbit · 7h 43m', findRichText: true);
        expect(find.ancestor(of: label, matching: ring), findsOneWidget);
        expect(bars(tester, 'The Hobbit · 7h 43m', rich: true), isEmpty);
        // Nobody else's pill changed.
        expect(find.ancestor(of: row('Guitar'), matching: ring), findsNothing);
        expect(bars(tester, 'Guitar'), hasLength(1));
      });

      testWidgets('picked up again: the ring goes and the grey bar is back where it was', (tester) async {
        await open(tester);
        final before = tester.getSize(find.byWidget(bars(tester, 'The Hobbit').single)).width;
        await finishHobbit(tester);
        await tester.tap(find.text('The Hobbit · 7h 43m', findRichText: true));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(BlurAnswer, kPickUpLabel));
        await tester.pumpAndSettle();

        expect(find.byKey(kTaskPillFinishedRingKey), findsNothing);
        final bar = bars(tester, 'The Hobbit');
        expect(bar, hasLength(1));
        expect(tester.getSize(find.byWidget(bar.single)).width, closeTo(before, 0.01));
      });

      testWidgets('a task from before the field existed is not finished: bar, no ring', (tester) async {
        await open(tester, docs: {
          'old': {'name': 'Old', 'secondsByDay': {'2026-01-02': 7200}},
        });
        expect(find.byKey(kTaskPillFinishedRingKey), findsNothing);
        expect(bars(tester, 'Old'), hasLength(1));
      });

      for (final ts in [0.824, 1.0, 1.235]) {
        testWidgets('at text size $ts: the ring is the pill, to the point, and the row sits where it sat', (tester) async {
          await open(tester, textScale: ts);
          await finishHobbit(tester);
          final ring = find.byKey(kTaskPillFinishedRingKey);
          final label = find.text('The Hobbit · 7h 43m', findRichText: true);
          final pill = find.ancestor(of: label, matching: find.byType(ClipRRect)).first;
          expect(tester.getRect(ring), tester.getRect(pill));
          // The same pill as the active one above it: same width, same
          // height, same left edge.
          final active = find.ancestor(of: row('Guitar'), matching: find.byType(ClipRRect)).first;
          expect(tester.getSize(pill), tester.getSize(active));
          expect(tester.getTopLeft(pill).dx, tester.getTopLeft(active).dx);
          expect(tester.takeException(), isNull);
        });
      }
    });

    testWidgets('a finished task cannot be started: tapping it offers to pick it up again', (tester) async {
      await open(tester);
      await finishHobbit(tester);

      await tester.tap(find.text('The Hobbit · 7h 43m', findRichText: true));
      await tester.pumpAndSettle();
      // The list is still open — the tap chose nothing — and it asks.
      expect(find.byType(TaskDropdown), findsOneWidget);
      expect(containerOf(tester).read(selectedTaskIdProvider), isNull);
      expect(find.text('Pick up The Hobbit again?'), findsOneWidget);
      expect(find.text(kPickUpBody), findsOneWidget);

      await tester.tap(find.widgetWithText(BlurAnswer, kPickUpLabel));
      await tester.pumpAndSettle();
      final c = containerOf(tester);
      expect([for (final t in c.read(activeTasksProvider)) t.name], ['Guitar', 'The Hobbit']);
      expect(c.read(finishedShelfProvider), isEmpty);
      expect(store.drops, ['hobbit']);
      // Back among the active ones, as it was: white, no time after it.
      expect(find.text('The Hobbit · 7h 43m', findRichText: true), findsNothing);
      expect(row('The Hobbit'), findsOneWidget);
    });

    testWidgets('Back on "Pick up again?" leaves it finished', (tester) async {
      await open(tester);
      await finishHobbit(tester);
      await tester.tap(find.text('The Hobbit · 7h 43m', findRichText: true));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Back').hitTestable());
      await tester.pumpAndSettle();
      expect([for (final t in containerOf(tester).read(finishedShelfProvider)) t.name], ['The Hobbit']);
      expect(store.drops, isEmpty);
    });

    testWidgets('a finished row offers Archive, and neither Rename nor Finish', (tester) async {
      await open(tester);
      await finishHobbit(tester);
      await swipe(tester, 'The Hobbit · 7h 43m');
      expect(tray('Archive'), findsOneWidget);
      expect(tray(kFinishLabel), findsNothing);
      expect(tray('Rename'), findsNothing);
    });

    testWidgets('finishing the chosen task lets go of it', (tester) async {
      await open(tester);
      await tester.tap(row('The Hobbit'));
      await tester.pumpAndSettle();
      expect(containerOf(tester).read(selectedTaskIdProvider), 'hobbit');
      await tapSelector(tester);
      await finishHobbit(tester);
      expect(containerOf(tester).read(selectedTaskIdProvider), isNull);
      expect(containerOf(tester).read(selectedTaskProvider), isNull);
    });

    testWidgets('shared the first time it was finished: finished again, it is not offered again', (tester) async {
      await open(
        tester,
        finishedStore: _Store(
          existing: Collage.fromMap({
            'taskId': 'hobbit', 'milestoneHours': 0, 'kind': 'finished', 'photoIds': ['hobbit_1'],
            'edited': false, 'postId': 'f1',
          }),
        ),
      );
      await finishHobbit(tester);
      expect(store.saves.length, 1, reason: 'the numbers are refreshed');
      expect(shares, isEmpty, reason: 'one post, not a second');
      expect([for (final t in containerOf(tester).read(finishedShelfProvider)) t.name], ['The Hobbit']);
    });

    testWidgets('a task with no photos still finishes, and is still offered to share', (tester) async {
      await open(tester, finishedStore: _Store(photoCount: 0));
      await finishHobbit(tester);
      expect(store.saves.single.photoIds, isEmpty);
      expect(store.saves.single.stats.photos, 0);
      expect(store.saves.single.stats.line, '12 days · 9 sessions');
      expect(shares.single.photos, isEmpty);
    });

    testWidgets('the record cannot be written (offline): the task is finished all the same', (tester) async {
      await open(tester, finishedStore: _Store()..failSave = true);
      await finishHobbit(tester);
      expect([for (final t in containerOf(tester).read(finishedShelfProvider)) t.name], ['The Hobbit']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no photo store at all (the local backend): finished, and nothing else asked of it', (tester) async {
      await open(tester, noStore: true);
      await finishHobbit(tester);
      expect([for (final t in containerOf(tester).read(finishedShelfProvider)) t.name], ['The Hobbit']);
      expect(shares, isEmpty);
    });

    testWidgets('a task with no time at all can be finished', (tester) async {
      await open(tester, docs: {'new': {'name': 'Knitting'}}, finishedStore: _Store(photoCount: 0));
      await tester.drag(row('Knitting'), const Offset(-200, 0));
      await tester.pumpAndSettle();
      await tester.tap(tray(kFinishLabel));
      await tester.pumpAndSettle();
      expect(find.text('Finish Knitting?'), findsOneWidget);
      expect(find.text('It moves to Finished, with its photos kept together.'), findsOneWidget);
      await tester.tap(find.widgetWithText(BlurAnswer, kFinishLabel));
      await tester.pumpAndSettle();
      expect(find.text('Knitting · 0m', findRichText: true), findsOneWidget);
      expect(store.saves.single.stats, const FinishedStats(totalSeconds: 0, days: 0, sessions: 0, photos: 0));
    });

    for (final ts in [0.824, 1.0, 1.235]) {
      testWidgets('at text size $ts: the sheet reads top to bottom, and the finished row fits its pill', (tester) async {
        await open(tester, textScale: ts);
        await finishHobbit(tester, confirm: false);

        final title = tester.getRect(find.text('Finish The Hobbit?'));
        final body = tester.getRect(
          find.text('7h 43m over 12 days. It moves to Finished, with its photos kept together.'),
        );
        final finish = tester.getRect(find.widgetWithText(BlurAnswer, kFinishLabel));
        final back = tester.getRect(find.text('Back').hitTestable());
        expect(title.bottom, lessThanOrEqualTo(body.top));
        expect(body.bottom, lessThanOrEqualTo(finish.top));
        expect(finish.bottom, lessThanOrEqualTo(back.top + 0.5));
        for (final r in [title, body, finish, back]) {
          expect(r.left, greaterThanOrEqualTo(0));
          expect(r.right, lessThanOrEqualTo(390));
          expect(r.bottom, lessThanOrEqualTo(844));
        }
        expect(tester.takeException(), isNull);

        await tester.tap(find.widgetWithText(BlurAnswer, kFinishLabel));
        await tester.pumpAndSettle();
        final label = find.text('The Hobbit · 7h 43m', findRichText: true);
        final pill = tester.getRect(find.ancestor(of: label, matching: find.byType(SondrSwipeRow)));
        final text = tester.getRect(label);
        expect(text.left, greaterThanOrEqualTo(pill.left));
        expect(text.right, lessThanOrEqualTo(pill.right));
        expect(text.top, greaterThanOrEqualTo(pill.top - 0.5));
        expect(text.bottom, lessThanOrEqualTo(pill.bottom + 0.5));
        // One line: as tall as an active row's name, whatever the size.
        expect(text.height, moreOrLessEquals(tester.getRect(row('Guitar')).height, epsilon: 0.5));
        expect(tester.takeException(), isNull);

        // And the question it answers to, at this size.
        await tester.tap(label);
        await tester.pumpAndSettle();
        final ask = tester.getRect(find.text('Pick up The Hobbit again?'));
        final why = tester.getRect(find.text(kPickUpBody));
        final yes = tester.getRect(find.widgetWithText(BlurAnswer, kPickUpLabel));
        expect(ask.bottom, lessThanOrEqualTo(why.top));
        expect(why.bottom, lessThanOrEqualTo(yes.top));
        expect(ask.right, lessThanOrEqualTo(390));
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('the task pickers', () {
    Future<void> openPicker(WidgetTester tester, {double textScale = 1.0}) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final repo = _Repo({
        'guitar': {'name': 'Guitar', 'secondsByDay': {'2026-11-29': 900}},
        'hobbit': {...hobbitDoc(), 'finishedAt': finishDay.millisecondsSinceEpoch},
        'spanish': {'name': 'Spanish', 'secondsByDay': {'2026-10-01': 60}, 'archived': true},
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [tasksRepositoryProvider.overrideWithValue(repo)],
          child: MaterialApp(
            theme: AppTheme.dark(),
            builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: Consumer(
              builder: (context, ref, _) {
                ref.watch(tasksProvider);
                return Scaffold(
                  body: TextButton(
                    onPressed: () => showTaskChoiceSheet(
                      context,
                      ref,
                      title: 'Choose a task',
                      current: null,
                      onChanged: (_) {},
                    ),
                    child: const Text('open'),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    for (final ts in [0.824, 1.0, 1.235]) {
      testWidgets('at text size $ts: active, then finished with its time, then archived', (tester) async {
        await openPicker(tester, textScale: ts);
        final guitar = find.text('Guitar');
        final hobbit = find.text('The Hobbit · 7h 43m', findRichText: true);
        final spanish = find.text('Spanish');
        expect(hobbit, findsOneWidget);
        expect(tester.getRect(guitar).bottom, lessThanOrEqualTo(tester.getRect(hobbit).top));
        expect(tester.getRect(hobbit).bottom, lessThanOrEqualTo(tester.getRect(spanish).top));

        final tokens = GreyscaleTokens.of(tester.element(hobbit));
        expect(tester.widget<Text>(guitar).style!.color, tokens.textPrimary);
        final text = tester.widget<Text>(find.ancestor(of: hobbit, matching: find.byType(Text)).first);
        expect(text.style!.color, tokens.textSecondary);
        final time = (text.textSpan! as TextSpan).children!.single as TextSpan;
        expect(time.style!.color, tokens.textTertiary);
        expect(tester.widget<Text>(spanish).style!.color, tokens.textTertiary);
        expect(tester.getRect(hobbit).right, lessThanOrEqualTo(390));
        expect(tester.takeException(), isNull);
      });
    }
  });

  // --- the card ------------------------------------------------------------

  group('the finished post\'s card', () {
    late ImageProvider Function(String) factoryBefore;
    setUp(() {
      factoryBefore = photoImageProviderFactory;
      photoImageProviderFactory = (_) => MemoryImage(tinyPng);
    });
    tearDown(() => photoImageProviderFactory = factoryBefore);

    const tan = PostAuthor(username: 'tansilver', displayName: 'Tan');
    PostPhoto photo(String id) => PostPhoto(url: 'https://x/$id.jpg', storagePath: id);

    FinishedPost finished({int photos = 4, int seconds = 27780, String task = 'The Hobbit'}) => FinishedPost(
      id: 'f1',
      authorUid: 'tan-uid',
      author: tan,
      createdAt: finishDay,
      caption: null,
      photos: [for (var i = 0; i < photos; i++) photo('$i')],
      taskName: task,
      totalSeconds: seconds,
      days: 12,
      sessionCount: 9,
      photoCount: 14,
    );

    Future<void> pump(WidgetTester tester, MilestonePost p, {double textScale = 1.0}) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUidProvider.overrideWithValue('me'),
            milestoneHintsProvider.overrideWithValue(
              MemoryMilestoneHints(const MilestoneHintState(tapped: true)),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: Scaffold(
              body: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [MilestoneCard(post: p), const SizedBox(height: 1200)],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    Finder frame() => find.byType(AspectRatio).first;

    testWidgets('a white ring with the whole time, and no "hours" under it', (tester) async {
      await pump(tester, finished());
      final centre = tester.widget<MilestoneRingCentre>(find.byType(MilestoneRingCentre));
      expect(centre.figure, '7h 43m');
      expect(centre.unit, isEmpty);
      expect(find.text('7h 43m'), findsOneWidget);
      expect(find.text('hours'), findsNothing);
      expect(find.text('0'), findsNothing, reason: 'never "0 hours"');
      // The ring is the milestone's own, in the milestone's own place.
      expect(find.byType(MilestoneRing), findsOneWidget);
    });

    testWidgets('the title and the line, over the actions', (tester) async {
      await pump(tester, finished());
      expect(find.text('Finished The Hobbit'), findsOneWidget);
      expect(find.text('12 days · 9 sessions · 14 photos'), findsOneWidget);
      final title = tester.getRect(find.byKey(kMilestoneTitleKey));
      final line = tester.getRect(find.byKey(kMilestoneStatsKey));
      final like = tester.getRect(find.text('Like'));
      expect(title.bottom, lessThanOrEqualTo(line.top));
      expect(line.bottom, lessThanOrEqualTo(like.top));
      expect(title.left, line.left);
      // The line is the supporting size, white on the photo.
      final style = tester.widget<Text>(find.byKey(kMilestoneStatsKey)).style!;
      expect(style.fontSize, 13);
    });

    testWidgets('with no photos: the ring on the plain frame, the same words', (tester) async {
      await pump(tester, finished(photos: 0));
      expect(find.text('7h 43m'), findsOneWidget);
      expect(find.text('hours'), findsNothing);
      expect(find.text('Finished The Hobbit'), findsOneWidget);
    });

    testWidgets('a photo page says the task, and carries no line', (tester) async {
      await pump(tester, finished());
      final r = tester.getRect(frame());
      await tester.tapAt(Offset(r.left + r.width * 0.9, r.center.dy));
      await tester.pump();
      expect(find.text('The Hobbit'), findsOneWidget);
      expect(find.text('Finished The Hobbit'), findsNothing);
      expect(find.byKey(kMilestoneStatsKey), findsNothing);
    });

    testWidgets('a long total is scaled to the ring, not clipped or wrapped', (tester) async {
      await pump(tester, finished(seconds: 1234 * 3600 + 56 * 60));
      final text = find.text('1234h 56m');
      expect(text, findsOneWidget);
      final ring = tester.getRect(find.byType(MilestoneRing));
      final figure = tester.getRect(find.ancestor(of: text, matching: find.byType(FittedBox)).first);
      expect(figure.left, greaterThanOrEqualTo(ring.left));
      expect(figure.right, lessThanOrEqualTo(ring.right));
      expect(tester.takeException(), isNull);
    });

    testWidgets('an old milestone post draws as it always did: its hours, its task, no line', (tester) async {
      await pump(
        tester,
        MilestonePost(
          id: 'm1', authorUid: 'tan-uid', author: tan, createdAt: finishDay, caption: null,
          photos: [photo('a'), photo('b')], taskName: 'Spanish', milestoneHours: 20, totalHours: 20,
        ),
      );
      final centre = tester.widget<MilestoneRingCentre>(find.byType(MilestoneRingCentre));
      expect((centre.figure, centre.unit), ('20', 'hours'));
      expect(find.text('Spanish'), findsOneWidget);
      expect(find.byKey(kMilestoneStatsKey), findsNothing);
    });

    testWidgets('a milestone posted from 123 gains the line under its task', (tester) async {
      await pump(
        tester,
        MilestonePost(
          id: 'm1', authorUid: 'tan-uid', author: tan, createdAt: finishDay, caption: null,
          photos: [photo('a'), photo('b')], taskName: 'Spanish', milestoneHours: 20, totalHours: 20,
          days: 34, sessionCount: 21,
        ),
      );
      expect(find.text('Spanish'), findsOneWidget);
      expect(find.text('34 days · 21 sessions'), findsOneWidget);
      expect(tester.widget<MilestoneRingCentre>(find.byType(MilestoneRingCentre)).figure, '20');
    });

    for (final ts in [0.824, 1.0, 1.235]) {
      testWidgets('at text size $ts: nothing overlaps, everything inside the card', (tester) async {
        await pump(tester, finished(task: 'The Fellowship of the Ring, again'), textScale: ts);
        final card = tester.getRect(frame());
        final title = tester.getRect(find.byKey(kMilestoneTitleKey));
        final line = tester.getRect(find.byKey(kMilestoneStatsKey));
        final like = tester.getRect(find.text('Like'));
        final ring = tester.getRect(find.byType(MilestoneRing));
        expect(ring.bottom, lessThanOrEqualTo(title.top), reason: 'the ring clears the words');
        expect(title.bottom, lessThanOrEqualTo(line.top));
        expect(line.bottom, lessThanOrEqualTo(like.top));
        for (final r in [title, line, like, ring]) {
          expect(r.left, greaterThanOrEqualTo(card.left));
          expect(r.right, lessThanOrEqualTo(card.right));
          expect(r.bottom, lessThanOrEqualTo(card.bottom));
        }
        // One line each, however long the task's name.
        expect(tester.getSize(find.byKey(kMilestoneTitleKey)).height, lessThan(15 * ts * 1.6));
        expect(tester.takeException(), isNull);
      });
    }
  });

  // --- the share review ----------------------------------------------------

  group('the share review, for a finished task', () {
    late ImageProvider Function(String) factoryBefore;
    setUp(() {
      factoryBefore = photoImageProviderFactory;
      photoImageProviderFactory = (_) => MemoryImage(tinyPng);
    });
    tearDown(() => photoImageProviderFactory = factoryBefore);

    const stats = FinishedStats(totalSeconds: 27780, days: 12, sessions: 9, photos: 14);

    Future<List<Object?>> push(WidgetTester tester, Widget screen, {double textScale = 1.0}) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
      addTearDown(tester.view.reset);
      final result = <Object?>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUidProvider.overrideWithValue('me'),
            milestoneHintsProvider.overrideWithValue(
              MemoryMilestoneHints(const MilestoneHintState(tapped: true)),
            ),
          ],
          child: MaterialApp(
            key: UniqueKey(),
            theme: AppTheme.dark(),
            builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async => result.add(
                  await Navigator.of(context).push<Object?>(MaterialPageRoute(builder: (_) => screen)),
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      return result;
    }

    List<ArrangeEntry> entries(int n) => [
      for (var i = 0; i < n; i++)
        ArrangeEntry(id: hobbitPhoto(i).id, image: MemoryImage(tinyPng), photo: hobbitPhoto(i)),
    ];

    testWidgets('Arrange: the ring says the whole time, and the way out is "Not now", unasked', (tester) async {
      final result = await push(
        tester,
        MilestoneArrangeScreen(entries: entries(3), milestoneHours: 0, figure: stats.ring),
      );
      expect(find.text('7h 43m'), findsOneWidget);
      expect(find.text('hours'), findsNothing);
      expect(find.text(kNotNowLabel), findsOneWidget);
      expect(find.text('Keep'), findsNothing);
      expect(find.text('Retake'), findsNothing);
      await tester.tap(find.text(kNotNowLabel));
      await tester.pumpAndSettle();
      // Straight out: there is nothing here to keep, so no "Keep it
      // private?" is asked.
      expect(find.text(kKeepTitle), findsNothing);
      expect((result.single as ArrangeOutcome).kind, ArrangeOutcomeKind.kept);
    });

    testWidgets('a milestone\'s Arrange is what it was: its hours, and Keep', (tester) async {
      await push(tester, MilestoneArrangeScreen(entries: entries(3), milestoneHours: 20));
      expect(find.text('Keep'), findsOneWidget);
      expect(find.text(kNotNowLabel), findsNothing);
    });

    for (final ts in [0.824, 1.0, 1.235]) {
      testWidgets('at text size $ts: the final look shows the post as it will be, and asks — Share, or Not now', (tester) async {
        var sharedWith = <String?>[];
        final result = await push(
          tester,
          MilestoneFinalLookScreen(
            photos: const [
              PostPhoto(url: 'https://x/a.jpg', storagePath: ''),
              PostPhoto(url: 'https://x/b.jpg', storagePath: ''),
            ],
            milestoneHours: 0,
            taskName: 'The Hobbit',
            handle: 'tansilver',
            finished: stats,
            onShare: (ref, caption) async {
              sharedWith.add(caption);
              return true;
            },
          ),
          textScale: ts,
        );
        expect(find.text('Finished The Hobbit'), findsOneWidget);
        expect(find.text('12 days · 9 sessions · 14 photos'), findsOneWidget);
        expect(find.text('7h 43m'), findsOneWidget);
        expect(find.text('Share'), findsOneWidget);
        expect(find.text(kNotNowLabel), findsOneWidget);
        expect(find.text('Keep'), findsNothing);
        final share = tester.getRect(find.text('Share'));
        final notNow = tester.getRect(find.text(kNotNowLabel));
        expect(share.bottom, lessThanOrEqualTo(notNow.top));
        expect(notNow.bottom, lessThanOrEqualTo(844));
        expect(tester.takeException(), isNull);
        // Nothing is posted until Share is tapped.
        expect(sharedWith, isEmpty);

        await tester.tap(find.text(kNotNowLabel));
        await tester.pumpAndSettle();
        expect(sharedWith, isEmpty, reason: 'Not now posts nothing');
        expect((result.single as FinalLookOutcome).kind, FinalLookOutcomeKind.kept);
      });
    }

    testWidgets('Share is what posts it', (tester) async {
      var shared = 0;
      final result = await push(
        tester,
        MilestoneFinalLookScreen(
          photos: const [PostPhoto(url: 'https://x/a.jpg', storagePath: '')],
          milestoneHours: 0,
          taskName: 'The Hobbit',
          handle: 'tansilver',
          finished: stats,
          onShare: (ref, caption) async {
            shared++;
            return true;
          },
        ),
      );
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      expect(shared, 1);
      expect((result.single as FinalLookOutcome).kind, FinalLookOutcomeKind.shared);
    });

    testWidgets('a milestone\'s final look keeps Keep, and gains its line from 123', (tester) async {
      await push(
        tester,
        MilestoneFinalLookScreen(
          photos: const [
            PostPhoto(url: 'https://x/a.jpg', storagePath: ''),
            PostPhoto(url: 'https://x/b.jpg', storagePath: ''),
          ],
          milestoneHours: 20,
          taskName: 'Spanish',
          handle: 'tansilver',
          segments: const [PostSegment(at: 1, seconds: 3600, photo: true)],
          unit: SegmentUnit.session,
          days: 34,
          sessionCount: 21,
        ),
      );
      expect(find.text('Keep'), findsOneWidget);
      expect(find.text(kNotNowLabel), findsNothing);
      expect(find.text('34 days · 21 sessions'), findsOneWidget);
      expect(find.text('Spanish'), findsOneWidget);
    });
  });
}
