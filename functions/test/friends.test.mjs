import { strict as assert } from 'node:assert';
import { after, beforeEach, describe, it } from 'node:test';
import { createRequire } from 'node:module';

/**
 * A friendship that ends leaves a record both people can read, whoever
 * ended it and however. In the emulators, with the real trigger. Run with
 * the push tests:
 *
 *   npx -y firebase-tools@13.35.1 emulators:exec --only firestore,functions \
 *     --project demo-sondr "npm --prefix functions test"
 */
const require = createRequire(import.meta.url);
const { initializeApp } = require('firebase-admin/app');
const { getFirestore, Timestamp } = require('firebase-admin/firestore');
const { recordEnded, deriveEnded, pairIdOf, ENDED } = require('../lib/friends.js');

const app = initializeApp({ projectId: 'demo-sondr' }, 'friends');
const db = getFirestore(app);

const A = 'uid_ann';
const B = 'uid_bo';
const PAIR = 'uid_ann__uid_bo';

async function clear() {
  await fetch(`http://${process.env.FIRESTORE_EMULATOR_HOST}/emulator/v1/projects/demo-sondr/databases/(default)/documents`, { method: 'DELETE' });
}

/**
 * Clearing deletes friendships, and deleting an accepted one is exactly
 * what the trigger answers — a moment later, with a record. So: clear,
 * let those answers land, and clear what they wrote.
 */
async function settled() {
  await clear();
  await new Promise((r) => setTimeout(r, 800));
  await clear();
}

const pending = { users: [A, B], requestedBy: A, status: 'pending' };
const accepted = { ...pending, status: 'accepted' };

/** How many times the trigger has answered with [outcome]. */
async function answers(outcome) {
  const all = await db.collection('_pushOutcomes').get();
  return all.docs.filter((d) => d.id.startsWith('ended_') && d.get('outcome') === outcome).length;
}

/** Do [write], and wait until the trigger has answered [outcome] once more. */
async function until(outcome, write) {
  const before = await answers(outcome);
  await write();
  for (let i = 0; i < 150; i++) {
    if ((await answers(outcome)) > before) return;
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`the trigger never answered "${outcome}"`);
}

const record = () => db.doc(`${ENDED}/${PAIR}`).get();

