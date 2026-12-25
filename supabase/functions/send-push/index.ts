// Setup: docs/server-functions.md. Secrets live in the project's function settings.
import { jobHandler } from "../_shared/server.ts";
import { sendWaiting } from "./push.ts";

declare const Deno: {
  env: { get(name: string): string | undefined };
  serve(handler: (request: Request) => Promise<Response>): void;
};

Deno.serve(
  jobHandler((name) => Deno.env.get(name), (server) =>
    sendWaiting({ ...server, account: JSON.parse(Deno.env.get("FIREBASE_SERVICE_ACCOUNT")!) })),
);
