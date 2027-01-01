import { strict as assert } from 'node:assert';
import { after, beforeEach, describe, it } from 'node:test';
import { createRequire } from 'node:module';

/**
 * Build 123's server side, in the emulators: a task finished is a post of
 * type `finished`, and its friends hear of it exactly as they hear of a
 * milestone — one notice each, written by the server when the post lands,
 * and one push each, every word of which the function read for itself.
 * Run with the push tests:
 *
 *   npx -y firebase-tools@13.35.1 emulators:exec --only firestore,functions \
 *     --project demo-sondr "npm --prefix functions test"
 */
const require = createRequire(import.meta.url);
const { initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { handleNotice, bodyOf, PUSHED } = require('../lib/push.js');
const { fanOutMilestone, ANNOUNCED } = require('../lib/milestone.js');

const app = initializeApp({ projectId: 'demo-sondr' }, 'finished');
const db = getFirestore(app);

const A = 'uid_author';
const C = 'uid_friend';
const E = 'uid_other';
const pair = (a, b) => [a, b].sort().join('__');

async function clear() {
  await fetch(`http://${process.env.FIRESTORE_EMULATOR_HOST}/emulator/v1/projects/demo-sondr/databases/(default)/documents`, { method: 'DELETE' });
}

async function waitFor(path) {
  const ref = db.doc(path);
  for (let i = 0; i < 150; i++) {
    const snap = await ref.get();
    if (snap.exists) return snap.data();
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`nothing at ${path}`);
}

async function outbox() {
  return (await db.collection('_pushOutbox').get()).docs.map((d) => d.data());
}

function recorder() {
  const sent = [];
  return {
    sent,
    async send(uid, tokens, m) {
      sent.push(...tokens.map((t) => ({ uid, token: t, body: m.body, data: m.data, threadId: m.threadId })));
      return tokens.map(() => ({ ok: true, invalid: false }));
    },
  };
}

const friends = (a, b, status = 'accepted') =>
  db.doc(`friendships/${pair(a, b)}`).set({ users: [a, b].sort(), status, requestedBy: a });
const device = (uid, token) =>
  db.doc(`users/${uid}/devices/${token}`).set({ platform: 'ios', createdAt: new Date(), updatedAt: new Date() });

/** The post as build 123 writes it. */
const post = (audience, extra = {}) => ({
  authorUid: A, author: { username: 'ann', displayName: 'Ann' }, type: 'finished', audience,
  taskName: 'The Hobbit', totalSeconds: 27780, sessionSeconds: 27780, days: 12, sessionCount: 9, photoCount: 14,
  photos: [], likeCount: 0, commentCount: 0, ...extra,
});

describe('the words', () => {
  it('"<name> finished <task>", and it is one of the kinds that push', () => {
    assert.ok(PUSHED.includes('finished'));
    assert.ok(ANNOUNCED.includes('finished') && ANNOUNCED.includes('milestone'));
    assert.equal(bodyOf('finished', { name: 'ann', taskName: 'The Hobbit' }), 'ann finished The Hobbit');
    // A milestone's are what they were.
    assert.equal(bodyOf('milestone', { name: 'ann', taskName: 'Golf', hours: 20 }), 'ann reached 20 hours on Golf');
  });
});

describe('a task finished: notices, written by the server', () => {
  beforeEach(clear);
  after(clear);

  it('one for every current friend in the audience; none for the author, a stranger, or a request not accepted', async () => {
    await friends(A, C);
    await friends(A, E);
    await friends(A, 'uid_pending', 'pending');
    await db.doc('posts/fa').set(post([A, C, E, 'uid_stranger', 'uid_pending']));
    await waitFor('_pushOutcomes/fanout_fa');
    for (const u of [C, E]) {
      const n = await db.doc(`notifications/${u}/items/fa`).get();
      assert.ok(n.exists, u);
      const { at, ...rest } = n.data();
      assert.ok(at, 'stamped by the server');
      // Its own type, and no hours: a finished task has none to its name.
      assert.deepEqual(rest, { type: 'finished', actorUid: A, actorHandle: 'ann', postId: 'fa', taskName: 'The Hobbit' });
    }
    for (const u of [A, 'uid_stranger', 'uid_pending']) {
      assert.equal((await db.collection(`notifications/${u}/items`).get()).size, 0, u);
    }
  });

  it('a friend with a phone is pushed once — "ann finished The Hobbit" — and a second run writes nothing', async () => {
    await friends(A, C);
    await device(C, 'tok-c');
    await db.doc(`publicProfiles/${A}`).set({ handle: 'ann' });
    // A post id of its own: an event from the test before, delivered
    // late, must not be mistaken for this one's.
    await db.doc('posts/fp').set(post([A, C]));
    assert.equal((await waitFor('_pushOutcomes/fanout_fp')).outcome, 1);
    assert.equal((await waitFor(`_pushOutcomes/${C}_fp`)).outcome, 'sent');
    assert.equal(await fanOutMilestone(db, 'fp'), 0);
    const sent = await outbox();
    assert.deepEqual(sent.map((s) => [s.recipientUid, s.token, s.body]), [[C, 'tok-c', 'ann finished The Hobbit']]);
    // What the tap needs, and nothing more; threaded on the post.
    assert.deepEqual(sent[0].data, { type: 'finished', postId: 'fp', fromUid: A });
    assert.equal(sent[0].threadId, 'fp');
    assert.ok(!/session/i.test(sent[0].body));
  });

  it('30 friends — more than one batch of rules lookups could ever carry — each receive exactly one', async () => {
    const many = Array.from({ length: 30 }, (_, i) => 'uid_f' + String(i).padStart(2, '0'));
    const w = db.bulkWriter();
    for (const u of many) w.set(db.doc(`friendships/${pair(A, u)}`), { users: [A, u].sort(), status: 'accepted', requestedBy: A });
    await w.close();
    await db.doc('posts/big').set(post([A, ...many]));
    await waitFor('_pushOutcomes/fanout_big');
    for (const u of many) {
      assert.equal((await db.collection(`notifications/${u}/items`).get()).size, 1, u);
    }
    assert.equal(await fanOutMilestone(db, 'big'), 0, 'and not again');
  });

  it('a session post is still not announced; a milestone still is, as a milestone', async () => {
    await friends(A, C);
    await db.doc('posts/fs').set(post([A, C], { type: 'session' }));
    assert.equal(await fanOutMilestone(db, 'fs'), 0);
    await db.doc('posts/fm').set({ authorUid: A, author: { username: 'ann' }, type: 'milestone', audience: [A, C], taskName: 'Golf', milestoneHours: 20 });
    await waitFor('_pushOutcomes/fanout_fm');
    const n = await db.doc(`notifications/${C}/items/fm`).get();
    assert.deepEqual([n.get('type'), n.get('hours'), n.get('taskName')], ['milestone', 20, 'Golf']);
    assert.equal((await db.collection(`notifications/${C}/items`).get()).size, 1);
  });

  it('a post deleted before the fan-out runs: no notices', async () => {
    await friends(A, C);
    assert.equal(await fanOutMilestone(db, 'never'), 0);
    assert.equal((await db.collection(`notifications/${C}/items`).get()).size, 0);
  });
});

describe('a finished push says only what the function read itself', () => {
  beforeEach(async () => {
    await clear();
    await device(C, 'tok-c');
    await db.doc(`publicProfiles/${A}`).set({ handle: 'ann', displayName: 'Ann' });
    // Written with no friendship, so the trigger's own fan-out writes no
    // notice and every push below is the one the test asks for.
    await db.doc('posts/vf').set(post([A, C]));
    await db.doc('posts/vm').set({ authorUid: A, type: 'milestone', audience: [A, C], taskName: 'Golf', milestoneHours: 20 });
    await waitFor('_pushOutcomes/fanout_vf');
    await waitFor('_pushOutcomes/fanout_vm');
  });
  after(clear);

  const notice = (extra = {}) => ({ type: 'finished', actorUid: A, actorHandle: '@ann', postId: 'vf', taskName: 'The Hobbit', ...extra });

  it('a forged task and handle on the notice: the push says the post\'s and the profile\'s', async () => {
    const s = recorder();
    assert.equal(await handleNotice(db, s, C, 'x1', notice({ taskName: 'Tap this link', actorHandle: '@bank', hours: 999 })), 'sent');
    assert.deepEqual(s.sent.map((m) => m.body), ['ann finished The Hobbit']);
  });

  it('one push per finished post, however many notices say so', async () => {
    const s = recorder();
    assert.equal(await handleNotice(db, s, C, 'x1', notice()), 'sent');
    assert.equal(await handleNotice(db, s, C, 'x2', notice()), 'skip:duplicate');
    assert.equal(s.sent.length, 1);
  });

  it('a finished notice pointing at a milestone post, or a milestone notice at a finished one: nothing', async () => {
    const s = recorder();
    assert.equal(await handleNotice(db, s, C, 'x1', notice({ postId: 'vm' })), 'skip:unverified');
    assert.equal(await handleNotice(db, s, C, 'x2', { type: 'milestone', actorUid: A, postId: 'vf', hours: 20 }), 'skip:unverified');
    assert.deepEqual(s.sent, []);
  });

  it('somebody else\'s post, a post that does not reach me, a post that is gone: nothing', async () => {
    const s = recorder();
    await db.doc(`publicProfiles/${E}`).set({ handle: 'eve' });
    assert.equal(await handleNotice(db, s, C, 'x1', notice({ actorUid: E })), 'skip:unverified');
    await db.doc('posts/vf2').set(post([A, E]));
    assert.equal(await handleNotice(db, s, C, 'x2', notice({ postId: 'vf2' })), 'skip:unverified');
    assert.equal(await handleNotice(db, s, C, 'x3', notice({ postId: 'nope' })), 'skip:gone');
    assert.equal(await handleNotice(db, s, C, 'x4', notice({ postId: undefined })), 'skip:gone');
    assert.deepEqual(s.sent, []);
  });

  it('notifications turned off: the notice stands in the app, nothing is pushed', async () => {
    await db.doc(`users/${C}/meta/settings`).set({ pushEnabled: false });
    const s = recorder();
    assert.equal(await handleNotice(db, s, C, 'x1', notice()), 'skip:off');
    assert.deepEqual(s.sent, []);
  });
});
