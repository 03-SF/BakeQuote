// Shared by the server functions. Plain web APIs, so Node can test it too.

export type Server = { supabaseUrl: string; serviceKey: string };

export function serverHeaders(server: Server) {
  return {
    apikey: server.serviceKey,
    Authorization: `Bearer ${server.serviceKey}`,
    "Content-Type": "application/json",
  };
}

export async function rpc(server: Server, name: string, body: Record<string, unknown>) {
  const response = await fetch(`${server.supabaseUrl}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: serverHeaders(server),
    body: JSON.stringify(body),
  });
  if (!response.ok) throw new Error(`${name} failed: ${response.status}`);
  return response.status === 204 ? null : await response.json();
}

type Env = (name: string) => string | undefined;

/** Answers only callers that know JOB_SECRET: the scheduler and the webhook. */
export function jobHandler(env: Env, job: (server: Server) => Promise<unknown>) {
  return async (request: Request): Promise<Response> => {
    const secret = env("JOB_SECRET");
    if (!secret || request.headers.get("x-job-secret") !== secret) {
      return new Response("Not allowed", { status: 401 });
    }
    try {
      return Response.json(
        await job({ supabaseUrl: env("SUPABASE_URL")!, serviceKey: env("SUPABASE_SERVICE_ROLE_KEY")! }),
      );
    } catch (error) {
      console.error(error instanceof Error ? error.message : "Job failed");
      return new Response("Failed", { status: 500 });
    }
  };
}
