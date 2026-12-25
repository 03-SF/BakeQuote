// Delivers waiting notifications through Firebase Cloud Messaging.
// Plain web APIs only, so the same file runs in Deno and in the Node tests.

type Json = Record<string, unknown>;
type Waiting = {
  notification_id: string;
  title: string;
  body: string;
  kind: string;
  order_id: string | null;
  tokens: string[];
};
export type Settings = {
  supabaseUrl: string;
  serviceKey: string;
  account: { project_id: string; client_email: string; private_key: string; token_uri: string };
  fcmUrl?: string;
};

const encode = (data: string | ArrayBuffer) =>
  btoa(typeof data === "string" ? data : String.fromCharCode(...new Uint8Array(data)))
    .replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");

async function accessToken(account: Settings["account"]): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const unsigned = encode(JSON.stringify({ alg: "RS256", typ: "JWT" })) + "." + encode(JSON.stringify({
    iss: account.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: account.token_uri,
    iat: now,
    exp: now + 3600,
  }));
  const pem = account.private_key.replace(/-----[^-]+-----|\s/g, "");
  const key = await crypto.subtle.importKey(
    "pkcs8",
    Uint8Array.from(atob(pem), (c) => c.charCodeAt(0)),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned));
  const response = await fetch(account.token_uri, {
    method: "POST",
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: unsigned + "." + encode(signature),
    }),
  });
  if (!response.ok) throw new Error(`Google sign-in failed: ${response.status}`);
  return (await response.json()).access_token;
}

/** "sent", "gone" (the phone no longer exists), "retry" or "refused". */
async function deliver(settings: Settings, bearer: string, row: Waiting, fid: string) {
  // The same order replaces its earlier notification of the same sort.
  const tag = `${row.order_id}:${row.kind === "message" ? "message" : "order"}`;
  try {
    const response = await fetch(
      `${settings.fcmUrl ?? "https://fcm.googleapis.com"}/v1/projects/${settings.account.project_id}/messages:send`,
      {
        method: "POST",
        headers: { Authorization: `Bearer ${bearer}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          message: {
            fid,
            notification: { title: row.title, body: row.body },
            data: { order_id: row.order_id ?? "", kind: row.kind },
            android: { priority: "HIGH", notification: { tag } },
            apns: { headers: { "apns-collapse-id": tag }, payload: { aps: { sound: "default" } } },
          },
        }),
      },
    );
    if (response.ok) return "sent";
    const details = (await response.json().catch(() => null))?.error?.details ?? [];
    if (details.some((d: Json) => d.errorCode === "UNREGISTERED")) return "gone";
    return response.status === 429 || response.status >= 500 || response.status === 401 ? "retry" : "refused";
  } catch {
    return "retry";
  }
}

export async function sendWaiting(settings: Settings) {
  const rpc = async (name: string, body: Json) => {
    const response = await fetch(`${settings.supabaseUrl}/rest/v1/rpc/${name}`, {
      method: "POST",
      headers: {
        apikey: settings.serviceKey,
        Authorization: `Bearer ${settings.serviceKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(body),
    });
    if (!response.ok) throw new Error(`${name} failed: ${response.status}`);
    return response.status === 204 ? null : await response.json();
  };
  const counts = { sent: 0, gone: 0, retry: 0, refused: 0 };
  let bearer: string | undefined;
  for (let round = 0; round < 10; round++) {
    const rows: Waiting[] = await rpc("claim_push_batch", { p_limit: 50 });
    if (rows.length === 0) break;
    bearer ??= await accessToken(settings.account);
    await Promise.all(rows.map(async (row) => {
      const results = await Promise.all(row.tokens.map((fid) => deliver(settings, bearer!, row, fid)));
      for (const result of results) counts[result]++;
      await rpc("finish_push", {
        p_notification_id: row.notification_id,
        // Do not repeat it on one phone because another could not be reached.
        p_done: results.includes("sent") || !results.includes("retry"),
        p_dead_tokens: row.tokens.filter((_, i) => results[i] === "gone"),
      });
    }));
  }
  return counts;
}
