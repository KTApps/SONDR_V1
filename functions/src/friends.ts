import { Timestamp, type Firestore } from "firebase-admin/firestore";

/**
 * Friendships that ended, written down where both people can read it.
 *
 * Unfriending and blocking delete `friendships/{pairId}`, and with it the
 * only server-side trace that the two were ever friends. Each phone then
 * had to remember for itself who had left, which a new phone or a
 * reinstall cannot: somebody unfriended long ago stayed in the comments
 * that phone's owner had written, and could be let back into them.
 *
 * `endedFriendships/{pairId}` is `{users, endedAt, expireAt}` and nothing
 * else. `expireAt` is ninety days after `endedAt`, and a TTL policy on it
 * (firestore.indexes.json) deletes the record then: long enough for each
 * phone to have opened and pruned, and not a list kept for ever. It
 * does not say who ended it or how — an unfriend and a block leave the
 * same record, so reading it tells neither person anything the missing
 * friendship has not already. Only this function writes it; each of the
 * two can read it, and their phones take the other out of what they
 * wrote (see EndedFriendships in lib/features/friends/audience_widen.dart).
 */
export const ENDED = "endedFriendships";

/** How long a record is kept after the friendship ended. */
export const ENDED_KEPT_MS = 90 * 24 * 60 * 60 * 1000;

/** The record for a friendship that ended at [at]. */
export function endedRecord(users: [string, string], at: Timestamp): FirebaseFirestore.DocumentData {
  return { users, endedAt: at, expireAt: Timestamp.fromMillis(at.toMillis() + ENDED_KEPT_MS) };
}

/**
 * The friendships document id for a pair. MUST stay byte-identical to
 * Friendship.pairId in lib/features/friends/models/friendship.dart and to
 * pairId() in firestore.rules.
 */
export function pairIdOf(a: string, b: string): string {
  return a < b ? `${a}__${b}` : `${b}__${a}`;
}

/** The two uids of a friendship document, or null when it is not one. */
export function usersOf(data: FirebaseFirestore.DocumentData | undefined): [string, string] | null {
  const users = data?.users;
  if (!Array.isArray(users) || users.length !== 2) return null;
  const [a, b] = users;
  if (typeof a !== "string" || typeof b !== "string" || !a || !b || a === b) return null;
  return a < b ? [a, b] : [b, a];
}

export type EndedOutcome = "ended" | "resumed" | "none";

/**
 * A friendship document written or deleted: bring the record into line.
 *
 * Decided from how the friendship stands NOW, inside a transaction, and
 * not from the event alone — events arrive at least once and in no
 * promised order, so "unfriended, then friends again a moment later" can
 * be delivered backwards. Whatever order they come in:
 *
 *  - friends now            → no record (they are not people who left);
 *  - not friends now, and this event is an ACCEPTED friendship going
 *    away                   → the record, stamped now;
 *  - anything else          → nothing. A request declined or cancelled
 *    was never a friendship, and ends none.
 */
export async function recordEnded(
  db: Firestore,
  pairId: string,
  before: FirebaseFirestore.DocumentData | undefined,
  after: FirebaseFirestore.DocumentData | undefined,
): Promise<EndedOutcome> {
  const users = usersOf(before) ?? usersOf(after);
  if (!users || pairIdOf(users[0], users[1]) !== pairId) return "none";
  const wasAccepted = before?.status === "accepted";
  const isAccepted = after?.status === "accepted";
  if (!wasAccepted && !isAccepted) return "none";

  const friendship = db.doc(`friendships/${pairId}`);
  const record = db.doc(`${ENDED}/${pairId}`);
  return db.runTransaction(async (tx) => {
    const [now, had] = await Promise.all([tx.get(friendship), tx.get(record)]);
    if (now.exists && now.get("status") === "accepted") {
      if (!had.exists) return "none";
      tx.delete(record);
      return "resumed";
    }
    // Accepted before and gone (or no longer accepted) now.
    if (!wasAccepted || isAccepted) return "none";
    tx.set(record, endedRecord(users, Timestamp.now()));
    return "ended";
  });
}

/**
 * Friendships that ended before the record existed, as far as the server
 * can still tell.
 *
 * The friendship document is gone and nothing else names the pair on
 * purpose, so this reads the one trace that can be left: a POST's
 * audience is its author and the author's friends, so somebody still in
 * one who is not the author's friend now is somebody who was. That is
 * exactly the content the record exists to clean up — but it is all it
 * finds. A pair whose posts have both been pruned already (each phone
 * prunes its own posts on its first run since build 119) has left no
 * trace, and is not found; only a comment can still carry them, and a
 * comment's audience is its post's, friends of somebody else included,
 * so it proves nothing about the commenter.
 *
 * Read-only unless [write]. Never overwrites a record that is there.
 */
export async function deriveEnded(
  db: Firestore,
  { write = false }: { write?: boolean } = {},
): Promise<{ pairs: string[]; written: number }> {
  const accepted = new Set<string>();
  for (const d of (await db.collection("friendships").get()).docs) {
    if (d.get("status") === "accepted") accepted.add(d.id);
  }
  const have = new Set((await db.collection(ENDED).get()).docs.map((d) => d.id));

  const found = new Map<string, [string, string]>();
  for (const post of (await db.collection("posts").select("authorUid", "audience").get()).docs) {
    const author = post.get("authorUid");
    const audience = post.get("audience");
    if (typeof author !== "string" || !author || !Array.isArray(audience)) continue;
    for (const other of audience) {
      if (typeof other !== "string" || !other || other === author) continue;
      const id = pairIdOf(author, other);
      if (accepted.has(id) || have.has(id) || found.has(id)) continue;
      found.set(id, author < other ? [author, other] : [other, author]);
    }
  }

  let written = 0;
  if (write) {
    for (const [id, users] of found) {
      // Once more, each in its own transaction: a pair who became friends
      // while this was reading is left alone.
      const wrote = await db.runTransaction(async (tx) => {
        const [now, had] = await Promise.all([tx.get(db.doc(`friendships/${id}`)), tx.get(db.doc(`${ENDED}/${id}`))]);
        if (had.exists || (now.exists && now.get("status") === "accepted")) return false;
        tx.set(db.doc(`${ENDED}/${id}`), endedRecord(users, Timestamp.now()));
        return true;
      });
      if (wrote) written++;
    }
  }
  return { pairs: [...found.keys()].sort(), written };
}
