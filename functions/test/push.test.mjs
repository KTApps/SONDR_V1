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
    await db.doc('posts/p').set({ authorUid: A, audience: [A, C], type: 'milestone' });
    await db.doc('posts/p/comments/c1').set({ authorUid: C, text: 'Lovely swing', audience: [A, C] });
  });
  after(async () => { await clear(); });

  const cases = [
    ['request', {}, 'cass sent you a friend request', undefined],
    ['accepted', {}, 'cass accepted your friend request', undefined],
    ['invite', {}, 'cass joined sondr from your link', undefined],
    ['comment', { postId: 'p', commentId: 'c1' }, 'cass commented: Lovely swing', 'p'],
    ['reply', { postId: 'p', commentId: 'c1' }, 'cass replied: Lovely swing', 'p'],
    ['milestone', { postId: 'p', taskName: 'Golf', hours: 20 }, 'cass reached 20 hours on Golf', 'p'],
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
    await db.doc('posts/p').delete();
    assert.equal(await notify(A, 'n-gone-m', { type: 'milestone', postId: 'p', taskName: 'Golf', hours: 20 }), 'skip:gone');
    assert.deepEqual(await outbox(), []);
  });

  it('no phones: nothing, and nothing recorded', async () => {
    assert.equal(await notify(C, 'n-none', { type: 'request', actorUid: A }), 'skip:no-devices');
  });

  it('a retry of the same notice sends once', async () => {
    const sent = [];
    const sender = { async send(uid, tokens, m) { sent.push(...tokens.map((t) => [uid, t, m.body])); return tokens.map(() => ({ ok: true, invalid: false })); } };
    const notice = { type: 'request', actorUid: C, actorHandle: 'cass' };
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
