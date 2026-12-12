import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sondr/features/auth/profile_repository.dart';

/// Claiming a handle when one is already held moves it: the old one is
/// given back in the same transaction. An account that changed its handle
/// used to keep both — the old one reserved for nobody, for ever.
void main() {
  const me = 'uid_me';
  const them = 'uid_them';
  late FakeFirebaseFirestore db;
  late ProfileRepository repo;

  Future<Map<String, dynamic>?> entry(String handle) async =>
      (await db.doc('usernames/$handle').get()).data();
  Future<String?> profileHandle(String uid) async =>
      (await db.doc('users/$uid/meta/profile').get()).data()?['username']
          as String?;

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = ProfileRepository(db);
  });

  test('a first claim reserves the handle and names it in the profile', () async {
    await repo.claimHandle(uid: me, handle: 'ada');
    expect(await entry('ada'), {'uid': me});
    expect(await profileHandle(me), 'ada');
  });

  test('claiming B after A gives A back: A free, B mine', () async {
    await repo.claimHandle(uid: me, handle: 'ada');
    final claimed = await repo.claimHandle(uid: me, handle: 'bea');
    expect(claimed.username, 'bea');
    expect(await entry('ada'), isNull, reason: 'the old handle is given back');
    expect(await entry('bea'), {'uid': me});
    expect(await profileHandle(me), 'bea');
  });

  test('and somebody else can then claim A', () async {
    await repo.claimHandle(uid: me, handle: 'ada');
    await repo.claimHandle(uid: me, handle: 'bea');
    await repo.claimHandle(uid: them, handle: 'ada');
    expect(await entry('ada'), {'uid': them});
    expect(await profileHandle(them), 'ada');
    expect(await entry('bea'), {'uid': me}, reason: 'mine is untouched');
  });

  test('a claim of a taken B fails and leaves A exactly as it was', () async {
    await repo.claimHandle(uid: them, handle: 'bea');
    await repo.claimHandle(uid: me, handle: 'ada');
    await expectLater(
      repo.claimHandle(uid: me, handle: 'bea'),
      throwsA(isA<HandleTakenException>()),
    );
    expect(await entry('ada'), {'uid': me});
    expect(await entry('bea'), {'uid': them});
    expect(await profileHandle(me), 'ada');
  });

  test('claiming the handle already held is not "taken", and moves nothing', () async {
    await repo.claimHandle(uid: me, handle: 'ada');
    final claimed = await repo.claimHandle(
      uid: me,
      handle: 'ada',
      displayName: 'Ada L',
    );
    expect(claimed.username, 'ada');
    expect(await entry('ada'), {'uid': me});
    final profile = (await db.doc('users/$me/meta/profile').get()).data()!;
    expect(profile['username'], 'ada');
    expect(profile['displayName'], 'Ada L');
  });

  test('an old handle the index gives to somebody else is not touched', () async {
    // A profile naming a handle that is not theirs — never released.
    await db.doc('users/$me/meta/profile').set({'username': 'cass'});
    await db.doc('usernames/cass').set({'uid': them});
    await repo.claimHandle(uid: me, handle: 'ada');
    expect(await entry('cass'), {'uid': them});
    expect(await entry('ada'), {'uid': me});
  });

  test('an old handle already gone is no obstacle', () async {
    await db.doc('users/$me/meta/profile').set({'username': 'gone'});
    await repo.claimHandle(uid: me, handle: 'ada');
    expect(await entry('ada'), {'uid': me});
    expect(await profileHandle(me), 'ada');
  });

  test('the profile is watched: every claim arrives on the stream', () async {
    final seen = <String?>[];
    final sub = repo.watch(me).listen((p) => seen.add(p?.username));
    await pumpEventQueue();
    await repo.claimHandle(uid: me, handle: 'ada');
    await pumpEventQueue();
    await repo.claimHandle(uid: me, handle: 'bea');
    await pumpEventQueue();
    await sub.cancel();
    expect(seen.first, isNull, reason: 'no profile yet');
    expect(seen, containsAllInOrder(['ada', 'bea']));
  });
}
