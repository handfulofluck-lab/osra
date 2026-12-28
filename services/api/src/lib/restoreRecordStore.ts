import { GetObjectCommand, ListObjectsV2Command, PutObjectCommand, S3Client } from "@aws-sdk/client-s3";

/** The record itself is wrong. Everything else a store throws means that it can't be reached. */
export class RecordIsBroken extends Error {}

/** Where the record lives outside the database: write a name once, list, read. Nothing is overwritten or deleted. */
export interface RestoreRecordStore {
  /** The database remembers it, so that a copy never writes into another record. */
  readonly name: string;
  /** "exists" when the name was taken; the stored content then stays as it was. */
  putOnce(file: number, body: string): Promise<"stored" | "exists">;
  /** The numbers of all files after `file`, in order. */
  listAfter(file: number): Promise<number[]>;
  get(file: number): Promise<string | null>;
}

const PREFIX = "restore-record/";
const DIGITS = 10;
/** A lost connection must not hold the state row's lock for long. */
const REQUEST_TIMEOUT_MS = 10_000;

export const fileKey = (file: number): string => `${PREFIX}${String(file).padStart(DIGITS, "0")}.json`;

/** `RESTORE_RECORD_BUCKET` names the bucket. Unset: the record isn't kept and nothing is checked at the start. */
export function restoreRecordBucket(env: NodeJS.ProcessEnv = process.env): string | null {
  return env.RESTORE_RECORD_BUCKET?.trim() || null;
}

type S3Like = Pick<S3Client, "send">;

export function s3RestoreRecordStore(bucket: string, client: S3Like = new S3Client({ maxAttempts: 3 })): RestoreRecordStore {
  const options = () => ({ abortSignal: AbortSignal.timeout(REQUEST_TIMEOUT_MS) });
  return {
    name: bucket,
    async putOnce(file, body) {
      try {
        await client.send(new PutObjectCommand({
          Bucket: bucket, Key: fileKey(file), Body: body, ContentType: "application/json", IfNoneMatch: "*",
        }), options());
        return "stored";
      } catch (err) {
        if ((err as { name?: string }).name === "PreconditionFailed") return "exists";
        throw err;
      }
    },
    async listAfter(file) {
      const found: number[] = [];
      let token: string | undefined;
      do {
        const page = await client.send(new ListObjectsV2Command({
          Bucket: bucket, Prefix: PREFIX, StartAfter: fileKey(file), ContinuationToken: token,
        }), options());
        for (const { Key: key } of page.Contents ?? []) {
          const number = Number(key?.slice(PREFIX.length, -".json".length));
          // A name that isn't ours means that something else writes here: the record can't be trusted.
          if (!Number.isSafeInteger(number) || key !== fileKey(number)) throw new RecordIsBroken("restore record: unknown file name in the bucket");
          found.push(number);
        }
        token = page.NextContinuationToken;
      } while (token);
      return found;
    },
    async get(file) {
      try {
        const answer = await client.send(new GetObjectCommand({ Bucket: bucket, Key: fileKey(file) }), options());
        return (await answer.Body?.transformToString()) ?? null;
      } catch (err) {
        if ((err as { name?: string }).name === "NoSuchKey") return null;
        throw err;
      }
    },
  };
}
