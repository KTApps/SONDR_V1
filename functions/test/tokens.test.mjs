import { strict as assert } from 'node:assert';
import { after, beforeEach, describe, it } from 'node:test';
import { createRequire } from 'node:module';

/**
 * One phone, two accounts: a token left under the account that signed out
 * must stop receiving that account's pushes once somebody else is signed
 * in on the phone. In the emulators, with the real triggers. Run with the
 * push tests:
 *
 *   npx -y firebase-tools@13.35.1 emulators:exec --only firestore,functions \
 *     --project demo-sondr "npm --prefix functions test"
 */
const require = createRequire(import.meta.url);
const { initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { handleNotice, recordOwner, OWNERS, LEDGER } = require('../lib/push.js');

const app = initializeApp({ projectId: 'demo-sondr' }, 'tokens');
const db = getFirestore(app);

const A = 'uid_left';
const B = 'uid_now';
const C = 'uid_friend';
const PHONE = 'tok-shared';
const OLDER = new Date('2026-11-01T10:00:00Z');
const NEWER = new Date('2026-12-01T10:00:00Z');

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

/**
 * A device document as the app writes it — `updatedAt` left out when
 * null — and the owner trigger's answer for it, so that nothing below
 * races the trigger.
 */
async function device(uid, token, updatedAt) {
  const outcome = db.doc(`_pushOutcomes/owner_${uid}_${token}`);
  await outcome.delete();
  await db.doc(`users/${uid}/devices/${token}`).set({ platform: 'ios', ...(updatedAt ? { createdAt: updatedAt, updatedAt } : {}) });
  // A document that exists is never answered "none": that is the answer
  // to a delete, and one from a moment ago (a clear, a token moved on) can
  // land after the outcome was wiped above. Wait past it for this write's.
  for (let i = 0; i < 150; i++) {
    const snap = await outcome.get();
    if (snap.exists && snap.get('outcome') !== 'none') return snap.get('outcome');
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`no answer at ${outcome.path}`);
}

async function has(uid, token) {
  return (await db.doc(`users/${uid}/devices/${token}`).get()).exists;
}

async function ownerOf(token) {
  return (await db.doc(`${OWNERS}/${token}`).get()).get('uid');
}

/** A sender that records instead of sending. */
function recorder() {
  const sent = [];
  return {
    sent,
    async send(uid, tokens, m) {
      sent.push(...tokens.map((t) => `${uid}:${t}`));
      return tokens.map(() => ({ ok: true, invalid: false }));
    },
  };
}

let n = 0;
/** A fresh friend request from C each time: no event to be a duplicate of. */
const request = (to, sender) => handleNotice(db, sender, to, `n${n++}`, { type: 'request', actorUid: `${C}_${n}` });

describe('a token on two accounts', () => {
  beforeEach(async () => {
    await clear();
    for (let i = 0; i < 20; i++) await db.doc(`publicProfiles/${C}_${i}`).set({ handle: 'cass' });
    await db.doc(`publicProfiles/${C}`).set({ handle: 'cass' });
    n = 0;
  });
  after(clear);

  it('A signs out, B signs in on the same phone, A\'s notice sends nothing to that phone', async () => {
    // The whole path: the app's writes, the real triggers, the outbox.
    assert.equal(await device(A, PHONE, OLDER), 'owner');
    assert.equal(await device(B, PHONE, NEWER), 'owner');
    assert.equal(await ownerOf(PHONE), B);

    await db.doc(`notifications/${A}/items/n1`).set({ type: 'request', actorUid: C, at: new Date() });
    assert.equal((await waitFor(`_pushOutcomes/${A}_n1`)).outcome, 'skip:no-devices');
    assert.deepEqual((await db.collection('_pushOutbox').get()).docs, []);
    assert.equal(await has(A, PHONE), false, 'A\'s stale copy is deleted');
    assert.equal(await has(B, PHONE), true);
    // Nothing was claimed for a push that never went.
    assert.deepEqual((await db.collection(LEDGER).get()).docs, []);

    await db.doc(`notifications/${B}/items/n2`).set({ type: 'request', actorUid: C, at: new Date() });
    assert.equal((await waitFor(`_pushOutcomes/${B}_n2`)).outcome, 'sent');
    const sent = (await db.collection('_pushOutbox').get()).docs.map((d) => d.data());
    assert.deepEqual(sent.map((s) => `${s.recipientUid}:${s.token}`), [`${B}:${PHONE}`]);
    assert.equal(await ownerOf(PHONE), B, 'deleting A\'s copy did not take the phone off B');
  });

  it('the token under one account only: sent as ever', async () => {
    assert.equal(await device(A, PHONE, OLDER), 'owner');
    const s = recorder();
    assert.equal(await request(A, s), 'sent');
    assert.deepEqual(s.sent, [`${A}:${PHONE}`]);
    assert.equal(await has(A, PHONE), true);
  });

  it('the recipient\'s copy is the newest: sent, the other copy untouched', async () => {
    assert.equal(await device(B, PHONE, OLDER), 'owner');
    assert.equal(await device(A, PHONE, NEWER), 'owner');
    assert.equal(await ownerOf(PHONE), A);
    const s = recorder();
    assert.equal(await request(A, s), 'sent');
    assert.deepEqual(s.sent, [`${A}:${PHONE}`]);
    assert.equal(await has(B, PHONE), true, 'left for B\'s own next notice');
    // … which clears it.
    assert.equal(await request(B, s), 'skip:no-devices');
    assert.equal(await has(B, PHONE), false);
    assert.equal(await has(A, PHONE), true);
  });

  it('an older copy written after the newer one does not take the phone', async () => {
    assert.equal(await device(B, PHONE, NEWER), 'owner');
    assert.equal(await device(A, PHONE, OLDER), 'kept');
    assert.equal(await ownerOf(PHONE), B);
  });

  it('two phones, one of them moved on: the good phone still gets it', async () => {
    await device(A, PHONE, OLDER);
    await device(A, 'tok-a-own', OLDER);
    await device(B, PHONE, NEWER);
    const s = recorder();
    assert.equal(await request(A, s), 'sent');
    assert.deepEqual(s.sent, [`${A}:tok-a-own`]);
    assert.equal(await has(A, PHONE), false);
    assert.equal(await has(A, 'tok-a-own'), true);
  });

  // Missing `updatedAt` is the oldest there is.
  it('no updatedAt on the recipient\'s copy, one on the other: moved on', async () => {
    await device(A, PHONE, null);
    assert.equal(await device(B, PHONE, NEWER), 'owner');
    const s = recorder();
    assert.equal(await request(A, s), 'skip:no-devices');
    assert.deepEqual(s.sent, []);
    assert.equal(await has(A, PHONE), false);
  });

  it('no updatedAt on the other copy, one on the recipient\'s: sent', async () => {
    await device(B, PHONE, null);
    assert.equal(await device(A, PHONE, OLDER), 'owner');
    const s = recorder();
    assert.equal(await request(A, s), 'sent');
    assert.deepEqual(s.sent, [`${A}:${PHONE}`]);
    assert.equal(await has(B, PHONE), true);
  });

  it('no updatedAt on either: neither is newer, both send, nothing is deleted', async () => {
    assert.equal(await device(A, PHONE, null), 'owner');
    assert.equal(await device(B, PHONE, null), 'kept');
    const s = recorder();
    assert.equal(await request(A, s), 'sent');
    assert.equal(await request(B, s), 'sent');
    assert.deepEqual(s.sent, [`${A}:${PHONE}`, `${B}:${PHONE}`]);
    assert.ok(await has(A, PHONE) && await has(B, PHONE));
  });

  it('the same updatedAt on both: neither is newer, both send', async () => {
    await device(A, PHONE, NEWER);
    await device(B, PHONE, NEWER);
    const s = recorder();
    assert.equal(await request(A, s), 'sent');
    assert.equal(await request(B, s), 'sent');
    assert.ok(await has(A, PHONE) && await has(B, PHONE));
  });

  // The state production is in on the day this deploys: device documents,
  // and no owner record for any of them.
  it('no owner record yet: sent as before, nothing deleted', async () => {
    await device(A, PHONE, OLDER);
    await device(B, PHONE, NEWER);
    await db.doc(`${OWNERS}/${PHONE}`).delete();
    const s = recorder();
    assert.equal(await request(A, s), 'sent');
    assert.deepEqual(s.sent, [`${A}:${PHONE}`]);
    assert.equal(await has(A, PHONE), true);
  });

  it('…and the phone\'s next launch records it: B touches its token, A\'s notice then sends nothing', async () => {
    await device(A, PHONE, OLDER);
    await device(B, PHONE, OLDER);
    await db.doc(`${OWNERS}/${PHONE}`).delete();
    // What saveToken does on a launch.
    await db.doc(`_pushOutcomes/owner_${B}_${PHONE}`).delete();
    await db.doc(`users/${B}/devices/${PHONE}`).update({ updatedAt: NEWER });
    assert.equal((await waitFor(`_pushOutcomes/owner_${B}_${PHONE}`)).outcome, 'owner');
    const s = recorder();
    assert.equal(await request(A, s), 'skip:no-devices');
    assert.equal(await request(B, s), 'sent');
    assert.deepEqual(s.sent, [`${B}:${PHONE}`]);
  });

  // The record is a pointer, never the verdict.
  it('a record naming an account whose copy has gone: sent', async () => {
    await device(A, PHONE, OLDER);
    await db.doc(`${OWNERS}/${PHONE}`).set({ uid: B });
    const s = recorder();
    assert.equal(await request(A, s), 'sent');
    assert.deepEqual(s.sent, [`${A}:${PHONE}`]);
    assert.equal(await has(A, PHONE), true);
  });

  it('a record naming an account whose copy is the older: sent', async () => {
    await device(B, PHONE, OLDER);
    await device(A, PHONE, NEWER);
    await db.doc(`${OWNERS}/${PHONE}`).set({ uid: B });
    const s = recorder();
    assert.equal(await request(A, s), 'sent');
    assert.equal(await has(A, PHONE), true);
  });

  it('signing out releases the phone; somebody else\'s delete does not', async () => {
    await device(A, PHONE, OLDER);
    await device(B, PHONE, NEWER);
    const remove = async (uid) => {
      const outcome = db.doc(`_pushOutcomes/owner_${uid}_${PHONE}`);
      await outcome.delete();
      await db.doc(`users/${uid}/devices/${PHONE}`).delete();
      return (await waitFor(outcome.path)).outcome;
    };
    assert.equal(await remove(A), 'none');
    assert.equal(await ownerOf(PHONE), B);
    assert.equal(await remove(B), 'released');
    assert.equal(await ownerOf(PHONE), undefined);
    // Asked again, as a redelivered event would: nothing to do.
    assert.equal(await recordOwner(db, B, PHONE), 'none');
  });
});
