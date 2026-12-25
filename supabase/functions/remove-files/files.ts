// Deletes the files of deleted accounts through the Storage API.
import { rpc, type Server, serverHeaders } from "../_shared/server.ts";

export async function removeFiles(server: Server) {
  const counts = { removed: 0, failed: 0 };
  for (let round = 0; round < 10; round++) {
    const rows: { bucket_id: string; name: string }[] = await rpc(server, "claim_file_removals", { p_limit: 100 });
    if (rows.length === 0) break;
    const buckets = new Map<string, string[]>();
    for (const row of rows) buckets.set(row.bucket_id, [...(buckets.get(row.bucket_id) ?? []), row.name]);
    for (const [bucket, names] of buckets) {
      const response = await fetch(`${server.supabaseUrl}/storage/v1/object/${bucket}`, {
        method: "DELETE",
        headers: serverHeaders(server),
        body: JSON.stringify({ prefixes: names }),
      }).catch(() => null);
      // A file that is already gone also counts as removed.
      if (response?.ok) {
        await rpc(server, "finish_file_removals", { p_bucket_id: bucket, p_names: names });
        counts.removed += names.length;
      } else counts.failed += names.length;
    }
  }
  return counts;
}
