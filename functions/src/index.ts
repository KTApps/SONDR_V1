import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { getMessaging } from "firebase-admin/messaging";
import { logger } from "firebase-functions";
import { defineString } from "firebase-functions/params";
import { onDocumentCreated, onDocumentWritten } from "firebase-functions/v2/firestore";

import { recordEnded } from "./friends";
import { ANNOUNCED, fanOutMilestone } from "./milestone";
import { handleNotice, recordOwner, type Notice, type PushSender } from "./push";
import { adminsOf, handleReport, type Report } from "./report";

initializeApp();

/**
 * The region: Firestore's database is in eur3 (Belgium + the Netherlands);
 * europe-west1 is inside it, so the trigger and the function sit with
 * the data.
 */
const REGION = "europe-west1";

/**
 * Who hears about a new report: comma-separated uids, set per project in
 * functions/.env.<projectId> (ADMIN_UIDS=uid1,uid2). Empty means nobody,
 * and nothing fails.
 */
const ADMIN_UIDS = defineString("ADMIN_UIDS", { default: "" });

const inEmulator = () => process.env.FUNCTIONS_EMULATOR === "true";

/** In the emulator, what a function concluded, so a test waits for an answer rather than a clock. */
async function recordOutcome(id: string, outcome: string | number): Promise<void> {
  if (inEmulator()) await getFirestore().doc(`_pushOutcomes/${id}`).set({ outcome });
}

/** FCM, to APNs. No badge; a post's pushes threaded together. */
const fcm: PushSender = {
  async send(_recipient, tokens, message) {
    const res = await getMessaging().sendEachForMulticast({
      tokens,
      notification: { title: message.title, body: message.body },
      data: message.data,
      apns: {
        payload: {
          aps: {
            sound: "default",
            ...(message.threadId ? { "thread-id": message.threadId } : {}),
          },
        },
      },
    });
    return res.responses.map((r) => {
      const code = r.error?.code ?? "";
      return {
        ok: r.success,
        invalid:
          code === "messaging/registration-token-not-registered" ||
          code === "messaging/invalid-registration-token",
      };
    });
  },
};

/**
 * In the emulator nothing reaches Apple: each push is written to
 * `_pushOutbox` for the tests to read, and a token named "invalid-…" is
 * answered as dead, the way FCM answers a phone that has gone.
 */
const outbox: PushSender = {
  async send(recipientUid, tokens, message) {
    const db = getFirestore();
    await Promise.all(
      tokens.map((token) =>
        db.collection("_pushOutbox").add({ recipientUid, token, ...message, threadId: message.threadId ?? null }),
      ),
    );
    return tokens.map((t) => ({ ok: !t.startsWith("invalid-"), invalid: t.startsWith("invalid-") }));
  },
};

export const pushOnNotice = onDocumentCreated(
  { document: "notifications/{uid}/items/{id}", region: REGION },
  async (event) => {
    const snap = event.data;
    if (!snap) return;
    const sender = inEmulator() ? outbox : fcm;
    const outcome = await handleNotice(
      getFirestore(),
      sender,
      event.params.uid,
      event.params.id,
      snap.data() as Notice,
    );
    logger.info("push", { outcome, type: snap.get("type") });
    await recordOutcome(`${event.params.uid}_${event.params.id}`, outcome);
  },
);

/**
 * A phone's token written to an account, touched, or taken off it: whose
 * phone that token is now (see OWNERS in push.ts). The app touches the
 * document on every launch, so a phone registered before this existed is
 * recorded the next time it opens — nothing to backfill.
 */
export const pushTokenOwner = onDocumentWritten(
  { document: "users/{uid}/devices/{token}", region: REGION },
  async (event) => {
    const outcome = await recordOwner(getFirestore(), event.params.uid, event.params.token);
    logger.info("push token owner", { outcome });
    await recordOutcome(`owner_${event.params.uid}_${event.params.token}`, outcome);
  },
);

/**
 * A new milestone post: its notices, one per friend it reaches. From 116
 * the app writes the post alone; see milestone.ts.
 */
export const milestoneNotices = onDocumentCreated(
  { document: "posts/{postId}", region: REGION },
  async (event) => {
    // A milestone, or a task finished (build 123): see ANNOUNCED.
    if (!ANNOUNCED.includes(event.data?.get("type"))) return;
    const written = await fanOutMilestone(getFirestore(), event.params.postId);
    logger.info("milestone notices", { written });
    await recordOutcome(`fanout_${event.params.postId}`, written);
  },
);

/**
 * A friendship made, accepted or deleted: whether the two are people who
 * were friends and are not now (see friends.ts). Unfriending and blocking
 * both delete the document, and leave the same record.
 */
export const friendshipEnded = onDocumentWritten(
  { document: "friendships/{pairId}", region: REGION },
  async (event) => {
    const outcome = await recordEnded(
      getFirestore(),
      event.params.pairId,
      event.data?.before.data(),
      event.data?.after.data(),
    );
    logger.info("friendship ended", { outcome });
    await recordOutcome(`ended_${event.id}`, outcome);
  },
);

/** A new report: a push to the admins' phones. */
export const reportAlert = onDocumentCreated(
  { document: "reports/{reportId}", region: REGION },
  async (event) => {
    const snap = event.data;
    if (!snap) return;
    const outcome = await handleReport(
      getFirestore(),
      inEmulator() ? outbox : fcm,
      event.params.reportId,
      snap.data() as Report,
      adminsOf(ADMIN_UIDS.value()),
    );
    logger.info("report alert", { outcome });
    await recordOutcome(`report_${event.params.reportId}`, outcome);
  },
);
