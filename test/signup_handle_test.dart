import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/features/auth/auth_repository.dart';
import 'package:sondr/features/auth/auth_screen.dart';
import 'package:sondr/features/auth/guest_prompts.dart';
import 'package:sondr/features/auth/profile_repository.dart';
import 'package:sondr/features/friends/content_prune.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/friends_screen.dart';
import 'package:sondr/features/links/invite_link.dart';
import 'package:sondr/features/profile/public_profile.dart';
import 'package:sondr/features/tasks/models/task.dart';
import 'package:sondr/features/tasks/tasks_providers.dart';

/// A guest creates an account, claims a handle, and is an account
/// everywhere at once — without a restart.
///
/// The bug: the guest linked an email in place, the auth stream said
/// nothing about it, and every "guest?" check kept the stream's copy of the
/// guest. The handle showed, but the Friends row asked them to create the
/// account they had just made, and the first handle never reached the
/// public profile. So the stream here is shaped like the real one that
/// failed: it gives the guest once, at launch, and never speaks again.
void main() {
  const me = 'uid_me';
  late FakeFirebaseFirestore db;
  late _Auth auth;
  late StreamController<User?> stream;

  setUp(() {
    db = FakeFirebaseFirestore();
    auth = _Auth();
    stream = StreamController<User?>();
    // The guest, once. Nothing after the upgrade.
    stream.add(const _User(uid: me, anonymous: true));
  });

  tearDown(() => stream.close());

  Future<ProviderContainer> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          firebaseInitializedProvider.overrideWithValue(true),
          authUserProvider.overrideWith((ref) => stream.stream),
          authNowProvider.overrideWithValue(auth.now),
          currentUidProvider.overrideWithValue(me),
          firebaseReadyProvider.overrideWithValue(true),
          authRepositoryProvider.overrideWithValue(auth),
          profileRepositoryProvider.overrideWithValue(ProfileRepository(db)),
          publicProfilesRepositoryProvider.overrideWithValue(
            PublicProfilesRepository(db: db, uid: me),
          ),
          friendsRepositoryProvider.overrideWithValue(
            FriendsRepository(db: db, uid: me, pruner: _NoPrune()),
          ),
          tasksProvider.overrideWith(_NoTasks.new),
          pendingInviterProvider.overrideWithValue(_Inviter()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                final handle =
                    ref.watch(currentProfileProvider).value?.username ?? '';
                return Column(
                  children: [
                    Text('guest:${ref.watch(isGuestProvider)}'),
                    Text('handle:$handle'),
                    // Profile's Friends row, as it decides.
                    TextButton(
                      onPressed: () {
                        if (!requireAccount(
                          context,
                          ref,
                          message: 'Create an account to add friends.',
                        )) {
                          return;
                        }
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const FriendsScreen(),
                          ),
                        );
                      },
                      child: const Text('Friends'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              const AuthScreen(startInSignUp: true),
                        ),
                      ),
                      child: const Text('sign up'),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.text('Friends')));
  }

  Future<void> signUpAndClaim(WidgetTester tester, String handle) async {
    await tester.tap(find.text('sign up'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'ada@example.com');
    await tester.enterText(find.byType(TextField).last, 'hunter22');
    await tester.tap(find.text('Create account').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, handle);
    await tester.tap(find.text('Claim handle'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
  }

  testWidgets('before: a guest, with no handle, and the Friends row says so', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('guest:true'), findsOneWidget);
    expect(find.text('handle:'), findsOneWidget);
    await tester.tap(find.text('Friends'));
    await tester.pumpAndSettle();
    expect(find.text('Create an account to add friends.'), findsOneWidget);
  });

  testWidgets(
    'after: an account everywhere, its handle shown and published, Friends open',
    (tester) async {
      final container = await pump(tester);
      await signUpAndClaim(tester, 'ada');

      expect(auth.signedUp, 1);
      // The stream never said a word about the upgrade.
      expect(container.read(isGuestProvider), isFalse);
      expect(find.text('guest:false'), findsOneWidget);
      expect(find.text('handle:ada'), findsOneWidget);

      // Published, with the handle just claimed.
      final published = await db.doc('publicProfiles/$me').get();
      expect(published.data()?['handle'], 'ada');

      // The Friends row opens Friends, and Friends is not gated.
      await tester.tap(find.text('Friends'));
      await tester.pumpAndSettle();
      expect(find.text('Create an account to add friends.'), findsNothing);
      expect(find.byType(FriendsScreen), findsOneWidget);
      expect(find.text('Set a handle first'), findsNothing);
    },
  );

  testWidgets('a handle claimed anywhere reaches every screen without a re-read', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('handle:'), findsOneWidget);
    // Written behind the app's back, as another screen's claim would be.
    await db.doc('users/$me/meta/profile').set({
      'username': 'cass',
      'displayName': 'Cass',
    });
    await tester.pumpAndSettle();
    expect(find.text('handle:cass'), findsOneWidget);
  });
}

/// The auth object: a guest until an email is linked, then an account with
/// the same uid — which is all `linkWithCredential` changes.
class _Auth implements AuthRepository {
  int signedUp = 0;
  bool anonymous = true;

  AuthSnapshot? now() => AuthSnapshot(uid: 'uid_me', isAnonymous: anonymous);

  @override
  User? get currentUser => null;

  @override
  bool get isAnonymous => anonymous;

  @override
  Future<void> signUpWithEmail(String email, String password) async {
    signedUp++;
    anonymous = false;
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

/// The stream's copy of a user: fixed when it was emitted, as the real
/// one is.
class _User implements User {
  const _User({required this.uid, required this.anonymous});

  @override
  final String uid;
  final bool anonymous;

  @override
  bool get isAnonymous => anonymous;

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _NoTasks extends TasksController {
  @override
  Future<List<Task>> build() async => const <Task>[];
}

class _NoPrune implements ContentPruner {
  @override
  dynamic noSuchMethod(Invocation i) => Future<void>.value();
}

class _Inviter implements PendingInviter {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> remember(String handle) async {}

  @override
  Future<void> clear() async {}
}
