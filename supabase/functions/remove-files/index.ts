// Setup: docs/server-functions.md.
import { jobHandler } from "../_shared/server.ts";
import { removeFiles } from "./files.ts";

declare const Deno: {
  env: { get(name: string): string | undefined };
  serve(handler: (request: Request) => Promise<Response>): void;
};

Deno.serve(jobHandler((name) => Deno.env.get(name), removeFiles));
