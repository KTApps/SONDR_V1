import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/core/backend.dart';
import 'package:sondr/core/theme/app_theme.dart';
import 'package:sondr/core/theme/greyscale_tokens.dart';
import 'package:sondr/features/feed/milestone_hints.dart';
import 'package:sondr/features/feed/models/post.dart';
import 'package:sondr/features/feed/posts_repository.dart';
import 'package:sondr/features/feed/single_post_screen.dart';
import 'package:sondr/features/feed/widgets/comments_sheet.dart';
import 'package:sondr/features/friends/friends_repository.dart';
import 'package:sondr/features/friends/models/friendship.dart';
import 'package:sondr/features/profile/other_profile_screen.dart';
import 'package:sondr/features/push/push_ask.dart';
import 'package:sondr/features/push/push_platform.dart';
import 'package:sondr/features/push/push_settings.dart';
import 'package:sondr/shared/blur_sheet.dart';

/// Push notifications, on the phone: when we ask, what we ask, what a
/// tapped push opens, and the token kept on the account.
void main() {
  const none = PushAskState();

  group('when to ask', () {
    bool ask(PushAskEvent e, PushAskState s, {PushPermission p = PushPermission.notDetermined, bool friend = true}) =>
        shouldAskForPush(e, permission: p, state: s, hasFriend: friend);

    test('a first friend: asked once', () {
      expect(ask(PushAskEvent.friend, none, friend: false), isTrue);
      expect(ask(PushAskEvent.friend, const PushAskState(firstShown: true)), isFalse);
    });

    test('a launch with friends already: asked once; with none, not at launch', () {
      expect(ask(PushAskEvent.launch, none), isTrue);
      expect(ask(PushAskEvent.launch, none, friend: false), isFalse);
      expect(ask(PushAskEvent.launch, const PushAskState(firstShown: true)), isFalse);
    });

    test('after one "Not now", the next share asks once more; a second "Not now" is the last', () {
      expect(ask(PushAskEvent.share, none), isFalse, reason: 'a share is never the first question');
      const once = PushAskState(firstShown: true, declines: 1);
      expect(ask(PushAskEvent.share, once), isTrue);
      expect(ask(PushAskEvent.share, const PushAskState(firstShown: true, secondShown: true, declines: 1)), isFalse);
      const twice = PushAskState(firstShown: true, secondShown: true, declines: 2);
      for (final e in PushAskEvent.values) {
        expect(ask(e, twice), isFalse, reason: 'never a third: $e');
      }
    });

    test('once iOS has answered, never our sheet again', () {
      for (final p in [PushPermission.authorized, PushPermission.denied]) {
        for (final e in PushAskEvent.values) {
          expect(ask(e, none, p: p), isFalse);
        }
      }
    });
  });

  group('the sheet and its moments', () {
    late _Platform platform;
    late _Backend backend;
    late _Store store;
    late StreamController<List<Friendship>> friendships;
    late _Posts posts;

    setUp(() {
      platform = _Platform();
      backend = _Backend();
      store = _Store();
      friendships = StreamController<List<Friendship>>.broadcast();
      posts = _Posts();
    });
    tearDown(() => friendships.close());

    Friendship friendship(String status, {String requestedBy = 'me'}) => Friendship(
      id: 'f1',
      users: const ['cass', 'me'],
      requestedBy: requestedBy,
      status: status == 'accepted' ? FriendshipStatus.accepted : FriendshipStatus.pending,
      profiles: const {},
    );

    Future<ProviderContainer> host(
      WidgetTester tester, {
      ValueNotifier<bool>? settled,
      List<Friendship> initial = const [],
      double textScale = 1.0,
    }) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          currentUidProvider.overrideWithValue('me'),
          pushPlatformProvider.overrideWithValue(platform),
          pushBackendProvider.overrideWithValue(backend),
          pushAskStoreProvider.overrideWithValue(store),
          postsRepositoryProvider.overrideWithValue(posts),
          milestoneHintsProvider.overrideWithValue(MemoryMilestoneHints(const MilestoneHintState(tapped: true))),
          friendshipsProvider.overrideWith((ref) async* {
            yield initial;
            yield* friendships.stream;
          }),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: settled ?? ValueNotifier(true),
              builder: (_, on, _) => PushHost(settled: on, child: const Center(child: Text('shell'))),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      return ProviderScope.containerOf(tester.element(find.text('shell', skipOffstage: false)));
    }

    testWidgets('a first friend (a request sent): the question, worded and ordered as on the board', (tester) async {
      await host(tester);
      expect(find.byType(BlurSheet), findsNothing);
      friendships.add([friendship('pending')]);
      await tester.pumpAndSettle();
      expect(find.text(kPushAskTitle), findsOneWidget);
      expect(find.text('Know when friends comment or reach a milestone?'), findsOneWidget);
      expect(find.text('Comments, replies, milestones and friend requests.'), findsOneWidget);
      final turnOn = tester.widget<Text>(find.text('Turn on'));
      final notNow = tester.widget<Text>(find.text('Not now'));
      final tokens = GreyscaleTokens.of(tester.element(find.text('Turn on')));
      expect(turnOn.style!.fontWeight, FontWeight.w700);
      expect(turnOn.style!.color, tokens.textPrimary);
      expect(notNow.style!.color, tokens.textTertiary);
      expect(tester.getRect(find.text('Turn on')).bottom, lessThan(tester.getRect(find.text('Not now')).top));
      expect(find.text('Back'), findsNothing, reason: '"Not now" is the way out');
      expect(platform.requested, 0, reason: "never Apple's prompt cold");
    });

    testWidgets('a request accepted counts as a first friend too', (tester) async {
      await host(tester, initial: [friendship('pending', requestedBy: 'cass')]);
      expect(find.byType(BlurSheet), findsNothing, reason: "someone else's request is not mine");
      friendships.add([friendship('accepted', requestedBy: 'cass')]);
      await tester.pumpAndSettle();
      expect(find.text(kPushAskTitle), findsOneWidget);
    });

    testWidgets('"Turn on": Apple\'s prompt; allowed → on; refused → off', (tester) async {
      platform.answer = PushPermission.authorized;
      await host(tester);
      friendships.add([friendship('pending')]);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Turn on'));
      await tester.pumpAndSettle();
      expect(platform.requested, 1);
      expect(backend.enabled, isTrue);

      platform = _Platform()..answer = PushPermission.denied;
      backend = _Backend();
      store = _Store();
      await host(tester);
      friendships.add([friendship('pending')]);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Turn on'));
      await tester.pumpAndSettle();
      expect(backend.enabled, isFalse);
    });

    testWidgets('an existing user with a friend: once, as the launch settles (after What\'s new)', (tester) async {
      final settled = ValueNotifier(false);
      final container = await host(tester, settled: settled, initial: [friendship('accepted', requestedBy: 'cass')]);
      expect(find.byType(BlurSheet), findsNothing, reason: "not while What's new is up");
      expect(container.read(friendsProvider), isNotEmpty);
      // What's new closes.
      settled.value = true;
      await tester.pumpAndSettle();
      expect(find.text(kPushAskTitle), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(store.state.declines, 1);
      // The next launch: not again.
      await host(tester, initial: [friendship('accepted', requestedBy: 'cass')]);
      expect(find.byType(BlurSheet), findsNothing);
    });

    testWidgets('after one "Not now": asked again after the next share; after a second, never', (tester) async {
      store.state = const PushAskState(firstShown: true, declines: 1);
      final c = await host(tester);
      c.read(pushShareSignalProvider.notifier).shared();
      await tester.pumpAndSettle();
      expect(find.text(kPushAskTitle), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(store.state.declines, 2);
      c.read(pushShareSignalProvider.notifier).shared();
      await tester.pumpAndSettle();
      expect(find.byType(BlurSheet), findsNothing, reason: 'never a third');
      friendships.add([friendship('accepted')]);
      await tester.pumpAndSettle();
      expect(find.byType(BlurSheet), findsNothing);
    });

    testWidgets('a guest is never asked', (tester) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          currentUidProvider.overrideWithValue('me'),
          pushPlatformProvider.overrideWithValue(platform),
          pushBackendProvider.overrideWithValue(null),
          pushAskStoreProvider.overrideWithValue(store),
          friendshipsProvider.overrideWith((ref) async* {
            yield const <Friendship>[];
            yield* friendships.stream;
          }),
        ],
        child: MaterialApp(home: Scaffold(body: PushHost(settled: true, child: const Text('shell')))),
      ));
      await tester.pumpAndSettle();
      friendships.add([friendship('pending')]);
      await tester.pumpAndSettle();
      expect(find.byType(BlurSheet), findsNothing);
    });

    for (final scale in [0.824, 1.0, 1.235]) {
      testWidgets('the question at text size $scale: whole, nothing cut', (tester) async {
        await host(tester, textScale: scale);
        friendships.add([friendship('pending')]);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        for (final t in [kPushAskTitle, kPushAskBody, 'Turn on', 'Not now']) {
          final r = tester.getRect(find.text(t));
          expect(r.left, greaterThanOrEqualTo(0));
          expect(r.right, lessThanOrEqualTo(390));
          expect(r.bottom, lessThanOrEqualTo(844));
        }
      });
    }

    group('a tapped push', () {
      final post = SessionPost(
        id: 'p1', authorUid: 'me', author: const PostAuthor(username: 'me', displayName: ''),
        createdAt: DateTime(2026, 12, 1), caption: null, taskName: 'Golf', sessionSeconds: 600,
      );
      final milestone = MilestonePost(
        id: 'm1', authorUid: 'cass', author: const PostAuthor(username: 'cass', displayName: ''),
        createdAt: DateTime(2026, 12, 1), caption: null, taskName: 'Golf', milestoneHours: 20, totalHours: 20,
      );

      test('where each kind goes', () {
        expect(pushDestinationOf('request'), PushDestination.profile);
        expect(pushDestinationOf('accepted'), PushDestination.profile);
        expect(pushDestinationOf('invite'), PushDestination.profile);
        expect(pushDestinationOf('comment'), PushDestination.comments);
        expect(pushDestinationOf('reply'), PushDestination.comments);
        expect(pushDestinationOf('milestone'), PushDestination.post);
        expect(pushDestinationOf('like'), isNull);
        expect(PushTap.fromData({'type': 'comment', 'postId': 'p1', 'commentId': 'c1', 'fromUid': 'cass'}),
            const PushTap(type: 'comment', postId: 'p1', commentId: 'c1', fromUid: 'cass'));
        expect(PushTap.fromData({'nothing': 'here'}), isNull);
      });

      for (final cold in [true, false]) {
        final how = cold ? 'cold' : 'warm';
        // Already asked: the launch question is not what is being tested.
        setUp(() => store.state = const PushAskState(firstShown: true, declines: 2));
        testWidgets('$how: a comment opens the post with its comments', (tester) async {
          posts.post = post;
          if (cold) platform.initial = const PushTap(type: 'comment', postId: 'p1', commentId: 'c1', fromUid: 'cass');
          await host(tester, initial: [friendship('accepted')]);
          if (!cold) {
            platform.tapNow(const PushTap(type: 'reply', postId: 'p1', commentId: 'c1', fromUid: 'cass'));
          }
          await tester.pumpAndSettle();
          expect(find.byType(SinglePostScreen), findsOneWidget);
          expect(tester.widget<CommentsSheet>(find.byType(CommentsSheet)).postId, 'p1');
          expect(find.text(kPushAskTitle), findsNothing, reason: 'a tap is not the moment to ask');
        });

        testWidgets('$how: a milestone opens the milestone post', (tester) async {
          posts.post = milestone;
          const tap = PushTap(type: 'milestone', postId: 'm1', fromUid: 'cass');
          if (cold) platform.initial = tap;
          await host(tester, initial: [friendship('accepted')]);
          if (!cold) platform.tapNow(tap);
          await tester.pumpAndSettle();
          expect(tester.widget<SinglePostScreen>(find.byType(SinglePostScreen)).post.id, 'm1');
          expect(find.byType(CommentsSheet), findsNothing);
        });

        for (final type in ['request', 'accepted', 'invite']) {
          testWidgets('$how: $type opens their profile', (tester) async {
            final tap = PushTap(type: type, fromUid: 'cass');
            if (cold) platform.initial = tap;
            await host(tester, initial: [friendship('accepted')]);
            if (!cold) platform.tapNow(tap);
            // The tap arrives on a stream, then the route is pushed.
            for (var i = 0; i < 3; i++) {
              await tester.pump();
            }
            await tester.pump(const Duration(milliseconds: 400));
            expect(tester.widget<OtherProfileScreen>(find.byType(OtherProfileScreen)).uid, 'cass');
          });
        }
      }
    });
  });

  group('the token on the account', () {
    test('allowed: written; a new token replaces the old; sign-out takes it off', () async {
      final platform = _Platform()..current = PushPermission.authorized;
      final backend = _Backend();
      final container = ProviderContainer(overrides: [
        pushPlatformProvider.overrideWithValue(platform),
        pushBackendProvider.overrideWithValue(backend),
      ]);
      addTearDown(container.dispose);
      await container.read(pushPermissionProvider.future);
      final registrar = container.read(pushRegistrarProvider);
      await Future<void>.delayed(Duration.zero);
      await registrar.settle();
      expect(backend.tokens, {'tok-1'});

      platform.refresh.add('tok-2');
      await Future<void>.delayed(Duration.zero);
      await registrar.settle();
      expect(backend.tokens, {'tok-2'}, reason: 'the old one goes when the new one lands');

      await registrar.unregister();
      expect(backend.tokens, isEmpty);
    });

    test('never asked, or refused: nothing written', () async {
      for (final p in [PushPermission.notDetermined, PushPermission.denied]) {
        final platform = _Platform()..current = p;
        final backend = _Backend();
        final container = ProviderContainer(overrides: [
          pushPlatformProvider.overrideWithValue(platform),
          pushBackendProvider.overrideWithValue(backend),
        ]);
        addTearDown(container.dispose);
        await container.read(pushPermissionProvider.future);
        await container.read(pushRegistrarProvider).settle();
        expect(backend.tokens, isEmpty);
      }
    });

    test('sign-out takes off a token this launch never wrote', () async {
      // Under the account from an earlier launch; this one was never
      // allowed to register (iOS's answer read as "not yet").
      final platform = _Platform()..current = PushPermission.notDetermined;
      final backend = _Backend()..tokens.add('tok-1');
      final container = ProviderContainer(overrides: [
        pushPlatformProvider.overrideWithValue(platform),
        pushBackendProvider.overrideWithValue(backend),
      ]);
      addTearDown(container.dispose);
      await container.read(pushPermissionProvider.future);
      final registrar = container.read(pushRegistrarProvider);
      await registrar.settle();
      expect(backend.tokens, {'tok-1'}, reason: 'nothing written, nothing removed, by the launch');

      await registrar.unregister();
      expect(backend.tokens, isEmpty, reason: 'the phone was left on the account');
    });

    test('sign-out takes off both the token it wrote and the one the phone has now', () async {
      final platform = _Platform()..current = PushPermission.authorized;
      final backend = _Backend();
      final container = ProviderContainer(overrides: [
        pushPlatformProvider.overrideWithValue(platform),
        pushBackendProvider.overrideWithValue(backend),
      ]);
      addTearDown(container.dispose);
      await container.read(pushPermissionProvider.future);
      final registrar = container.read(pushRegistrarProvider);
      await Future<void>.delayed(Duration.zero);
      await registrar.settle();
      // The phone's token moved without this launch hearing of it, and an
      // earlier launch had left the new one behind too.
      platform.tokenValue = 'tok-9';
      backend.tokens.add('tok-9');

      await registrar.unregister();
      expect(backend.tokens, isEmpty);
    });

    test('no token yet at launch: the one that arrives later is still written', () async {
      final platform = _Platform()
        ..current = PushPermission.authorized
        ..tokenValue = null;
      final backend = _Backend();
      final container = ProviderContainer(overrides: [
        pushPlatformProvider.overrideWithValue(platform),
        pushBackendProvider.overrideWithValue(backend),
      ]);
      addTearDown(container.dispose);
      await container.read(pushPermissionProvider.future);
      final registrar = container.read(pushRegistrarProvider);
      await Future<void>.delayed(Duration.zero);
      await registrar.settle();
      expect(backend.tokens, isEmpty);

      platform.refresh.add('tok-late');
      await Future<void>.delayed(Duration.zero);
      await registrar.settle();
      expect(backend.tokens, {'tok-late'}, reason: 'nothing was listening for it');

      await registrar.unregister();
      expect(backend.tokens, isEmpty);
    });

    test('a guest has no backend, so nothing is written', () async {
      final platform = _Platform()..current = PushPermission.authorized;
      final container = ProviderContainer(overrides: [
        pushPlatformProvider.overrideWithValue(platform),
        pushBackendProvider.overrideWithValue(null),
      ]);
      addTearDown(container.dispose);
      await container.read(pushPermissionProvider.future);
      await container.read(pushRegistrarProvider).settle();
      expect(platform.tokenReads, 0);
    });
  });

  // Audit before 122, item 9. Signing out waits three seconds for the
  // token to come off the account and then signs out regardless. On a slow
  // connection it had not, and the phone — a guest's now, who cannot touch
  // another account's documents — went on receiving that account's pushes.
  group('a sign-out that could not take the phone off the account', () {
    late _Platform platform;
    late _Left left;

    /// One launch: [backend] null is a guest.
    Future<PushRegistrar> launch({required String uid, PushBackend? backend}) async {
      final container = ProviderContainer(overrides: [
        pushPlatformProvider.overrideWithValue(platform),
        pushBackendProvider.overrideWithValue(backend),
        pushLeftStoreProvider.overrideWithValue(left),
        currentUidProvider.overrideWithValue(uid),
      ]);
      addTearDown(container.dispose);
      await container.read(pushPermissionProvider.future);
      final registrar = container.read(pushRegistrarProvider);
      // The phone's memory is read to one side; let it be acted on.
      for (var i = 0; i < 3; i++) {
        await Future<void>.delayed(Duration.zero);
        await registrar.settle();
      }
      return registrar;
    }

    /// Ada signs out on a connection that never answers.
    Future<_Backend> slowSignOut() async {
      final ada = _Backend()..stuck = true;
      final registrar = await launch(uid: 'ada', backend: ada);
      expect(ada.tokens, {'tok-1'});
      await registrar.unregister();
      expect(ada.tokens, {'tok-1'}, reason: 'still on the account');
      return ada;
    }

    setUp(() {
      platform = _Platform()..current = PushPermission.authorized;
      left = _Left();
    });

    test('the sign-out is not held past the wait, and the phone remembers', () async {
      final clock = Stopwatch()..start();
      await slowSignOut();
      expect(clock.elapsed, lessThan(kPushRemoveWait + const Duration(seconds: 2)));
      expect(left.uid, 'ada');
    });

    test('the next launch, still a guest: the token is given up, once', () async {
      await slowSignOut();
      await launch(uid: 'guest-1');
      expect(platform.discarded, ['tok-1'], reason: 'a push to it reaches nothing now');
      expect(left.uid, isNull);

      await launch(uid: 'guest-1');
      expect(platform.discarded, ['tok-1'], reason: 'nothing owed, nothing given up');
    });

    test('no connection at that launch either: still owed, done at the one after', () async {
      await slowSignOut();
      platform.online = false;
      await launch(uid: 'guest-1');
      expect(platform.discarded, isEmpty);
      expect(left.uid, 'ada');

      platform.online = true;
      await launch(uid: 'guest-1');
      expect(platform.discarded, ['tok-1']);
      expect(left.uid, isNull);
    });

    test('the account signs back in instead: the token is kept, and theirs', () async {
      final ada = await slowSignOut();
      ada.stuck = false;
      await launch(uid: 'ada', backend: ada);
      expect(platform.discarded, isEmpty);
      expect(ada.tokens, {'tok-1'});
      expect(left.uid, isNull);
    });

    test('somebody else signs in: the old token is given up and they get the new one', () async {
      final ada = await slowSignOut();
      final ben = _Backend();
      await launch(uid: 'ben', backend: ben);
      expect(platform.discarded, ['tok-1']);
      expect(ben.tokens, {'fresh-1'});
      expect(ada.tokens, {'tok-1'}, reason: 'dead: nothing sent to it arrives');
    });

    test('a sign-out that worked owes nothing', () async {
      final ada = _Backend();
      final registrar = await launch(uid: 'ada', backend: ada);
      await registrar.unregister();
      await Future<void>.delayed(Duration.zero);
      expect(ada.tokens, isEmpty);
      expect(left.uid, isNull);
      await launch(uid: 'guest-1');
      expect(platform.discarded, isEmpty);
    });
  });
}

