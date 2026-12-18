#!/usr/bin/env node
/**
 * One-off: friendships that ended BEFORE the server kept a record
 * (`endedFriendships`, from build 122), as far as they can still be told.
 *
 * NOT RUN BY ANYTHING. Run it by hand, once, after the function and the
 * rules are deployed:
 *
 *   npm --prefix functions run build
 *   GOOGLE_APPLICATION_CREDENTIALS=<service account json> \
 *     node tools/backfill_ended_friendships.mjs --project sondr-cd439            # says what it would write
 *   … --project sondr-cd439 --write                                              # writes
 *
 * What it can find: a post still reaching somebody who is not its
 * author's friend now — they were once. What it cannot: a pair whose
 * posts have both been pruned already. Each phone has pruned its own
 * posts on its first run since build 119, so for anyone who has opened
 * 119 or later, the only place an ex-friend can still be is a comment —
 * and a comment's audience is its post's (friends of somebody else), so
 * it names nobody. Those are not recoverable from the server.
 *
 * Without --write it reads only. It never overwrites a record, and never
 * writes one for a pair who are friends.
 */
import { createRequire } from 'node:module';

const require = createRequire(new URL('../functions/package.json', import.meta.url));
const { initializeApp, applicationDefault } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { deriveEnded } = require('./lib/friends.js');

const args = process.argv.slice(2);
const at = args.indexOf('--project');
const projectId = at >= 0 ? args[at + 1] : undefined;
if (!projectId) {
  console.error('usage: node tools/backfill_ended_friendships.mjs --project <id> [--write]');
  process.exit(2);
}
const write = args.includes('--write');

initializeApp({ credential: applicationDefault(), projectId });
const { pairs, written } = await deriveEnded(getFirestore(), { write });
console.log(`${pairs.length} ended friendship(s) found from posts in ${projectId}`);
for (const p of pairs) console.log(`  ${p}`);
console.log(write ? `${written} record(s) written` : 'nothing written (pass --write)');
