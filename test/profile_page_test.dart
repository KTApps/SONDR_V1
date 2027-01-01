import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/core/utils/figma_scale.dart';
import 'package:sondr/features/auth/models/profile.dart';
import 'package:sondr/features/auth/auth_repository.dart';
import 'package:sondr/features/auth/profile_repository.dart';
import 'package:sondr/features/photos/models/collage.dart';
import 'package:sondr/features/photos/models/photo.dart';
import 'package:sondr/features/photos/collages_repository.dart';
import 'package:sondr/features/photos/photos_repository.dart';
import 'package:sondr/features/profile/milestone_strip.dart';
import 'package:sondr/features/profile/profile_providers.dart';
import 'package:sondr/features/profile/profile_photo.dart';
import 'package:sondr/features/profile/profile_screen.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';
import 'package:sondr/features/tasks/tasks_repository.dart';
import 'package:sondr/shared/cached_photo.dart';
import 'package:sondr/shared/ring/progress_ring.dart';
import 'package:sondr/shared/ring/ring_dial.dart';

import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/models/friendship.dart';

import 'support/app_viewport.dart';
import 'package:sondr/shared/ring/ring_metrics.dart';


/// The profile page reorganised around one hero emblem.
///
/// Two things here are rules rather than preferences, and both are asserted:
/// a PROGRESS ring is grey (white belongs to a milestone already finished),
/// and the page is borderless — no filled cards, no chevrons.

/// A task list we choose, so "nearest milestone" can be checked exactly
/// instead of against whatever the local seed happens to hold.
class _FakeTasks implements TasksRepository {

  @override
  Future<void> rename(String taskId, String name) async {
    final i = tasks.indexWhere((t) => t.id == taskId);
    if (i != -1) tasks[i] = tasks[i].renamed(name);
  }
  @override
  Future<void> delete(String taskId) async {}

  _FakeTasks(this.tasks);

  final List<Task> tasks;

  @override
  // A fresh list each time, as the real stores return: the same instance
  // twice would read as no change.
  Future<List<Task>> fetchAll() async => List.of(tasks);

  @override
  Future<Task> create(String name) async => throw UnimplementedError();

  @override
  Future<void> save(Task task) async {}
}

Task _task(String name, {required int seconds, bool archived = false}) => Task(
  id: name,
  name: name,
  secondsByDay: {'2026-10-01': seconds},
  archived: archived,
);

Photo _photo(int micros) => Photo(
  taskId: 't',
  taskName: 'Golf',
  dayKey: '2026-10-01',
  timestamp: micros,
  sessionSeconds: 60,
  photoUrl: 'https://example.invalid/$micros.jpg',
  storagePath: 'users/me/photos/$micros.jpg',
);

/// Swallows the one error this page cannot avoid in a unit test, and only
/// that one.
///
/// The account block reads `FirebaseAuth.instance`, which throws with no
/// Firebase initialised. It throws once per build of that block, and the page
/// settles over several frames (the in-progress row is a ListView), so
/// draining them afterwards is not enough — a second arriving while the first
/// is still pending fails the test outright. Filtering it at the source
/// leaves every OTHER error, an overflow included, failing as it should.
void ignoreFirebaseAbsence() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exception.toString().contains('No Firebase App')) return;
    previous?.call(details);
  };
  addTearDown(() => FlutterError.onError = previous);
}

/// Fails if the page overflowed. Anything else real has already failed the
/// test through [FlutterError.onError].
void expectNoOverflow(WidgetTester tester) {
  final thrown = <Object>[];
  for (Object? e = tester.takeException(); e != null; e = tester.takeException()) {
    thrown.add(e);
  }
  expect(thrown.where((e) => e.toString().contains('overflowed')), isEmpty);
}

