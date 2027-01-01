import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/core/theme/spacing.dart';
import 'package:sondr/core/utils/figma_scale.dart';
import 'package:sondr/features/feed/widgets/session_card.dart';
import 'package:sondr/features/photos/capture_review_screen.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/models/collage.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/share_review_scaffold.dart';
import 'package:sondr/features/tasks/finish_task.dart';
import 'package:sondr/features/tasks/finished.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/session_log.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/shared/blur_sheet.dart';
import 'package:sondr/shared/sondr_action.dart';

/// "Finish (task)" after a session (build 124): at the top left of the
/// session's review, on Retake's line, laid over the page so that nothing
/// else on it is placed differently for its being there.

const _phones = <(String, Size, double, double)>[
  ('SE 1st gen', Size(320, 568), 20, 0),
  ('SE 3rd gen', Size(375, 667), 20, 0),
  ('13 Pro', Size(390, 844), 47, 34),
];
const _sizes = [0.824, 1.0, 1.235];

final _day = DateTime(2026, 12, 1, 22, 15);

const _spanish = Task(
  id: 'spanish',
  name: 'Spanish',
  secondsByDay: {'2026-11-20': 3600, '2026-12-01': 4800},
);

class _Repo implements TasksRepository {
  _Repo(this.tasks);
  List<Task> tasks;
  final List<Task> saved = [];
  @override
  Future<List<Task>> fetchAll() async => List.unmodifiable(tasks);
  @override
  Future<Task> create(String name) async => Task(id: 'n', name: name);
  @override
  Future<void> save(Task task) async {
    saved.add(task);
    tasks = [for (final t in tasks) t.id == task.id ? task : t];
  }

  @override
  Future<void> rename(String taskId, String name) async {}
  @override
  Future<void> delete(String taskId) async {}
}

class _Log implements SessionLog {
  @override
  Future<void> record(SessionRecord session) async {}
  @override
  Future<List<SessionRecord>> forTask(String taskId) async => const [];
}

/// The photo store, with what has been kept so far: the order of events
/// is the point.
class _Store implements FinishedStore {
  _Store(this.events);
  final List<String> events;
  int kept = 0;
  final List<List<String>> saves = [];
  @override
  Future<List<Photo>> photos(String taskId) async => [
    for (var i = 0; i < kept; i++)
      Photo(
        taskId: taskId,
        taskName: 'Spanish',
        dayKey: '2026-12-01',
        timestamp: 1000 + i,
        sessionSeconds: 4800,
        photoUrl: 'https://x/$i.jpg',
        storagePath: 'users/me/photos/$i.jpg',
      ),
  ];
  @override
  Future<Collage?> moment(String taskId) async => null;
  @override
  Future<void> save(
    Task task, {
    required List<String> photoIds,
    required FinishedStats stats,
    required DateTime finishedAt,
  }) async {
    events.add('record:${photoIds.length}');
    saves.add(photoIds);
  }

  @override
  Future<void> drop(String taskId) async {}
}

