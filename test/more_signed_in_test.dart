import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/core/utils/figma_scale.dart';
import 'package:sondr/features/auth/auth_repository.dart';
import 'package:sondr/features/auth/more_sheet.dart';
import 'package:sondr/features/timer/live_activity.dart';
import 'package:sondr/features/timer/session_clock.dart';
import 'package:sondr/features/timer/session_store.dart';
import 'package:sondr/shared/blur_sheet.dart';

/// Whose account it is, at the foot of More.
///
/// Profile's account block said "Signed in" and the address until build
/// 123 took the block off the signed-in page. The line lives here now:
/// above the build, under Back, moving nothing.

class _Auth implements AuthRepository {
  _Auth(this.user);
  final User? user;

  @override
  User? get currentUser => user;

  @override
  bool get isAnonymous => user?.isAnonymous ?? true;

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _Account implements User {
  _Account(this._email);
  final String? _email;

  @override
  bool get isAnonymous => false;

  @override
  String? get email => _email;

  @override
  String get uid => 'me';

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _Guest implements User {
  @override
  bool get isAnonymous => true;

  @override
  String? get email => null;

  @override
  String get uid => 'guest';

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _NoStore implements SessionStore {
  @override
  Future<SessionClock?> read() async => null;

  @override
  Future<void> write(SessionClock clock) async {}

  @override
  Future<void> clear() async {}
}

class _Card implements LiveActivity {
  @override
  Future<void> clear() async {}

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

/// The three phones the layout is held to: size, then top and bottom inset.
const _phones = <(String, Size, double, double)>[
  ('SE 1st gen', Size(320, 568), 20, 0),
  ('SE 3rd gen', Size(375, 667), 20, 0),
  ('13 Pro', Size(390, 844), 47, 34),
];

const _sizes = [0.824, 1.0, 1.235];

void main() {
  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'sondr', packageName: 'com.tanakabere.sondr', version: '1.0.0',
      buildNumber: '124', buildSignature: '', installerStore: null,
    );
  });

  Future<void> open(
    WidgetTester tester, {
    required User? user,
    (String, Size, double, double) phone = const ('13 Pro', Size(390, 844), 47, 34),
    double textScale = 1.0,
  }) async {
    final (_, size, top, bottom) = phone;
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    tester.view.padding = FakeViewPadding(top: top * 3, bottom: bottom * 3);
    addTearDown(tester.view.reset);
    final signedIn = user != null && !user.isAnonymous;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(_Auth(user)),
          sessionStoreProvider.overrideWithValue(_NoStore()),
          liveActivityProvider.overrideWithValue(_Card()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Center(
                child: TextButton(
                  onPressed: () => showMoreSheet(context, ref, signedIn: signedIn),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Finder inSheet(Finder f) => find.descendant(of: find.byType(BlurSheet), matching: f);
  final signedInLine_ = find.byKey(kMoreSignedInKey);
  final build_ = find.text('sondr 1.0 (124)');

  String said(WidgetTester tester) =>
      tester.widget<Text>(signedInLine_).textSpan!.toPlainText();

  group('the words', () {
    test('"Signed in · address"; the two words alone with no address', () {
      expect(signedInLine('tanaka@example.com'), 'Signed in · tanaka@example.com');
      expect(signedInLine(null), 'Signed in');
      expect(signedInLine(''), 'Signed in');
      expect(signedInLine('  '), 'Signed in');
      // An Apple relay address is the account's address: shown as it is.
      expect(
        signedInLine('abc123xyz@privaterelay.appleid.com'),
        'Signed in · abc123xyz@privaterelay.appleid.com',
      );
    });
  });

  group('in More', () {
    testWidgets('an account: "Signed in · address" above the build, under Back', (tester) async {
      await open(tester, user: _Account('tanaka@example.com'));
      expect(said(tester), 'Signed in · tanaka@example.com');
      final line = tester.getRect(signedInLine_);
      final back = tester.getRect(inSheet(find.text('Back')));
      final version = tester.getRect(build_);
      expect(line.top, greaterThan(back.bottom));
      expect(line.bottom, lessThan(version.top));
      expect(line.center.dx, closeTo(390 / 2, 1));
    });

    testWidgets('Metadata size; the words tertiary, the address supporting grey', (tester) async {
      await open(tester, user: _Account('tanaka@example.com'));
      final text = tester.widget<Text>(signedInLine_);
      final scale = figmaScale(tester.element(signedInLine_));
      expect(text.style!.fontSize, closeTo(12 * scale, 0.01));
      expect(text.style!.color, GreyscaleTokens.dark.textTertiary);
      final address = (text.textSpan! as TextSpan).children!.single as TextSpan;
      expect(address.text, 'tanaka@example.com');
      expect(address.style!.color, GreyscaleTokens.dark.textSecondary);
      // The build's own size and colour: one block of small print.
      final build = tester.widget<Text>(build_).style!;
      expect(build.fontSize, text.style!.fontSize);
      expect(build.color, text.style!.color);
    });

    testWidgets('not a tap target: a tap on it is a tap on the sheet', (tester) async {
      await open(tester, user: _Account('tanaka@example.com'));
      final gate = tester.widget<IgnorePointer>(
        find.ancestor(of: signedInLine_, matching: find.byType(IgnorePointer)).first,
      );
      expect(gate.ignoring, isTrue);
    });

    testWidgets('an account with no address: "Signed in" alone', (tester) async {
      await open(tester, user: _Account(null));
      expect(said(tester), 'Signed in');
      expect(build_, findsOneWidget);
    });

    testWidgets('an Apple relay address is shown as it is', (tester) async {
      await open(tester, user: _Account('abc123xyz@privaterelay.appleid.com'));
      expect(said(tester), 'Signed in · abc123xyz@privaterelay.appleid.com');
    });

    testWidgets('a guest: no line, and the build where it always was', (tester) async {
      await open(tester, user: _Guest());
      expect(signedInLine_, findsNothing);
      expect(find.textContaining('Signed in'), findsNothing);
      expect(build_, findsOneWidget);
    });
  });

  group('three phones, three text sizes', () {
    for (final phone in _phones) {
      for (final ts in _sizes) {
        testWidgets('${phone.$1} at $ts: one line, inside the gutters, clear of Back and the build; nothing else moved', (tester) async {
          // Before: the sheet as a guest has it differs in its rows, so the
          // comparison is the same account with the line's own widget
          // measured away — the build's place is the footer's anchor.
          await open(tester, user: _Guest(), phone: phone, textScale: ts);
          final buildAlone = tester.getRect(build_);
          await tester.pumpWidget(const SizedBox.shrink());

          await open(
            tester,
            user: _Account('a.very.long.name.indeed.for.an.inbox.that.goes.on.and.on@a-long-domain-name.mail.example.co.uk'),
            phone: phone,
            textScale: ts,
          );
          expect(tester.takeException(), isNull);
          final scale = figmaScale(tester.element(signedInLine_));
          final line = tester.getRect(signedInLine_);
          final back = tester.getRect(inSheet(find.text('Back')));
          final version = tester.getRect(build_);
          final width = phone.$2.width;

          // The build did not move.
          expect(version.top, closeTo(buildAlone.top, 0.01));
          expect(version.bottom, closeTo(buildAlone.bottom, 0.01));

          // One line, cut with an ellipsis, inside the sheet's gutters.
          final lineHeight = version.height;
          expect(line.height, closeTo(lineHeight, 0.5));
          expect(line.left, greaterThanOrEqualTo(kBlurSideInset * scale - 0.01));
          expect(line.right, lessThanOrEqualTo(width - kBlurSideInset * scale + 0.01));
          final painted = tester.renderObject<RenderParagraph>(signedInLine_);
          // Too long for the line at any of these sizes: cut, not wrapped.
          final whole = painted.getMaxIntrinsicWidth(double.infinity);
          expect(whole, greaterThan(width - 2 * kBlurSideInset * scale), reason: 'the fixture is too long to fit');
          expect(painted.size.width, lessThanOrEqualTo(width - 2 * kBlurSideInset * scale + 0.01));

          // Clear of Back's word above and the build below.
          expect(line.bottom, lessThanOrEqualTo(version.top));
          // ignore: avoid_print
          print('M124 | ${phone.$1} | $ts | Back ${back.top.toStringAsFixed(1)}–${back.bottom.toStringAsFixed(1)} '
              '| line ${line.top.toStringAsFixed(1)}–${line.bottom.toStringAsFixed(1)} '
              '| build ${version.top.toStringAsFixed(1)}–${version.bottom.toStringAsFixed(1)} '
              '| Back→line ${(line.top - back.bottom).toStringAsFixed(1)}');
          expect(line.top, greaterThanOrEqualTo(back.bottom), reason: 'under Back, not on it');
        });

        testWidgets('${phone.$1} at $ts: every row and Back stand where they stand without the line', (tester) async {
          // The rows, measured with an account that has an address and one
          // that has none: the line's length changes nothing above it.
          Future<Map<String, Rect>> rows(String? email) async {
            await open(tester, user: _Account(email), phone: phone, textScale: ts);
            final out = <String, Rect>{};
            for (final choice in moreChoicesFor(signedIn: true)) {
              out[choice.label] = tester.getRect(
                inSheet(find.textContaining(choice.label)).first,
              );
            }
            out['Back'] = tester.getRect(inSheet(find.text('Back')));
            out['build'] = tester.getRect(build_);
            await tester.pumpWidget(const SizedBox.shrink());
            return out;
          }

          final withAddress = await rows('tanaka@example.com');
          final without = await rows(null);
          expect(withAddress.keys, without.keys);
          for (final k in withAddress.keys) {
            expect(withAddress[k], without[k], reason: k);
          }
        });
      }
    }
  });
}
