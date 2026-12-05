import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/core/utils/figma_scale.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/widgets/deletable_post_card.dart';
import 'package:sondr/shared/blur_sheet.dart';
import 'package:sondr/shared/hold_to_delete.dart';
import 'package:sondr/features/reports/report.dart';

const _author = PostAuthor(username: 'x', displayName: 'X');

SessionPost _post({
  required String authorUid,
  List<PostPhoto> photos = const [],
}) => SessionPost(
  id: 'p1',
  authorUid: authorUid,
  author: _author,
  createdAt: DateTime(2026, 6, 1),
  caption: null,
  photos: photos,
  taskName: 'T',
  sessionSeconds: 3600,
);

Future<void> _pump(
  WidgetTester tester, {
  required String? viewerUid,
  required Post post,
  Future<void> Function(Post)? onDelete,
  Reports? reports,
}) => tester.pumpWidget(
  ProviderScope(
    overrides: [
      currentUidProvider.overrideWithValue(viewerUid),
      if (reports != null) reportsProvider.overrideWithValue(reports),
    ],
    child: MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(
        body: DeletablePostCard(
          post: post,
          onDelete: onDelete,
          // A realistic slim-card footprint (feed width) so the side-by-side
          // Delete/Close row has room, as it does on a real device.
          child: const SizedBox(height: 80, width: 360),
        ),
      ),
    ),
  ),
);

/// Every haptic the platform is asked for, by kind.
List<String> recordHaptics(WidgetTester tester) {
  final log = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') log.add('${call.arguments}');
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return log;
}

