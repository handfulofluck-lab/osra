import { mkdir, readFile, readdir, rename, rm, stat, writeFile } from "node:fs/promises";
import { dirname, join, resolve, sep } from "node:path";
import {
  DeleteObjectCommand,
  GetObjectCommand,
  ListObjectVersionsCommand,
  PutObjectCommand,
  S3Client,
} from "@aws-sdk/client-s3";

/**
 * #1373, ADR-0050: the one place where exported training sets live, a folder or the training bucket.
 *
 * A set is written there directly, so no second copy stays behind on a server. A delete returns only
 * when nothing is left, which for the bucket takes a second look. Otherwise it throws, and the set is not recorded as deleted.
 */
export const TRAINING_BATCH_SENSITIVITY = "sensitive_user_text_redacted" as const;
/** Training data never leaves Frankfurt (ADR-0050, ADR-0030). A bucket elsewhere refuses these calls. */
export const TRAINING_BUCKET_REGION = "eu-central-1";
/** Under `input/`, which the bucket empties after at most 29 days (`infra/terraform/ml-training`). */
const BUCKET_PREFIX = "input/feedback/";
const SET_KEY = /^\d{4}-\d{2}\/feedback-batch-([\w-]+)\.(?:jsonl|manifest\.json)(?:\.tmp)?$/;

export interface BatchArtifactInput {
  runId: string;
  monthKey: string;
  jsonl: string;
  sha256: string;
  exportedCount: number;
  threshold: number;
  createdAt: Date;
}

export interface BatchArtifactWriter {
  write(input: BatchArtifactInput): Promise<{ uri: string }>;
  /** Delete an uncommitted staging artifact (and sibling manifest) if the DB transaction aborts. */
  cleanup?(uri: string): Promise<void>;
}

export interface SetFile {
  key: string;
  runId: string;
  modified: Date;
}

export interface TrainingSetStore extends BatchArtifactWriter {
  cleanup(uri: string): Promise<void>;
  /** Whether this store is the place that `uri` names, and can be used now. */
  holds(uri: string): Promise<boolean>;
  read(uri: string): Promise<string>;
  /** Writes a smaller version of a stored set over the old one. When it fails, the old one stays for the next try. */
  replace(input: BatchArtifactInput): Promise<void>;
  /** Every file of a set in the store, also those that no database row names. */
  files(): Promise<SetFile[]>;
  /** Deletes one listed file and confirms it. */
  removeFile(key: string): Promise<void>;
}

interface Blobs {
  root: string;
  usable(): Promise<boolean>;
  /** Writes the file, or replaces it so that nothing of the old one is left. */
  put(key: string, body: string): Promise<void>;
  get(key: string): Promise<string>;
  /** Deletes and confirms; throws when anything is left. */
  remove(key: string): Promise<void>;
  list(): Promise<Array<{ key: string; modified: Date }>>;
}

const manifestKey = (key: string) => key.replace(/\.jsonl$/, ".manifest.json");

function storeOn(blobs: Blobs): TrainingSetStore {
  const keyOf = (uri: string): string => {
    const key = uri.startsWith(blobs.root) ? uri.slice(blobs.root.length) : "";
    if (!SET_KEY.test(key)) throw new Error("training_set_not_in_this_store");
    return key;
  };
  const removeSet = async (key: string) => {
    await blobs.remove(key);
    await blobs.remove(manifestKey(key));
  };
  const keyFor = (input: BatchArtifactInput) => `${input.monthKey}/feedback-batch-${input.runId}.jsonl`;
  const putSet = async (input: BatchArtifactInput) => {
    const manifest = {
      runId: input.runId,
      monthKey: input.monthKey,
      exportedCount: input.exportedCount,
      threshold: input.threshold,
      artifactSha256: input.sha256,
      createdAt: input.createdAt.toISOString(),
      provenanceKind: "real_user_feedback",
      sensitivity: TRAINING_BATCH_SENSITIVITY,
    };
    await blobs.put(keyFor(input), input.jsonl);
    await blobs.put(manifestKey(keyFor(input)), `${JSON.stringify(manifest, null, 2)}\n`);
  };
  return {
    async write(input) {
      const key = keyFor(input);
      try {
        await putSet(input);
      } catch (err) {
        // A failed answer doesn't mean that nothing was stored.
        await removeSet(key).catch(() => {});
        throw err;
      }
      return { uri: blobs.root + key };
    },
    replace: putSet,
    cleanup: async (uri) => removeSet(keyOf(uri)),
    async holds(uri) {
      try {
        keyOf(uri);
      } catch {
        return false;
      }
      return blobs.usable();
    },
    read: async (uri) => blobs.get(keyOf(uri)),
    async files() {
      if (!(await blobs.usable())) return [];
      return (await blobs.list()).flatMap(({ key, modified }) => {
        const runId = SET_KEY.exec(key)?.[1];
        return runId ? [{ key, runId, modified }] : [];
      });
    },
    removeFile: (key) => blobs.remove(key),
  };
}