void main() {
  group('the nearest milestone', () {
    ProviderContainer withTasks(List<Task> tasks) {
      final c = ProviderContainer(
        overrides: [tasksRepositoryProvider.overrideWithValue(_FakeTasks(tasks))],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('is the task furthest through its band, not the biggest total',
        () async {
      // Spanish is 1h away from 20h; Golf has four times the hours but has
      // just reset past 80h, so it is 19h away.
      final c = withTasks([
        _task('Spanish', seconds: 19 * 3600),
        _task('Golf', seconds: 81 * 3600),
      ]);
      await c.read(tasksProvider.future);

      final next = c.read(nextMilestoneProvider)!;
      expect(next.task.name, 'Spanish');
      expect(next.hoursRemaining, 1);
      expect(next.progress, closeTo(0.95, 0.001));
    });

    test('rounds the hours remaining UP, never to zero', () async {
      final c = withTasks([_task('Spanish', seconds: 19 * 3600 + 1800)]);
      await c.read(tasksProvider.future);
      // Half an hour to go reads as 1h, never 0h.
      expect(c.read(nextMilestoneProvider)!.hoursRemaining, 1);
    });

    test('is null when there is no active task', () async {
      final c = withTasks(const []);
      await c.read(tasksProvider.future);
      expect(c.read(nextMilestoneProvider), isNull);
    });

    test('ignores an archived task, however close it is', () async {
      final c = withTasks([
        _task('Spanish', seconds: 19 * 3600, archived: true),
        _task('Piano', seconds: 2 * 3600),
      ]);
      await c.read(tasksProvider.future);
      expect(c.read(nextMilestoneProvider)!.task.name, 'Piano');
      expect(c.read(nextMilestoneProvider)!.hoursRemaining, 18);
    });
  });

  group('the page', () {
    Future<void> pumpProfile(
      WidgetTester tester, {
      List<Task> tasks = const [],
      List<Photo> recent = const [],
      Profile? profile,
      bool inShell = false,
      User? account,
      List<Photo> milestonePhotos = const [],
      double textScale = 1.0,
      List<Friendship> friendships = const [],
      List extra = const [],
    }) async {
      ignoreFirebaseAbsence();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUidProvider.overrideWithValue('me'),
            authUserProvider.overrideWith((ref) => const Stream<User?>.empty()),
            // Always overridden: without it the account block reaches for
            // FirebaseAuth and renders an error widget, so nothing inside
            // it could be measured. Given an account it renders the
            // signed-in face; given none, a guest's.
            authRepositoryProvider.overrideWithValue(_Auth(account)),
            tasksRepositoryProvider.overrideWithValue(_FakeTasks(tasks)),
            currentProfileProvider.overrideWith((ref) async => profile),
            galleryPreviewProvider.overrideWith((ref) async => recent),
            collagesListProvider.overrideWith(
              (ref) async => milestonePhotos.isEmpty
                  ? const <Collage>[]
                  : [
                      Collage(
                        taskId: 't',
                        milestoneHours: 20,
                        photoIds: [for (final p in milestonePhotos) p.id],
                        edited: false,
                      ),
                    ],
            ),
            collagePhotosProvider.overrideWith(
              (ref, key) async => milestonePhotos,
            ),
            milestoneStripProvider.overrideWith(
              (ref) async => [
                for (final p in milestonePhotos)
                  MilestoneStripEntry(
                    task: _task('t', seconds: 20 * 3600),
                    bandHours: 20,
                    photo: p,
                    crossedAt: p.timestamp,
                    detail: BandDetail(collage: null, photos: [p]),
                  ),
              ],
            ),
            friendshipsProvider.overrideWith(
              (ref) => Stream.value(friendships),
            ),
            ...extra.cast(),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(textScale),
              ),
              child: child!,
            ),
            // A tab screen's body is the screen less the tab bar and the
            // bottom inset — forget that and the fold reads 74 too generous.
            home: inShell
                ? Scaffold(
                    body: const ProfileScreen(),
                    bottomNavigationBar: const SizedBox(
                      height: kTabBarHeight + kRefBottomInset,
                    ),
                  )
                : const ProfileScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// The hero and the in-progress tiles are all ProgressRings; tell them
    /// apart by DIAMETER rather than by tree order.
    Finder ringFinder(WidgetTester tester, double reference) {
      final scale = figmaScale(tester.element(find.byType(ProfileScreen)));
      return find.byWidgetPredicate(
        (w) => w is ProgressRing && (w.size - reference * scale).abs() < 0.01,
      );
    }

    ProgressRing ringOfSize(WidgetTester tester, double reference) =>
        tester.widget<ProgressRing>(ringFinder(tester, reference).first);


    testWidgets('the hero ring is a PROGRESS ring, in the progress grey', (
      tester,
    ) async {
      await pumpProfile(tester, tasks: [_task('Spanish', seconds: 19 * 3600)]);

      // ProgressRing fills with ringFillInner by construction. The point of
      // the assertion is that the hero is NOT a RingDial, which is what the
      // Milestones page uses to paint a finished milestone white.
      expect(find.byType(ProgressRing), findsWidgets);
      expect(find.byType(RingDial), findsNothing);

      final tokens = GreyscaleTokens.of(
        tester.element(find.byType(ProgressRing).first),
      );
      expect(tokens.ringFillInner, const Color(0xFFADADAD));
      expect(tokens.textPrimary, const Color(0xFFFAFAFA));
      expectNoOverflow(tester);
    });

    testWidgets('the hero is Ø128, at its measured proportions', (
      tester,
    ) async {
      await pumpProfile(
        tester,
        recent: [_photo(3000)],
        tasks: [_task('Spanish', seconds: 3600)],
      );
      final scale = figmaScale(tester.element(find.byType(ProfileScreen)));
      final hero = ringOfSize(tester, 128);

      expect(hero.size, closeTo(128 * scale, 0.01));
      // The app's one ring weight, not the 6 this ring was measured at. It
      // grows INWARD — the painter insets by half the stroke — so the outer
      // diameter is untouched and so is the photo, still the 104 share of a
      // 132 ring it was measured at.
      expect(hero.stroke, closeTo(ringStroke(scale), 0.01));
      expect(
        tester.getSize(find.byType(ClipOval)).height,
        closeTo(128 * scale * 104 / 132, 0.01),
      );
      expectNoOverflow(tester);
    });

    testWidgets('the subline counts down to the nearest milestone', (
      tester,
    ) async {
      await pumpProfile(tester, tasks: [_task('Spanish', seconds: 19 * 3600)]);
      expect(find.text('1h to your next milestone'), findsOneWidget);
      expectNoOverflow(tester);
    });

    testWidgets('with no task the ring is empty and the line is neutral', (
      tester,
    ) async {
      await pumpProfile(tester);
      expect(find.text('No task in progress.'), findsOneWidget);
      final ring = tester.widget<ProgressRing>(find.byType(ProgressRing));
      expect(ring.progress, 0);
      expectNoOverflow(tester);
    });

    testWidgets('the handle sits in the hero', (tester) async {
      await pumpProfile(
        tester,
        profile: const Profile(uid: 'me', username: 'tanaka', displayName: 'T'),
      );
      expect(find.text('tanaka'), findsOneWidget);
      // Bare, with no "@" in front of it: your own page is not a mention.
      expect(find.textContaining('@'), findsNothing);
      // And is not repeated in the account block below.
      expect(find.text('Handle'), findsNothing);
      expectNoOverflow(tester);
    });

    testWidgets('no handle yet means no faked one', (tester) async {
      await pumpProfile(tester);
      expect(find.textContaining('@'), findsNothing);
      expectNoOverflow(tester);
    });

    testWidgets('the centre is the monogram until a photo exists', (
      tester,
    ) async {
      await pumpProfile(
        tester,
        profile: const Profile(
          uid: 'me',
          username: 'tanaka',
          displayName: 'Tanaka Bere',
        ),
      );
      expect(find.text('T'), findsOneWidget);
      expect(find.byType(ClipOval), findsNothing);
      expectNoOverflow(tester);
    });

    testWidgets('the monogram falls back to the handle', (tester) async {
      await pumpProfile(
        tester,
        profile: const Profile(uid: 'me', username: 'zed', displayName: ''),
      );
      expect(find.text('Z'), findsOneWidget);
      expectNoOverflow(tester);
    });

    testWidgets('the newest capture takes the centre once there is one', (
      tester,
    ) async {
      // galleryPreview's `recent` is newest-first, so the head of the list is
      // the newest capture across every task.
      await pumpProfile(
        tester,
        recent: [_photo(3000), _photo(2000)],
        profile: const Profile(uid: 'me', username: 'tanaka', displayName: 'T'),
      );
      expect(find.byType(ClipOval), findsOneWidget);
      expect(find.text('T'), findsNothing); // the monogram has given way
      expectNoOverflow(tester);
    });

    testWidgets('a chosen photo stands in the hero over the newest capture', (
      tester,
    ) async {
      await pumpProfile(
        tester,
        recent: [_photo(3000)],
        profile: const Profile(
          uid: 'me', username: 'tanaka', displayName: 'T',
          photoUrl: 'https://example.invalid/chosen.jpg',
          photoPath: 'users/me/profile/photo.jpg',
        ),
      );
      final hero = find.descendant(of: find.byKey(kProfileHeroPhotoKey), matching: find.byType(SondrPhoto));
      expect(tester.widget<SondrPhoto>(hero).url, 'https://example.invalid/chosen.jpg');
      expectNoOverflow(tester);
    });

    testWidgets('without one, the newest capture, as before', (tester) async {
      await pumpProfile(
        tester,
        recent: [_photo(3000), _photo(2000)],
        profile: const Profile(uid: 'me', username: 'tanaka', displayName: 'T'),
      );
      final hero = find.descendant(of: find.byKey(kProfileHeroPhotoKey), matching: find.byType(SondrPhoto));
      expect(tester.widget<SondrPhoto>(hero).url, _photo(3000).photoUrl);
    });

    testWidgets('tapping the hero photo opens the picker; a guest\'s does nothing', (
      tester,
    ) async {
      await pumpProfile(
        tester,
        recent: [_photo(3000)],
        profile: const Profile(uid: 'me', username: 'tanaka', displayName: 'T'),
        extra: [
          profilePhotoChooserProvider.overrideWithValue(_NoChooser()),
          profilePhotoChoicesProvider.overrideWith((ref) async => [_photo(3000)]),
        ],
      );
      await tester.tap(find.byKey(kProfileHeroPhotoKey));
      await tester.pumpAndSettle();
      expect(find.text(kProfilePhotoTitle), findsOneWidget);
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();

      // A new scope: the override count differs from the last one.
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpProfile(
        tester,
        recent: [_photo(3000)],
        extra: [profilePhotoChooserProvider.overrideWithValue(_NoChooser())],
      );
      await tester.tap(find.byKey(kProfileHeroPhotoKey));
      await tester.pumpAndSettle();
      expect(find.text(kProfilePhotoTitle), findsNothing);
    });

  });
}


/// Signed in, for the account block's signed-in face.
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

class _NoChooser implements ProfilePhotoChooser {
  @override
  Future<bool> choose(Photo photo) async => true;

  @override
  Future<bool> useShot(Uint8List shot) async => true;
}
