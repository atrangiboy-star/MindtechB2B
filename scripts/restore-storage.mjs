import { createClient } from "@supabase/supabase-js";
import { readFile } from "node:fs/promises";
import { isAbsolute, relative, resolve, sep } from "node:path";

const supabaseUrl = process.env.SUPABASE_URL;
const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
const root = resolve(process.env.RESTORE_STORAGE_DIR ?? "backup-output/storage");

if (!supabaseUrl || !serviceRoleKey) {
  throw new Error("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required.");
}

function safePath(...parts) {
  const target = resolve(root, ...parts);
  const pathFromRoot = relative(root, target);
  if (pathFromRoot === ".." || pathFromRoot.startsWith(`..${sep}`) || isAbsolute(pathFromRoot)) {
    throw new Error("Storage object path escaped the restore directory.");
  }
  return target;
}

const manifest = JSON.parse(await readFile(resolve(root, "manifest.json"), "utf8"));
if (manifest.format_version !== 1 || !Array.isArray(manifest.buckets) || !Array.isArray(manifest.objects)) {
  throw new Error("Unsupported or invalid storage backup manifest.");
}

const supabase = createClient(supabaseUrl, serviceRoleKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});

const { data: existingBuckets, error: listError } = await supabase.storage.listBuckets();
if (listError) throw new Error(`Could not list destination storage buckets: ${listError.message}`);
const existingNames = new Set((existingBuckets ?? []).map((bucket) => bucket.name));

for (const bucket of manifest.buckets) {
  if (existingNames.has(bucket.name)) continue;
  const { error } = await supabase.storage.createBucket(bucket.name, {
    public: Boolean(bucket.public),
    ...(bucket.file_size_limit != null ? { fileSizeLimit: bucket.file_size_limit } : {}),
    ...(bucket.allowed_mime_types != null ? { allowedMimeTypes: bucket.allowed_mime_types } : {}),
  });
  if (error) throw new Error(`Could not create a destination storage bucket: ${error.message}`);
  existingNames.add(bucket.name);
}

for (const object of manifest.objects) {
  if (typeof object.bucket !== "string" || typeof object.key !== "string") {
    throw new Error("Invalid object entry in storage backup manifest.");
  }
  const filePath = safePath(object.bucket, ...object.key.split("/"));
  const file = await readFile(filePath);
  const { error } = await supabase.storage.from(object.bucket).upload(object.key, file, {
    upsert: true,
    ...(object.content_type ? { contentType: object.content_type } : {}),
  });
  if (error) throw new Error(`Could not restore an object to a storage bucket: ${error.message}`);
}

process.stdout.write(`Storage restore completed: ${manifest.buckets.length} buckets, ${manifest.objects.length} files.\n`);