/** Sets in a folder: `<outputDir>/<month>/feedback-batch-<runId>.jsonl` and its `.manifest.json`. */
export function createFileBatchArtifactWriter(outputDir: string): TrainingSetStore {
  const dir = resolve(outputDir);
  return storeOn({
    root: dir + sep,
    usable: () => stat(dir).then((s) => s.isDirectory(), () => false),
    async put(key, body) {
      const path = join(dir, key);
      await mkdir(dirname(path), { recursive: true });
      await writeFile(`${path}.tmp`, body, "utf8");
      await rename(`${path}.tmp`, path);
    },
    get: (key) => readFile(join(dir, key), "utf8"),
    // It throws when the file can't be deleted, and accepts one that is already gone.
    remove: (key) => rm(join(dir, key), { force: true }),
    async list() {
      const found: Array<{ key: string; modified: Date }> = [];
      for (const month of await readdir(dir, { withFileTypes: true })) {
        if (!month.isDirectory()) continue;
        for (const name of await readdir(join(dir, month.name))) {
          const file = await stat(join(dir, month.name, name)).catch(() => null);
          if (file) found.push({ key: `${month.name}/${name}`, modified: file.mtime });
        }
      }
      return found;
    },
  });
}

/**
 * Sets in the training bucket. It needs `s3:PutObject`, `s3:GetObject`, `s3:DeleteObject` and `s3:DeleteObjectVersion` on
 * `input/feedback/*`, and `s3:ListBucketVersions` on the bucket.
 */
export function createBucketBatchArtifactWriter(
  bucket: string,
  client: Pick<S3Client, "send"> = new S3Client({ region: TRAINING_BUCKET_REGION }),
): TrainingSetStore {
  /** All versions: in a bucket that keeps them, a plain delete or a new upload only hides the old text. */
  const versions = async (prefix: string) => {
    const found: Array<{ key: string; version?: string; latest: boolean; modified: Date }> = [];
    let next: { KeyMarker?: string; VersionIdMarker?: string } | null = {};
    while (next) {
      const page: import("@aws-sdk/client-s3").ListObjectVersionsCommandOutput = await client.send(
        new ListObjectVersionsCommand({ Bucket: bucket, Prefix: prefix, ...next }),
      );
      for (const item of page.Versions ?? []) {
        if (item.Key) found.push({ key: item.Key, version: item.VersionId, latest: item.IsLatest === true, modified: item.LastModified ?? new Date(0) });
      }
      next = page.IsTruncated ? { KeyMarker: page.NextKeyMarker, VersionIdMarker: page.NextVersionIdMarker } : null;
    }
    return found;
  };
  const versionsOf = async (key: string) => (await versions(BUCKET_PREFIX + key)).filter((v) => v.key === BUCKET_PREFIX + key);
  const removeVersions = async (key: string, which: (v: { latest: boolean }) => boolean) => {
    for (const { version } of (await versionsOf(key)).filter(which)) {
      await client.send(new DeleteObjectCommand({ Bucket: bucket, Key: BUCKET_PREFIX + key, VersionId: version }));
    }
    if ((await versionsOf(key)).some(which)) throw new Error("training_set_still_there");
  };
  return storeOn({
    root: `s3://${bucket}/${BUCKET_PREFIX}`,
    usable: async () => true,
    async put(key, body) {
      await client.send(new PutObjectCommand({ Bucket: bucket, Key: BUCKET_PREFIX + key, Body: body }));
      await removeVersions(key, (v) => !v.latest);
    },
    async get(key) {
      const object = await client.send(new GetObjectCommand({ Bucket: bucket, Key: BUCKET_PREFIX + key }));
      if (!object.Body) throw new Error("training_set_empty_answer");
      return object.Body.transformToString("utf-8");
    },
    async remove(key) {
      await removeVersions(key, () => true);
    },
    list: async () =>
      (await versions(BUCKET_PREFIX)).map(({ key, modified }) => ({ key: key.slice(BUCKET_PREFIX.length), modified })),
  });
}

/** The store this process is set up for, or null: then it can neither export nor clean files. The bucket comes first. */
export function trainingSetStore(env: NodeJS.ProcessEnv = process.env): TrainingSetStore | null {
  if (env.TRAINING_BATCH_BUCKET) return createBucketBatchArtifactWriter(env.TRAINING_BATCH_BUCKET);
  return env.TRAINING_BATCH_OUTPUT_DIR ? createFileBatchArtifactWriter(env.TRAINING_BATCH_OUTPUT_DIR) : null;
}
