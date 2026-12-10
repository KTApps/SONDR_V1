import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { getMessaging } from "firebase-admin/messaging";
import { logger } from "firebase-functions";
import { onDocumentCreated } from "firebase-functions/v2/firestore";

import { handleNotice, type Notice, type PushSender } from "./push";

initializeApp();

/**
 * The region: Firestore's database is in eur3 (Belgium + the Netherlands);
 * europe-west1 is inside it, so the trigger and the function sit with
 * the data.
 */
const REGION = "europe-west1";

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
    const sender = process.env.FUNCTIONS_EMULATOR === "true" ? outbox : fcm;
    const outcome = await handleNotice(
      getFirestore(),
      sender,
      event.params.uid,
      event.params.id,
      snap.data() as Notice,
    );
    logger.info("push", { outcome, type: snap.get("type") });
    // In the emulator, the outcome too, so a test of "sends nothing" waits
    // for an answer rather than for a clock.
    if (process.env.FUNCTIONS_EMULATOR === "true") {
      await getFirestore()
        .doc(`_pushOutcomes/${event.params.uid}_${event.params.id}`)
        .set({ outcome });
    }
  },
);
