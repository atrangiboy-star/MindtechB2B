import { createClient } from "@supabase/supabase-js";
import { mkdir, writeFile } from "node:fs/promises";
import { isAbsolute, relative, resolve, sep } from "node:path";

const supabaseUrl = process.env.SUPABASE_URL;
const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
const root = resolve(process.env.BACKUP_STORAGE_DIR ?? "backup-output/storage");

if (!supabaseUrl || !serviceRoleKey) {
  throw new Error("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required.");
}

function safePath(...parts) {
  const target = resolve(root, ...parts);
  const pathFromRoot = relative(root, target);
  if (pathFromRoot === ".." || pathFromRoot.startsWith(`..${sep}`) || isAbsolute(pathFromRoot)) {
    throw new Error("Storage object path escaped the backup directory.");
  }
  return target;
}

const supabase = createClient(supabaseUrl, serviceRoleKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});

const { data: buckets, error: bucketsError } = await supabase.storage.listBuckets();
if (bucketsError) throw new Error(`Could not list storage buckets: ${bucketsError.message}`);

const manifest = {
  format_version: 1,
  created_at: new Date().toISOString(),
  buckets: [],
  objects: [],
};
let objectCount = 0;

async function copyPrefix(bucket, prefix = "") {
  const limit = 100;
  let offset = 0;

  while (true) {
    const { data, error } = await supabase.storage.from(bucket.name).list(prefix, {
      limit,
      offset,
      sortBy: { column: "name", order: "asc" },
    });
    if (error) throw new Error(`Could not list objects in a storage bucket: ${error.message}`);

    for (const entry of data ?? []) {
      const key = [prefix, entry.name].filter(Boolean).join("/");
      if (entry.id == null && entry.metadata == null) {
        await copyPrefix(bucket, key);
        continue;
      }

      const { data: blob, error: downloadError } = await supabase.storage.from(bucket.name).download(key);
      if (downloadError || !blob) {
        throw new Error(`Could not download an object from a storage bucket: ${downloadError?.message ?? "empty response"}`);
      }

      const filePath = safePath(bucket.name, ...key.split("/"));
      await mkdir(resolve(filePath, ".."), { recursive: true });
      await writeFile(filePath, Buffer.from(await blob.arrayBuffer()));
      manifest.objects.push({ bucket: bucket.name, key, content_type: entry.metadata?.mimetype ?? null });
      objectCount += 1;
    }

    if ((data?.length ?? 0) < limit) break;
    offset += limit;
  }
}

for (const bucket of buckets ?? []) {
  manifest.buckets.push({
    name: bucket.name,
    public: Boolean(bucket.public),
    file_size_limit: bucket.fileSizeLimit ?? null,
    allowed_mime_types: bucket.allowedMimeTypes ?? null,
  });
  await copyPrefix(bucket);
}

await mkdir(root, { recursive: true });
await writeFile(resolve(root, "manifest.json"), JSON.stringify(manifest, null, 2), { mode: 0o600 });
process.stdout.write(`Storage export completed: ${manifest.buckets.length} buckets, ${objectCount} files.\n`);
