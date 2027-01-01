import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/features/feed/widgets/milestone_ring.dart';
import 'package:sondr/features/photos/your_work_screen.dart';
import 'package:sondr/features/profile/profile_providers.dart';
import 'package:sondr/features/profile/public_profile.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';

/// Build 124 — finished is a whole white ring, never a place in a band.
///
/// A finished task is not on its way to a milestone: it is left out of
/// "to your next milestone" and of the hero ring's choice of task (mine
/// and the one published for friends), and wherever its own ring is drawn
/// — its Profile tile, its post — that ring is whole and white. The Tasks
/// list's pill is in finished_task_test.dart, with the list.
class _Fixed extends TasksController {
  _Fixed(this.tasks);
  final List<Task> tasks;
  @override
  Future<List<Task>> build() async => tasks;
}

Task task(String id, double hours, {DateTime? finishedAt, bool archived = false}) => Task.fromMap(id, {
  'name': id,
  'secondsByDay': {'2026-11-01': (hours * 3600).round()},
  'archived': archived,
  if (finishedAt != null) 'finishedAt': finishedAt.millisecondsSinceEpoch,
});

final done = DateTime(2026, 12, 1, 18);

Future<ProviderContainer> containerWith(List<Task> tasks) async {
  final c = ProviderContainer(overrides: [tasksProvider.overrideWith(() => _Fixed(tasks))]);
  addTearDown(c.dispose);
  await c.read(tasksProvider.future);
  return c;
}

void main() {
  group('"to your next milestone" and the hero ring: a finished task is not in the running', () {
    test('the task nearest its milestone is chosen, as ever, when none is finished', () async {
      final c = await containerWith([task('guitar', 5), task('hobbit', 19)]);
      final next = c.read(nextMilestoneProvider)!;
      expect(next.task.id, 'hobbit');
      expect(next.progress, closeTo(19 / 20, 1e-9));
      expect(next.secondsRemaining, 3600);
    });

    test('that task, finished: the next nearest is chosen, and the countdown is its own', () async {
      final c = await containerWith([task('guitar', 5), task('hobbit', 19, finishedAt: done)]);
      final next = c.read(nextMilestoneProvider)!;
      expect(next.task.id, 'guitar');
      expect(next.progress, closeTo(5 / 20, 1e-9));
      expect(next.secondsRemaining, 15 * 3600);
    });

    test('picked up again, it is back in the running', () async {
      final c = await containerWith([task('guitar', 5), task('hobbit', 19, finishedAt: done).finishedAs(null)]);
      expect(c.read(nextMilestoneProvider)!.task.id, 'hobbit');
    });

    test('every task finished: nothing to climb — no countdown, and the hero ring is the empty track', () async {
      final c = await containerWith([
        task('guitar', 5, finishedAt: done),
        task('hobbit', 19, finishedAt: done),
      ]);
      expect(c.read(nextMilestoneProvider), isNull, reason: 'Profile says "No task in progress." and draws progress 0');
    });

    test('a task from before the field existed is in the running as it always was', () async {
      final old = Task.fromMap('old', {'name': 'Old', 'secondsByDay': {'2026-01-02': 10 * 3600}});
      expect(old.finished, isFalse);
      final c = await containerWith([old]);
      expect(c.read(nextMilestoneProvider)!.task.id, 'old');
    });

    test('the ring published for friends follows the same rule', () {
      expect(ringProgressOf([task('guitar', 5), task('hobbit', 19)]), 0.95);
      expect(ringProgressOf([task('guitar', 5), task('hobbit', 19, finishedAt: done)]), 0.25);
      expect(ringProgressOf([task('hobbit', 19, finishedAt: done)]), 0);
      expect(ringProgressOf([task('hobbit', 19, finishedAt: done).finishedAs(null)]), 0.95);
      // Archived was already out; both at once is out too.
      expect(ringProgressOf([task('hobbit', 19, finishedAt: done, archived: true)]), 0);
    });

    test('finishing takes nothing off the hours or the milestones reached', () async {
      final c = await containerWith([task('hobbit', 45, finishedAt: done)]);
      expect(c.read(milestonesReachedProvider), 2);
      expect(wholeHoursOf(c.read(tasksProvider).value!), 45);
    });
  });

  group('the ring a finished moment wears is whole and white', () {
    Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
      MaterialApp(theme: AppTheme.dark(), home: Scaffold(body: Center(child: child))),
    );

    testWidgets('the completed colour is #FAFAFA, from the tokens', (tester) async {
      await pump(tester, const SizedBox());
      final tokens = GreyscaleTokens.of(tester.element(find.byType(SizedBox).first));
      expect(tokens.ringFillOuter, const Color(0xFFFAFAFA));
    });

    testWidgets('on a finished post (and a milestone): one whole band in the completed white', (tester) async {
      await pump(tester, const MilestoneRing(onPhoto: false));
      final ring = find.descendant(of: find.byType(MilestoneRing), matching: find.byType(CustomPaint));
      expect(
        ring,
        paints..arc(
          startAngle: 0,
          sweepAngle: 2 * 3.141592653589793,
          color: const Color(0xFFFAFAFA),
          style: PaintingStyle.stroke,
        ),
      );
    });

    testWidgets('on its Profile tile: a whole white circle, whatever the figure inside', (tester) async {
      for (final label in ['7h', '43m', null]) {
        await pump(tester, WorkTileRing(label: label, size: kWorkRingSize));
        expect(
          find.descendant(of: find.byKey(kWorkRingKey), matching: find.byType(CustomPaint)),
          paints..circle(color: const Color(0xFFFFFFFF), style: PaintingStyle.stroke, strokeWidth: kWorkRingStroke),
        );
      }
    });
  });
}