/// The phone's memory of an account it could not be taken off.
class _Left implements PushLeftStore {
  String? uid;
  @override
  Future<String?> read() async => uid;
  @override
  Future<void> write(String uid) async => this.uid = uid;
  @override
  Future<void> clear() async => uid = null;
}

class _Platform implements PushPlatform {
  PushPermission current = PushPermission.notDetermined;
  PushPermission answer = PushPermission.authorized;
  int requested = 0;
  int tokenReads = 0;

  /// What iOS hands over; null before it has.
  String? tokenValue = 'tok-1';
  PushTap? initial;
  final StreamController<String> refresh = StreamController<String>.broadcast();
  final StreamController<PushTap> _taps = StreamController<PushTap>.broadcast();

  void tapNow(PushTap t) => _taps.add(t);

  @override
  Future<PushPermission> permission() async => current;
  @override
  Future<PushPermission> request() async {
    requested++;
    current = answer;
    return answer;
  }

  @override
  Future<String?> token() async {
    tokenReads++;
    return tokenValue;
  }

  @override
  Stream<String> get tokenRefresh => refresh.stream;
  @override
  Future<PushTap?> initialTap() async {
    final t = initial;
    initial = null;
    return t;
  }

  @override
  Stream<PushTap> get taps => _taps.stream;
  @override
  Future<void> showInForeground() async {}

  /// Whether giving the token up can reach Firebase.
  bool online = true;
  final List<String> discarded = [];
  @override
  Future<void> discardToken() async {
    if (!online) throw StateError('offline');
    final was = tokenValue;
    if (was != null) discarded.add(was);
    tokenValue = 'fresh-${discarded.length}';
  }
}

class _Backend implements PushBackend {
  bool? enabled;
  final Set<String> tokens = {};
  @override
  Stream<bool> watchEnabled() async* {
    yield enabled ?? true;
  }

  @override
  Future<void> setEnabled(bool on) async => enabled = on;
  @override
  Future<void> saveToken(String token) async => tokens.add(token);
  /// A connection that never answers: the removal waits for ever.
  bool stuck = false;
  @override
  Future<void> removeToken(String token) async {
    if (stuck) return Completer<void>().future;
    tokens.remove(token);
  }
}

class _Store implements PushAskStore {
  PushAskState state = const PushAskState();
  @override
  Future<PushAskState> read() async => state;
  @override
  Future<void> write(PushAskState s) async => state = s;
}

class _Posts implements PostsRepository {
  Post? post;
  @override
  Future<Post?> fetchPost(String postId) async => post?.id == postId ? post : null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
