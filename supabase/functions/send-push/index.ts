// Setup: docs/push-setup.md. Secrets live in the project's function settings.
import { sendWaiting } from "./push.ts";

declare const Deno: {
  env: { get(name: string): string | undefined };
  serve(handler: (request: Request) => Promise<Response>): void;
};

Deno.serve(async (request) => {
  const secret = Deno.env.get("PUSH_SECRET");
  if (!secret || request.headers.get("x-push-secret") !== secret) {
    return new Response("Not allowed", { status: 401 });
  }
  try {
    return Response.json(
      await sendWaiting({
        supabaseUrl: Deno.env.get("SUPABASE_URL")!,
        serviceKey: Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
        account: JSON.parse(Deno.env.get("FIREBASE_SERVICE_ACCOUNT")!),
      }),
    );
  } catch (error) {
    console.error(error instanceof Error ? error.message : "send-push failed");
    return new Response("Failed", { status: 500 });
  }
});
