import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/reachability.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/shared/blur_sheet.dart';
import 'package:sondr/shared/hold_to_delete.dart';

/// The delete question while it is busy, and with no connection (audit
/// before 122, item 15).
///
/// It said nothing while it deleted. And a Firestore delete with no
/// connection does not fail, it waits — so offline the question stood
/// there with a "Delete" that did nothing, for as long as you looked.
void main() {
  late bool online;
  late int calls;

  Future<void> ask(
    WidgetTester tester,
    Future<String?> Function() delete, {
    double textScale = 1.0,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [reachableProvider.overrideWithValue(() async => online)],
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => askToDelete(
                  context,
                  title: 'Delete this post?',
                  body: 'It will be removed.',
                  delete: () {
                    calls++;
                    return delete();
                  },
                ),
                child: const Text('ask'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ask'));
    await tester.pumpAndSettle();
  }

  setUp(() {
    online = true;
    calls = 0;
  });

  group('while it is being deleted', () {
    for (final scale in [0.824, 1.0, 1.235]) {
      testWidgets('the answer reads "Deleting…", in place, at $scale', (tester) async {
        final gate = Completer<String?>();
        await ask(tester, () => gate.future, textScale: scale);
        final at = tester.getRect(find.text('Delete'));
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        expect(find.text('Delete'), findsNothing);
        expect(find.text(kDeleting), findsOneWidget);
        final busy = tester.getRect(find.text(kDeleting));
        expect(busy.top, at.top, reason: 'the same line');
        expect(busy.center.dx, moreOrLessEquals(at.center.dx, epsilon: 0.5));
        expect(tester.takeException(), isNull);

        gate.complete(null);
        await tester.pumpAndSettle();
        expect(find.byType(BlurSheet), findsNothing);
      });
    }

    testWidgets('a second tap does nothing', (tester) async {
      final gate = Completer<String?>();
      await ask(tester, () => gate.future);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(kDeleting));
      await tester.pumpAndSettle();
      expect(calls, 1);
      gate.complete(null);
      await tester.pumpAndSettle();
    });

    testWidgets('a failure puts "Delete" back, with the line', (tester) async {
      await ask(tester, () async => 'It did not work.');
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Delete'), findsOneWidget);
      expect(find.text(kDeleting), findsNothing);
      expect(find.text('It did not work.'), findsOneWidget);
    });
  });

  group('with no connection', () {
    testWidgets('the line is there at once, and nothing was queued', (tester) async {
      online = false;
      await ask(tester, () => Completer<String?>().future);
      await tester.tap(find.text('Delete'));
      // No waiting: a frame, not a timeout.
      await tester.pump();
      await tester.pump();
      expect(find.text(kCouldNotDelete), findsOneWidget);
      expect(kCouldNotDelete, "Couldn't delete. Try again.");
      await tester.pumpAndSettle();
      expect(find.text('Delete'), findsOneWidget, reason: 'and it can be tried again');
      expect(find.text('Delete this post?'), findsOneWidget);
      expect(calls, 0, reason: 'a write made offline lands later, behind their back');
    });

    testWidgets('back online, trying again deletes and the question closes', (tester) async {
      online = false;
      await ask(tester, () async => null);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text(kCouldNotDelete), findsOneWidget);

      online = true;
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.byType(BlurSheet), findsNothing);
    });

    testWidgets('a connection lost mid-delete: the line after the wait, not a dead sheet', (tester) async {
      await ask(tester, () => Completer<String?>().future);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text(kDeleting), findsOneWidget);

      await tester.pump(kDeleteWait);
      await tester.pumpAndSettle();
      expect(find.text(kCouldNotDelete), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
    });
  });
}