describe('a friendship that ends', () => {
  beforeEach(settled);
  after(clear);

  it('the pair id is the app\'s and the rules\': sorted, joined with two underscores', () => {
    assert.equal(pairIdOf(A, B), PAIR);
    assert.equal(pairIdOf(B, A), PAIR);
    // Upper case sorts before lower, as it does in Dart and in the rules.
    assert.equal(pairIdOf('b', 'A'), 'A__b');
  });

  it('unfriending or blocking — the document deleted — writes the record, through the real trigger', async () => {
    await until('none', () => db.doc(`friendships/${PAIR}`).set(pending));
    await until('none', () => db.doc(`friendships/${PAIR}`).set(accepted));
    assert.equal((await record()).exists, false, 'friends: nobody has left');

    await until('ended', () => db.doc(`friendships/${PAIR}`).delete());
    const r = await record();
    assert.deepEqual(Object.keys(r.data()).sort(), ['endedAt', 'expireAt', 'users'], 'who, when and until when, and nothing else');
    assert.deepEqual(r.get('users'), [A, B]);
    assert.ok(r.get('endedAt') instanceof Timestamp);
    // Kept ninety days, to the millisecond: what the TTL policy deletes on.
    assert.ok(r.get('expireAt') instanceof Timestamp);
    assert.equal(r.get('expireAt').toMillis() - r.get('endedAt').toMillis(), 90 * 24 * 60 * 60 * 1000);
    assert.ok(Math.abs(r.get('endedAt').toMillis() - Date.now()) < 60000, 'ended now');
  });

  it('a request declined or cancelled was never a friendship: no record', async () => {
    await until('none', () => db.doc(`friendships/${PAIR}`).set(pending));
    await until('none', () => db.doc(`friendships/${PAIR}`).delete());
    assert.equal((await record()).exists, false);
  });

  it('friends again: the record goes, so nobody prunes a friend', async () => {
    await db.doc(`friendships/${PAIR}`).set(accepted);
    await until('ended', () => db.doc(`friendships/${PAIR}`).delete());
    assert.equal((await record()).exists, true);

    await until('none', () => db.doc(`friendships/${PAIR}`).set(pending));
    assert.equal((await record()).exists, true, 'asking again is not being friends again');
    await until('resumed', () => db.doc(`friendships/${PAIR}`).set(accepted));
    assert.equal((await record()).exists, false);
  });

  it('ended a second time: stamped again, so a phone that handled the first acts on the second', async () => {
    await db.doc(`${ENDED}/${PAIR}`).set({ users: [A, B], endedAt: new Date('2026-01-01T00:00:00Z') });
    assert.equal(await recordEnded(db, PAIR, accepted, undefined), 'ended');
    assert.ok((await record()).get('endedAt').toMillis() > Date.parse('2026-06-01T00:00:00Z'));
  });

  it('the events delivered backwards — deleted, then friends again — still end with no record', async () => {
    // As things stand: friends. The delete's event arrives late.
    await db.doc(`friendships/${PAIR}`).set(accepted);
    assert.equal(await recordEnded(db, PAIR, accepted, undefined), 'none');
    assert.equal((await record()).exists, false);
    // And the same event delivered twice writes one record, not an error.
    await db.doc(`friendships/${PAIR}`).delete();
    assert.equal(await recordEnded(db, PAIR, accepted, undefined), 'ended');
    assert.equal(await recordEnded(db, PAIR, accepted, undefined), 'ended');
  });

  it('a document that is not a friendship, or is under the wrong id, writes nothing', async () => {
    assert.equal(await recordEnded(db, PAIR, { status: 'accepted' }, undefined), 'none');
    assert.equal(await recordEnded(db, PAIR, { status: 'accepted', users: [A, 'uid_cy'] }, undefined), 'none');
    assert.equal(await recordEnded(db, PAIR, { status: 'accepted', users: [A, A] }, undefined), 'none');
    assert.deepEqual((await db.collection(ENDED).get()).docs, []);
  });
});

describe('friendships that ended before there was a record', () => {
  beforeEach(settled);
  after(clear);

  const C = 'uid_cy';
  const D = 'uid_dee';

  async function seed() {
    // A and C are friends; A and B were; D never was anybody's.
    await db.doc(`friendships/${pairIdOf(A, C)}`).set({ users: [A, C], status: 'accepted', requestedBy: A });
    await db.doc(`friendships/${pairIdOf(A, D)}`).set({ users: [A, D], status: 'pending', requestedBy: D });
    await db.doc('posts/p1').set({ authorUid: A, audience: [A, B, C] });
    await db.doc('posts/p2').set({ authorUid: A, audience: [A, C] });
    // C's comment under A's post reaches B, whom C never knew: no evidence.
    await db.doc('posts/p1/comments/c1').set({ authorUid: C, audience: [A, B, C] });
  }

  it('found from a post that still reaches somebody who is no longer a friend — and only said, unless asked to write', async () => {
    await seed();
    const dry = await deriveEnded(db);
    assert.deepEqual(dry.pairs, [PAIR]);
    assert.equal(dry.written, 0);
    assert.deepEqual((await db.collection(ENDED).get()).docs, []);

    const wet = await deriveEnded(db, { write: true });
    assert.equal(wet.written, 1);
    assert.deepEqual((await record()).get('users'), [A, B]);
    assert.equal((await db.collection(ENDED).get()).size, 1, 'not the friend, not the commenter, not the request');

    // Again: nothing new, nothing overwritten.
    const at = (await record()).get('endedAt').toMillis();
    assert.deepEqual(await deriveEnded(db, { write: true }), { pairs: [], written: 0 });
    assert.equal((await record()).get('endedAt').toMillis(), at);
  });

  it('a pair whose posts are both pruned already leaves no trace, and is not found', async () => {
    await db.doc('posts/p1').set({ authorUid: A, audience: [A] });
    await db.doc('posts/p9').set({ authorUid: B, audience: [B] });
    await db.doc('posts/p9/comments/c').set({ authorUid: A, audience: [A, B] });
    assert.deepEqual((await deriveEnded(db)).pairs, []);
  });
});