void main() {
  testWidgets('own post: a long-press asks whether to delete it, and is felt as a medium impact', (
    tester,
  ) async {
    final haptics = recordHaptics(tester);
    await _pump(tester, viewerUid: 'me', post: _post(authorUid: 'me'));
    await tester.longPress(find.byType(DeletablePostCard));
    await tester.pumpAndSettle();
    expect(haptics, ['HapticFeedbackType.mediumImpact']);
    // The app's frosted question, not a panel over the card.
    expect(find.byType(BlurSheet), findsOneWidget);
    expect(find.text('Delete this post?'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Back'), findsOneWidget);
    expect(find.text('Report'), findsNothing);
  });

  testWidgets("someone else's post: a long-press asks why, and is felt as a medium impact", (tester) async {
    final haptics = recordHaptics(tester);
    await _pump(
      tester,
      viewerUid: 'me',
      post: _post(authorUid: 'not-me'),
      reports: _Reports(),
    );
    await tester.longPress(find.byType(DeletablePostCard));
    await tester.pumpAndSettle();
    expect(haptics, ['HapticFeedbackType.mediumImpact']);
    // Straight to the reasons: there is only one thing a long-press on
    // somebody else's post can mean.
    expect(find.text('Why are you reporting this?'), findsOneWidget);
    expect(find.text('Report post'), findsOneWidget);
    expect(find.text('Spam'), findsOneWidget);
    expect(find.text('Delete'), findsNothing);
  });

  testWidgets('no viewer uid (logged out): long-press does nothing', (
    tester,
  ) async {
    final haptics = recordHaptics(tester);
    await _pump(tester, viewerUid: null, post: _post(authorUid: 'me'));
    await tester.longPress(find.byType(DeletablePostCard));
    await tester.pumpAndSettle();
    expect(haptics, isEmpty, reason: 'nothing opens, nothing is felt');
    await tester.pumpAndSettle();
    // Not ours, so it is reported rather than deleted — and with no
    // backend behind it the reasons still open and go nowhere.
    expect(find.text('Delete this post?'), findsNothing);
  });

  testWidgets('Delete invokes deletePost with the post', (tester) async {
    Post? deleted;
    await _pump(
      tester,
      viewerUid: 'me',
      post: _post(authorUid: 'me'),
      onDelete: (p) async => deleted = p,
    );
    await tester.longPress(find.byType(DeletablePostCard));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted?.id, 'p1');
    expect(find.byType(BlurSheet), findsNothing);
  });

  testWidgets('a delete that fails keeps the question up and says so; trying again clears the line', (tester) async {
    var attempts = 0;
    await _pump(
      tester,
      viewerUid: 'me',
      post: _post(authorUid: 'me'),
      onDelete: (_) async {
        attempts++;
        if (attempts == 1) {
          throw FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
        }
      },
    );
    await tester.longPress(find.byType(DeletablePostCard));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    // Still open, and saying what happened, in the app's error style.
    expect(find.byType(BlurSheet), findsOneWidget);
    expect(find.text(kDeleteFailed), findsOneWidget);
    final style = tester.widget<Text>(find.text(kDeleteFailed)).style!;
    expect(style.fontWeight, FontWeight.w700);
    expect(style.color, GreyscaleTokens.dark.textPrimary);
    expect(style.fontSize, closeTo(13 * figmaScale(tester.element(find.text(kDeleteFailed))), 0.01));
    // Above the answers.
    expect(
      tester.getRect(find.text(kDeleteFailed)).bottom,
      lessThan(tester.getRect(find.text('Delete')).top),
    );

    // The second attempt works: the line clears and the question closes.
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text(kDeleteFailed), findsNothing);
    expect(find.byType(BlurSheet), findsNothing);
  });

  testWidgets('after the refactor onto the shared hold: press, haptic, the same question, a failure that stays open, then the delete', (tester) async {
    final haptics = recordHaptics(tester);
    var attempts = 0;
    final deleted = <Post>[];
    await _pump(
      tester,
      viewerUid: 'me',
      post: _post(authorUid: 'me'),
      onDelete: (p) async {
        attempts++;
        if (attempts == 1) throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
        deleted.add(p);
      },
    );
    // The card is the shared hold, not a second copy of it.
    expect(find.descendant(of: find.byType(DeletablePostCard), matching: find.byType(HoldToAsk)), findsOneWidget);
    await tester.longPress(find.byType(DeletablePostCard));
    await tester.pumpAndSettle();
    expect(haptics, ['HapticFeedbackType.mediumImpact']);
    expect(find.text('Delete this post?'), findsOneWidget);
    expect(
      find.text("It will be removed from your friends' feeds. Your photos and your logged time stay. This can't be undone."),
      findsOneWidget,
    );
    expect(find.text('Back'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text(kDeleteFailed), findsOneWidget);
    expect(find.text('Delete this post?'), findsOneWidget, reason: 'still open');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted.single.id, 'p1');
    expect(find.byType(BlurSheet), findsNothing);
  });

  testWidgets('Cancel deletes nothing', (tester) async {
    Post? deleted;
    await _pump(
      tester,
      viewerUid: 'me',
      post: _post(authorUid: 'me'),
      onDelete: (p) async => deleted = p,
    );
    await tester.longPress(find.byType(DeletablePostCard));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(deleted, isNull);
    expect(find.byType(BlurSheet), findsNothing);
  });

  testWidgets('the question is never where the finger was', (tester) async {
    await _pump(tester, viewerUid: 'me', post: _post(authorUid: 'me'));
    final card = tester.getRect(find.byType(DeletablePostCard));
    await tester.longPress(find.byType(DeletablePostCard));
    await tester.pumpAndSettle();
    // The card sits at the top of this harness; the answer is in the
    // middle of the screen, where no long-press on it could have landed.
    expect(tester.getRect(find.text('Delete')).top, greaterThan(card.bottom));
  });

  group("reporting somebody else's post", () {
    testWidgets('a reason writes the report and hides the post', (
      tester,
    ) async {
      final reports = _Reports();
      await _pump(
        tester,
        viewerUid: 'me',
        post: _post(authorUid: 'not-me'),
        reports: reports,
      );
      await tester.longPress(find.byType(DeletablePostCard));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hate or harassment'));
      await tester.pumpAndSettle();

      expect(reports.sent, ['post|p1|not-me|hate']);
      expect(reports.hidden, ['post__p1']);
      expect(find.byType(BlurSheet), findsNothing);
    });

    testWidgets('a report that fails hides nothing', (tester) async {
      final reports = _Reports(sends: false);
      await _pump(
        tester,
        viewerUid: 'me',
        post: _post(authorUid: 'not-me'),
        reports: reports,
      );
      await tester.longPress(find.byType(DeletablePostCard));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Spam'));
      await tester.pumpAndSettle();
      expect(reports.hidden, isEmpty);
    });

    testWidgets('Cancel writes nothing', (tester) async {
      final reports = _Reports();
      await _pump(
        tester,
        viewerUid: 'me',
        post: _post(authorUid: 'not-me'),
        reports: reports,
      );
      await tester.longPress(find.byType(DeletablePostCard));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      expect(reports.sent, isEmpty);
      expect(reports.hidden, isEmpty);
    });
  });
}

/// A report we can inspect, so the card's tests never reach Firestore.
class _Reports implements Reports {
  _Reports({this.sends = true});

  final bool sends;
  final List<String> sent = [];
  final List<String> hidden = [];

  @override
  Future<bool> send({
    required ReportTarget type,
    required String targetKey,
    required String targetOwnerUid,
    required ReportReason reason,
  }) async {
    if (!sends) return false;
    sent.add('${type.wire}|$targetKey|$targetOwnerUid|${reason.wire}');
    return true;
  }

  @override
  Future<void> hide(ReportTarget type, String targetKey) async {
    if (type == ReportTarget.user) return;
    hidden.add(hiddenKey(type, targetKey));
  }
}
