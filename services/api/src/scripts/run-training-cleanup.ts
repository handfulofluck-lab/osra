import { runTrainingDataExpiry } from "../jobs/trainingDataExpiry.js";

/**
 * One clean-up of the training sets (#1373, ADR-0050), for the task that holds them when the API servers can't reach them,
 * such as the task that exports to the training bucket. Run it at least every half hour while a set exists.
 *
 *   node dist/scripts/run-training-cleanup.js   (from /app/services/api in the API image)
 *
 * Prints the job's one JSON line. Exits 1 unless nothing is left to do.
 */
process.exit((await runTrainingDataExpiry()) ? 0 : 1);