void main() {
  late List<String> events;
  late _Repo repo;
  late _Store store;
  late List<ReviewOutcome?> popped;
  late bool keepWorks;

  Future<void> open(
    WidgetTester tester, {
    (String, Size, double, double) phone = const ('13 Pro', Size(390, 844), 47, 34),
    double textScale = 1.0,
    Task? finish = _spanish,
    bool canRetake = true,
    bool withShot = true,
    ShareState share = ShareState.allowed,
  }) async {
    final (_, size, top, bottom) = phone;
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3.0;
    tester.view.padding = FakeViewPadding(top: top * 3, bottom: bottom * 3);
    addTearDown(tester.view.reset);
    events = [];
    popped = [];
    keepWorks = true;
    repo = _Repo([_spanish]);
    store = _Store(events);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          tasksRepositoryProvider.overrideWithValue(repo),
          sessionLogProvider.overrideWithValue(_Log()),
          finishedStoreProvider.overrideWithValue(store),
          finishClockProvider.overrideWithValue(() => _day),
          collageRecordsProvider.overrideWith((ref) async => const <Collage>[]),
          finishShareProvider.overrideWithValue((
            context,
            ref, {
            required task,
            required stats,
            required photos,
            finishedAt,
          }) async {
            events.add('share:${photos.length}');
            return false;
          }),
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
              onPressed: () async {
                popped.add(await Navigator.of(context).push<ReviewOutcome>(
                  MaterialPageRoute(
                    builder: (_) => CaptureReviewScreen(
                      shotUrl: withShot ? 'assets/mock/sample1.jpg' : null,
                      taskName: 'Spanish',
                      sessionSeconds: 4800,
                      bandSeconds: 36000,
                      handle: 'cass',
                      share: share,
                      canRetake: canRetake,
                      finish: finish,
                      onKeep: (ref) async {
                        events.add('keep');
                        if (keepWorks) store.kept++;
                        return keepWorks;
                      },
                    ),
                  ),
                ));
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Finder corner() => find.byKey(kShareReviewCornerKey);
  Finder cornerText() => find.descendant(of: corner(), matching: find.byType(Text));
  Finder action(String label) => find.widgetWithText(SondrAction, label);

  /// Where everything that was already on the screen is.
  Map<String, Rect> places(WidgetTester tester) => {
    // The one that is drawn and tapped: the corner's layer keeps a copy of
    // its width clear, unseen and untappable.
    'Retake': tester.getRect(find.text('Retake').hitTestable()),
    'Retake action': tester.getRect(action('Retake').hitTestable()),
    'card': tester.getRect(find.byType(SessionCard)),
    if (find.byKey(kShareReviewCaptionKey).evaluate().isNotEmpty)
      'caption': tester.getRect(find.byKey(kShareReviewCaptionKey)),
    if (find.text('Share').evaluate().isNotEmpty) 'Share': tester.getRect(find.text('Share')),
    if (find.text('Create an account to share').evaluate().isNotEmpty)
      'locked': tester.getRect(find.text('Create an account to share')),
    'Keep': tester.getRect(find.text('Keep')),
    'Keep action': tester.getRect(action('Keep')),
  };

  group('when it is offered', () {
    test('a task with a minute or more in all, not finished already', () {
      expect(finishableAfterSession(null), isNull);
      expect(finishableAfterSession(const Task(id: 't', name: 'T')), isNull);
      expect(
        finishableAfterSession(const Task(id: 't', name: 'T', secondsByDay: {'2026-12-01': 59})),
        isNull,
      );
      const minute = Task(id: 't', name: 'T', secondsByDay: {'2026-11-30': 20, '2026-12-01': 40});
      expect(finishableAfterSession(minute), same(minute));
      expect(finishableAfterSession(_spanish.finishedAs(_day)), isNull);
      expect(finishAfterSessionLabel('The Hobbit'), 'Finish The Hobbit');
    });

    testWidgets('no task to finish: nothing at the top left', (tester) async {
      await open(tester, finish: null);
      expect(corner(), findsNothing);
      expect(find.textContaining('Finish'), findsNothing);
    });

    testWidgets('a photo shared later, from Profile, has no camera behind it and no Finish', (tester) async {
      await open(tester, canRetake: false);
      expect(corner(), findsNothing);
      expect(find.text('Retake'), findsNothing);
    });

    testWidgets('a guest is offered it as in Tasks; so is a session whose camera was skipped', (tester) async {
      await open(tester, share: ShareState.guest);
      expect(cornerText(), findsOneWidget);
      await open(tester, withShot: false);
      expect(cornerText(), findsOneWidget);
    });
  });

  group('where it is, and that nothing else moved', () {
    for (final phone in _phones) {
      for (final ts in _sizes) {
        testWidgets('${phone.$1} at $ts', (tester) async {
          await open(tester, phone: phone, textScale: ts, finish: null);
          final before = places(tester);
          await open(tester, phone: phone, textScale: ts);
          final after = places(tester);
          expect(after.keys, before.keys);
          for (final k in before.keys) {
            expect(after[k], before[k], reason: '$k moved');
          }

          final context = tester.element(corner());
          final scale = figmaScale(context);
          final tokens = GreyscaleTokens.of(context);
          final text = tester.widget<Text>(cornerText());
          expect(text.data, 'Finish Spanish');
          expect(text.style!.fontSize, 13 * scale);
          expect(text.style!.fontWeight, FontWeight.w400);
          expect(text.style!.color, tokens.textTertiary);
          expect(text.maxLines, 1);

          final word = tester.getRect(cornerText());
          final retake = after['Retake']!;
          final retakeAction = after['Retake action']!;
          final area = tester.getRect(corner());
          // From the gutter, on Retake's line.
          expect(word.left, closeTo(kShareReviewGutter, 0.01));
          expect(word.center.dy, closeTo(retake.center.dy, 0.5));
          // 44 to tap, all of it on the screen, none of it Retake's.
          expect(area.height, greaterThanOrEqualTo(kCornerTapHeight - 0.01));
          expect(area.width, greaterThanOrEqualTo(kCornerTapHeight - 0.01));
          expect(area.left, 0);
          expect(area.top, greaterThanOrEqualTo(phone.$3));
          expect(area.center.dy, closeTo(retake.center.dy, 0.5));
          expect(area.right, lessThanOrEqualTo(retakeAction.left - kSpacingBase * scale + 0.01));
          // ignore: avoid_print
          print(
            'F124 | ${phone.$1} | $ts | Finish ${word.left.toStringAsFixed(0)}–${word.right.toStringAsFixed(0)} '
            'y ${word.center.dy.toStringAsFixed(1)} | Retake ${retake.left.toStringAsFixed(0)}–${retake.right.toStringAsFixed(0)} '
            'y ${retake.center.dy.toStringAsFixed(1)} | tap ${area.top.toStringAsFixed(0)}–${area.bottom.toStringAsFixed(0)} | '
            'card top ${after['card']!.top.toStringAsFixed(0)} | Keep ${after['Keep']!.top.toStringAsFixed(0)} | moved: none',
          );
        });

        testWidgets('${phone.$1} at $ts: a long name is one line, cut short before Retake', (tester) async {
          const long = Task(
            id: 'spanish',
            name: 'Reading every one of the collected letters of somebody very wordy indeed',
            secondsByDay: {'2026-12-01': 4800},
          );
          await open(tester, phone: phone, textScale: ts, finish: null);
          final before = places(tester);
          await open(tester, phone: phone, textScale: ts);
          final oneLine = tester.getRect(cornerText()).height;
          await open(tester, phone: phone, textScale: ts, finish: long);
          final after = places(tester);
          for (final k in before.keys) {
            expect(after[k], before[k], reason: '$k moved');
          }
          final scale = figmaScale(tester.element(corner()));
          final word = tester.getRect(cornerText());
          expect(tester.widget<Text>(cornerText()).overflow, TextOverflow.ellipsis);
          expect(word.height, closeTo(oneLine, 0.01));
          expect(word.right, lessThanOrEqualTo(after['Retake action']!.left - kSpacingBase * scale + 0.01));
          expect(tester.takeException(), isNull);
          // Retake is still Retake's to tap.
          await tester.tap(find.text('Retake').hitTestable());
          await tester.pumpAndSettle();
          expect(popped.single, ReviewOutcome.retake);
        });
      }
    }
  });

  group('tapped', () {
    for (final ts in _sizes) {
      testWidgets('at $ts: the question, as from Tasks; Back leaves the review exactly as it was', (tester) async {
        await open(tester, textScale: ts);
        final before = places(tester);
        await tester.tap(corner());
        await tester.pumpAndSettle();
        expect(find.text('Finish Spanish?'), findsOneWidget);
        expect(
          find.text('2h 20m over 12 days. It moves to Finished, with its photos kept together.'),
          findsOneWidget,
        );
        // Nothing is kept or written for the asking.
        expect(events, isEmpty);
        await tester.tap(find.text('Back'));
        await tester.pumpAndSettle();
        expect(find.byType(CaptureReviewScreen), findsOneWidget);
        expect(places(tester), before);
        expect(events, isEmpty);
        expect(repo.saved, isEmpty);
        expect(popped, isEmpty);
        // And Keep still keeps, once.
        await tester.tap(find.text('Keep'));
        await tester.pumpAndSettle();
        expect(events, ['keep']);
        expect(popped.single, ReviewOutcome.kept);
      });
    }

    testWidgets('Finish: the photo kept first, then the task finished with it among its photos, then the share review; the session is over, kept', (tester) async {
      await open(tester);
      await tester.tap(corner());
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(BlurAnswer, kFinishLabel));
      await tester.pumpAndSettle();
      expect(events, ['keep', 'record:1', 'share:1']);
      expect(repo.saved.single.finishedAt, _day);
      expect(repo.saved.single.totalSeconds, _spanish.totalSeconds);
      expect(find.byType(CaptureReviewScreen), findsNothing);
      expect(popped.single, ReviewOutcome.kept);
    });

    testWidgets('the photo could not be kept: the task is not finished, the screen says so, and Keep can be tried again', (tester) async {
      await open(tester);
      keepWorks = false;
      await tester.tap(corner());
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(BlurAnswer, kFinishLabel));
      await tester.pumpAndSettle();
      expect(events, ['keep']);
      expect(repo.saved, isEmpty);
      expect(find.byType(CaptureReviewScreen), findsOneWidget);
      expect(find.text('Couldn’t save the photo. Please try again.'), findsOneWidget);
      expect(popped, isEmpty);
      keepWorks = true;
      await tester.tap(find.text('Keep'));
      await tester.pumpAndSettle();
      expect(events, ['keep', 'keep']);
      expect(popped.single, ReviewOutcome.kept);
    });

    testWidgets('a session whose camera was skipped finishes with no photo of its own', (tester) async {
      await open(tester, withShot: false);
      await tester.tap(corner());
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(BlurAnswer, kFinishLabel));
      await tester.pumpAndSettle();
      expect(repo.saved.single.finishedAt, _day);
      expect(popped.single, ReviewOutcome.kept);
    });
  });
}
