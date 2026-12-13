import { strict as assert } from 'node:assert';
import { after, before, beforeEach, describe, it } from 'node:test';
import { createRequire } from 'node:module';

/**
 * The push function, end to end in the emulators: a notice is written
 * where the app writes it, the real trigger fires, and what it would have
 * sent lands in `_pushOutbox` (the emulator's stand-in for FCM). Run with
 *
 *   npx -y firebase-tools@13.35.1 emulators:exec --only firestore,functions \
 *     --project demo-sondr "npm --prefix functions test"
 */
const require = createRequire(import.meta.url);
const { initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { handleNotice } = require('../lib/push.js');

const app = initializeApp({ projectId: 'demo-sondr' });
const db = getFirestore(app);

const A = 'uid_author';
const C = 'uid_friend';
const E = 'uid_other';

async function clear() {
  await fetch(`http://${process.env.FIRESTORE_EMULATOR_HOST}/emulator/v1/projects/demo-sondr/databases/(default)/documents`, { method: 'DELETE' });
}

/** The function's answer for one notice, once it has given one. */
async function outcomeOf(uid, id) {
  const ref = db.doc(`_pushOutcomes/${uid}_${id}`);
  for (let i = 0; i < 150; i++) {
    const snap = await ref.get();
    if (snap.exists) return snap.get('outcome');
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`no outcome for ${uid}/${id}`);
}

async function outbox() {
  const snap = await db.collection('_pushOutbox').get();
  return snap.docs.map((d) => d.data());
}

async function notify(uid, id, fields) {
  await db.doc(`notifications/${uid}/items/${id}`).set({ at: new Date(), actorUid: C, actorHandle: '@cass', ...fields });
  return outcomeOf(uid, id);
}

async function device(uid, token) {
  await db.doc(`users/${uid}/devices/${token}`).set({ platform: 'ios', createdAt: new Date(), updatedAt: new Date() });
}

describe('push on a new notice', () => {
  before(async () => { await clear(); });
  beforeEach(async () => {
    await clear();
    await device(A, 'tok-a1');
    await device(A, 'tok-a2');
    // Somebody else's phone, which must never hear A's notices.
    await device(E, 'tok-e');
    // The sender's public profile: where the name comes from.
    await db.doc(`publicProfiles/${C}`).set({ handle: 'cass', displayName: 'Cass', hours: 3 });
    // A's post with C's comment on it; C's milestone, reaching A.
    await db.doc('posts/p').set({ authorUid: A, audience: [A, C], type: 'session', taskName: 'Golf' });
    await db.doc('posts/p/comments/c1').set({ authorUid: C, text: 'Lovely swing', audience: [A, C] });
    await db.doc('posts/m').set({ authorUid: C, audience: [A, C], type: 'milestone', taskName: 'Golf', milestoneHours: 20 });
  });
  after(async () => { await clear(); });

  const cases = [
    ['request', {}, 'cass sent you a friend request', undefined],
    ['accepted', {}, 'cass accepted your friend request', undefined],
    ['invite', {}, 'cass joined sondr from your link', undefined],
    ['comment', { postId: 'p', commentId: 'c1' }, 'cass commented: Lovely swing', 'p'],
    ['reply', { postId: 'p', commentId: 'c1' }, 'cass replied: Lovely swing', 'p'],
    ['milestone', { postId: 'm', taskName: 'Golf', hours: 20 }, 'cass reached 20 hours on Golf', 'm'],
  ];
  for (const [type, fields, body, thread] of cases) {
    it(`${type}: "${body}", to the recipient's phones only`, async () => {
      assert.equal(await notify(A, `n-${type}`, { type, ...fields }), 'sent');
      const sent = await outbox();
      assert.deepEqual(sent.map((s) => s.token).sort(), ['tok-a1', 'tok-a2']);
      for (const s of sent) {
        assert.equal(s.recipientUid, A);
        assert.equal(s.title, 'sondr');
        assert.equal(s.body, body);
        assert.equal(s.threadId, thread ?? null);
        assert.equal(s.data.type, type);
        assert.equal(s.data.fromUid, C);
        // What the tap needs, and nothing more.
        assert.deepEqual(Object.keys(s.data).sort(), ['fromUid', 'type', ...Object.keys(fields).filter((k) => k === 'postId' || k === 'commentId')].sort());
        assert.ok(!/session/i.test(s.body));
        assert.ok(!s.body.includes('@'));
      }
    });
  }

  it('a like never pushes', async () => {
    assert.equal(await notify(A, 'n-like', { type: 'like', postId: 'p' }), 'skip:type');
    assert.deepEqual(await outbox(), []);
  });

  it('pushEnabled false: nothing', async () => {
    await db.doc(`users/${A}/meta/settings`).set({ pushEnabled: false });
    assert.equal(await notify(A, 'n-off', { type: 'request' }), 'skip:off');
    assert.deepEqual(await outbox(), []);
  });

  it('pushEnabled missing is on', async () => {
    await db.doc(`users/${A}/meta/settings`).set({ showInSession: true });
    assert.equal(await notify(A, 'n-on', { type: 'request' }), 'sent');
  });

  it('a comment deleted before the push: nothing', async () => {
    await db.doc('posts/p/comments/c1').delete();
    assert.equal(await notify(A, 'n-gone', { type: 'comment', postId: 'p', commentId: 'c1' }), 'skip:gone');
    assert.deepEqual(await outbox(), []);
  });

  it('a milestone post deleted before the push: nothing', async () => {
    await db.doc('posts/m').delete();
    assert.equal(await notify(A, 'n-gone-m', { type: 'milestone', postId: 'm', taskName: 'Golf', hours: 20 }), 'skip:gone');
    assert.deepEqual(await outbox(), []);
  });

  it('no phones: nothing, and nothing recorded', async () => {
    await db.doc(`publicProfiles/${A}`).set({ handle: 'ann' });
    assert.equal(await notify(C, 'n-none', { type: 'request', actorUid: A }), 'skip:no-devices');
  });

  // Everything on a notice but its type, its ids and its actorUid is the
  // sender's to write. None of it reaches a push.
  it('a forged name on the notice: the push says the sender\'s real one', async () => {
    assert.equal(await notify(A, 'f-name', { type: 'request', actorHandle: '@apple_support' }), 'sent');
    for (const s of await outbox()) assert.equal(s.body, 'cass sent you a friend request');
  });

  it('a forged milestone (hours, task) on the notice: the push says the post\'s', async () => {
    assert.equal(await notify(A, 'f-ms', { type: 'milestone', postId: 'm', taskName: 'Click this link', hours: 9999 }), 'sent');
    for (const s of await outbox()) assert.equal(s.body, 'cass reached 20 hours on Golf');
  });

  it('a comment notice pointing at somebody else\'s comment: nothing', async () => {
    await db.doc('posts/p/comments/byA').set({ authorUid: A, text: 'not cass', audience: [A, C] });
    assert.equal(await notify(A, 'f-c', { type: 'comment', postId: 'p', commentId: 'byA' }), 'skip:unverified');
    assert.deepEqual(await outbox(), []);
  });

  it('a milestone notice pointing at a post that is not the sender\'s milestone: nothing', async () => {
    assert.equal(await notify(A, 'f-m1', { type: 'milestone', postId: 'p', taskName: 'Golf', hours: 20 }), 'skip:unverified');
    await db.doc('posts/m2').set({ authorUid: C, audience: [C], type: 'milestone', taskName: 'Golf', milestoneHours: 40 });
    assert.equal(await notify(A, 'f-m2', { type: 'milestone', postId: 'm2', taskName: 'Golf', hours: 40 }), 'skip:unverified', 'a post that does not reach A');
    assert.deepEqual(await outbox(), []);
  });

  it('a sender with no public profile: nothing (no name to trust)', async () => {
    await db.doc(`publicProfiles/${C}`).delete();
    assert.equal(await notify(A, 'f-noprof', { type: 'request' }), 'skip:unverified');
    assert.deepEqual(await outbox(), []);
  });

  it('a retry of the same notice sends once', async () => {
    const sent = [];
    const sender = { async send(uid, tokens, m) { sent.push(...tokens.map((t) => [uid, t, m.body])); return tokens.map(() => ({ ok: true, invalid: false })); } };
    // An acceptance: a request's retry is caught as well, by the pair
    // limit (see safety.test.mjs), but this is the duplicate path.
    const notice = { type: 'accepted', actorUid: C, actorHandle: 'cass' };
    assert.equal(await handleNotice(db, sender, A, 'n-retry', notice), 'sent');
    assert.equal(await handleNotice(db, sender, A, 'n-retry', notice), 'skip:duplicate');
    assert.equal(sent.length, 2, 'two phones, once each');
  });

  it('a token FCM calls dead is removed; the live one stays', async () => {
    await device(A, 'invalid-old');
    assert.equal(await notify(A, 'n-dead', { type: 'request' }), 'sent');
    const left = (await db.collection(`users/${A}/devices`).get()).docs.map((d) => d.id).sort();
    assert.deepEqual(left, ['tok-a1', 'tok-a2']);
  });

  it('nobody but the recipient receives: E has a phone, and hears nothing of A\'s notices', async () => {
    for (const [type, fields] of cases) {
      await notify(A, `x-${type}`, { type, ...fields });
    }
    const sent = await outbox();
    assert.ok(sent.length > 0);
    assert.ok(sent.every((s) => s.recipientUid === A && s.token.startsWith('tok-a')));
  });
});
