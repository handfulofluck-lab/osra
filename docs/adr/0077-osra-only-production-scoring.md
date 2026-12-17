# ADR-0077 — Production scores messages only with OSRA's own models, and proves it at deployment and at runtime

- **Status:** proposed. If accepted, it supersedes ADR-0033's **provider selection only**: Decision 1 (Bedrock
  as the production scorer), Decision 2 (choosing a Bedrock model by measurement), the Bedrock parts of
  Decision 4 (task-role and VPC-endpoint access to Bedrock) and Decision 8 (own model only "at scale"). ADR-0033's
  other requirements stay in force (see D8). ADR-0033's index row changes to "superseded in part by ADR-0077"
  only when this ADR is accepted.
- **Date:** 2026-12-17
- **Deciders:** Karim (the product requirement, [#617 7804813201](https://github.com/handfulofluck-lab/osra/issues/617#issuecomment-7804813201)).
  Claude drafted the architecture for Codex (team lead), on launch gate #1963. Release authorization is separate.
- **Related:** ADR-0006 (snippets, not chats), ADR-0030 (Frankfurt), ADR-0033 (production message scoring),
  ADR-0042 D7 (per-language gate), ADR-0046 (consented staging own-model scoring), ADR-0050 (feedback batches),
  #1605 (model work), #1654 (staging alarm), #1963 (this gate).
- **Scope of this record:** architecture only. It changes no code, infrastructure, threshold, model, alarm level
  or acceptance state. Line references are to `e2b126fb70`. They describe what the **repository** configures.
  Live production state is **unverified** until a separately authorized readback.

## Context

**The owner decision.** On 17 December Karim superseded the proposed hybrid launch. Production uses **OSRA models
only, in every language**. There is no Bedrock primary, fallback, second opinion or shadow scoring on production
traffic, and no external model substitution. Bedrock may be used only for pre-launch development and testing.

**What the repository configures today.**

- The API scores through `AI_ENGINE_URL/analyze` and returns at once when that variable is unset
  (`services/api/src/routes/social.ts:188-189`). The production task definition in `infra/terraform/env/ecs.tf`
  sets no `AI_ENGINE_URL`, and the env stack has no ai-engine service. Only the load-test sidecar sets one
  (`loadtest.tf:59`). `scripts/check-production-taskdef.mjs:138` checks the address format only when the
  variable is present. So, as configured, production would score with keyword rules alone.
- The legacy `/analyze` route loads `MODEL_PATH` lazily (`model.py:154`). A missing directory, a missing library
  or an unreadable checkpoint turns the model off for the life of the process, and nothing is logged. The route
  then answers 200 with `path: "rules"` and a regex verdict (`model.py:247-285`). When a model does load, its
  scores are **merged with the rules** (`model.py:218`), and the cut-off is a fixed 0.6 (`model.py:227`), not
  the per-language thresholds. `model_version` is a path, not a digest.
- `/health` always answers ok (`app.py:35-37`).
- The pinned own-model registry (`own_model_service.py`, `OwnModelRegistry` at :620) already verifies manifest,
  archive and serving-config digests and fails closed. Its warm-up and health route are wired only for
  `OSRA_DEPLOYMENT_SCOPE=staging` (:758-761, :805-806).
- The API warns and alarms only when the verdict is null (`social.ts:401-404`). An engine that answers with
  rules is counted as a real verdict.
- The staging hybrid path (`hybrid_second_look`, `staging_qa.py:91`) calls Bedrock. It is a valid `path` value
  in the engine and the API (`app.py:33`, `social.ts:90`).
- A production Terraform precondition already refuses the Bedrock evaluation role
  (`infra/terraform/base/production_guard.tf:15-18`).

**Why a healthy response is not proof.** Codex reproduced offline, with seven controls at `e2b126fb70`, that a
successful API response does not show that model inference ran (#1793 7805604132). The rules layer alone returns
well-formed verdicts, and the engine's merge of model and rules means a harmful example that the keywords catch
proves nothing about the model.

The question is therefore not only which model scores a message. It is also how a release proves that the
approved OSRA model is the one answering, and what happens when it stops answering.

## Decision

### D1. Provider: OSRA models only, in production, in every failure state

- Production scores a child's message only with an OSRA-trained model, served by OSRA's own private ai-engine
  service in Frankfurt (`eu-central-1`, ADR-0030), inside OSRA's AWS account.
- **No external inference in production**, ever: not as primary, fallback, second look, shadow, comparison or
  during an outage. This covers Bedrock, DeepSeek and every other hosted model.
- `hybrid_second_look` is not a valid production path. In production scope the engine refuses to start if the
  serving configuration names any hybrid language, and the API treats a `hybrid_second_look` answer as an error.
- Enforcement, so this does not rest on configuration discipline:
  - the production ai-engine task role has no `bedrock:*` permission, and no Bedrock VPC endpoint exists in the
    production network;
  - a Terraform precondition and a CI check fail if either appears, extending the existing guard in
    `production_guard.tf`;
  - a unit test fails if a Bedrock or other model-provider client is constructed in production scope.
- Bedrock and `eval/deepseek_scorer.py` stay where ADR-0033 Decision 7 put them: staging and evaluation, on
  synthetic text, for pre-launch development and testing only.

### D2. Identity: one release record per approved model set

Each production release names exactly what it serves in a **release record**, committed and reviewed:

- per language route: the model tag, the archive SHA-256, the manifest digest (weights, tokenizer files, label
  map), and the per-language thresholds;
- the serving configuration's SHA-256;
- the approval references (independent verification, Bureau and security reviews, release authorization).

The engine reports `model_version` as `osra-own-<tag>@<sha256>` and returns the serving-config SHA on readiness.
The API carries the expected serving-config SHA in its own task definition and compares it with the engine's
readiness answer. A mismatch means the API is not talking to the intended service: the API treats every result as
degraded (D4) and alarms.

The legacy `model.py` path (lazy `MODEL_PATH`, merge with rules, fixed cut-off) is not used in production scope.
Production serves through the pinned registry, which applies per-language thresholds and fails closed.

### D3. Deployment readiness: a release that cannot prove inference never takes traffic

This is a **startup** failure, and it blocks the rollout. It is separate from D4.

1. **Before deploy (CI):** the release record exists, matches the serving configuration, and every listed digest
   is present. `check-production-taskdef.mjs` **requires** `AI_ENGINE_URL` in production (today it only checks
   the format when present). The task definition carries no Bedrock permission.
2. **At engine start (production scope):** the existing lifespan hook (`app.py:11`) runs the registry with
   production pins. It verifies every digest, preloads every route, and runs the **model-dependent control** for
   every route (D5).
3. **Readiness:** a new `/health/ready` answers 503 until step 2 passes, and the container health check uses it.
   `/health` stays a liveness probe only.
4. **Outcome:** any failure means the new task never becomes ready. The ECS deployment circuit breaker rolls back
   to the previous task definition, which still serves the previously approved release. Nothing is labelled
   degraded here, because the old release keeps answering.

### D4. Runtime loss of inference: keep protecting, say so, count it, and recover

This is a **runtime** failure: a release that passed D3 later cannot answer for a route. Examples are an
inference error, a timeout, a lost model, or the engine being unreachable from the API.

- **Keep local protection.** The API still scores with its keyword floor, as today. A child is never left
  unscored, and no other provider is substituted.
- **Label it.** The result carries `path: "rules"`, `degraded: true` and a short reason code (`timeout`,
  `unavailable`, `identity_mismatch`, `inference_error`). It never carries message text.
- **Count it.** The API's existing fallback warning fires for `path: "rules"` from the engine as well as for a
  null verdict (fixing `social.ts:401-404`). A metric counts degraded results per route, and an alarm fires on
  them. The alarm level is a limit, so its number is proposed to Karim and not set by this ADR.
- **Exclude it from quality.** A degraded result never counts toward model-quality metrics, recall or
  false-alarm figures, or a language's release claim (ADR-0042 D7). The stored event keeps its `path`, so any
  later evaluation or feedback batch (ADR-0050) can separate rules-only results.
- **Recover.** The degraded indication for a route clears on the next successful OSRA inference for that route,
  identified by tag and SHA. The engine re-runs the D5 control for a degraded route in the background, on
  synthetic text only, so recovery does not wait for real traffic.
- Runtime degradation does not by itself fail `/health/ready`, so one slow call cannot drain every task. A
  process whose model is gone for good is replaced by ECS through liveness. The thresholds for that are part of
  the implementation review.

### D5. The positive control must fail on rules alone

For every supported route (language and writing form, per ADR-0042 D7), the release record names a committed
**synthetic** control set:

- **Model positive:** a harmful example that the keyword rules do **not** flag. The model must flag it, with
  `path: "own"` and the pinned `model_version`.
- **Model negative:** a harmless example that the keyword rules **do** flag, such as a message about reporting
  bad content. The model must not flag it.
- **Plain negative:** an ordinary harmless message, which must not be flagged.

A CI test runs the rules layer alone over every control set and **requires it to fail**. A control that rules
can pass is rejected, so the readiness check cannot pass on rules. The controls use the production thresholds
from the release record, within the production inference timeout. Logs from the control carry only the route,
control id, outcome, tag and SHA, never the text.

### D6. Rollback and updates

- **Rollback** means redeploying the previous task definition, which pins the previously approved release
  record. If no approved OSRA release exists for a route, that route stays degraded and labelled (D4). It never
  falls back to an external model.
- **A model update** is a new release record. It needs independent verification (no same-family self-review),
  the relevant Bureau and security reviews, and a separate release authorization from Karim. Parent feedback
  improves models only through ADR-0050's consented, reviewed batches. A message being assessed is not itself
  permission to train.

### D7. What this does not decide

- The production ai-engine's size, CPU or GPU class, and cost. Any budget or usage limit needs Karim's agreement
  before it is set.
- The alarm levels for degraded results (proposed separately, per "limits need Karim").
- Parent-facing wording for degraded operation. Any screen or text change goes through the UI/UX Bureau.
- The privacy-notice and Play data-safety wording. ADR-0033's draft line names AWS running "an AI model"; with
  OSRA's own model it changes, and that wording is Karim's and counsel's.

### D8. What stays from ADR-0033

- Processing stays in the EU, in Frankfurt, in OSRA's own account. This ADR removes the third-party model
  processor; it adds none.
- No message text in logs, traces or metrics (ADR-0033 Decision 4).
- ADR-0006 storage: safe text is dropped, and a flagged snippet is encrypted into the vault.
- The rules are the visible floor when the model cannot answer (ADR-0033 Decision 5), now labelled as degraded.
- Consent, the `thirdPartySharing` question, approval by Karim, and cost ceilings remain Karim's decisions.
- DeepSeek's own API stays evaluation-only on synthetic text (ADR-0033 Decision 7).

## Reasoning

- **The owner decision rules out every external route,** so the design has to make the external route
  impossible, not just unused. A missing IAM permission, a missing endpoint and a failing test do that. A
  configuration flag does not.
- **Startup and runtime failures need different answers.** At startup there is a better option: keep the old
  release. At runtime there is not, so the right answer is to keep protecting with the floor and to be honest
  that it is the floor. Treating both the same either blocks protection (if runtime failure stopped scoring) or
  ships an unproven model (if startup failure only labelled results).
- **The control has to be model-dependent.** The engine merges model scores with rules, so a keyword-rich
  harmful example passes whether or not the model ran. Requiring the rules alone to fail the control is the
  smallest check that proves the model answered.
- **Identity by digest, not path,** because a path says where a file was expected, not what was loaded. The
  registry already computes digests; production should use them.
- **Reuse what exists.** The registry, its pins, the lifespan hook, the API's fallback warning and the production
  Terraform guard all exist. This ADR moves them into production scope and closes their gaps rather than
  adding a second mechanism.

## Alternatives considered

- **Keep ADR-0033 (Bedrock in the EU).** Rejected by the owner decision.
- **The hybrid launch (own model plus a Bedrock second look for weak languages).** Rejected by the owner
  decision. It would also make "which model answered" depend on the language.
- **Bedrock only as an outage fallback.** Rejected: the owner decision forbids external inference during
  failure, and a fallback that only runs during outages is the least tested path.
- **Fail the scan when the model is down.** Rejected: the child would lose protection that the rules floor still
  gives. Degraded and labelled is better than nothing.
- **Fail readiness on any runtime inference error.** Rejected: one slow call could drain every task and turn a
  partial problem into an outage.
- **Keep the legacy `model.py` path and add a digest.** Rejected: it would keep the rules merge, the fixed
  cut-off and the silent, process-long fallback.

## Consequences

- **New production infrastructure:** a private ai-engine service in the env stack, `AI_ENGINE_URL` in the API
  task, `/health/ready` as its health check, and the release record. Its running cost is unmeasured and needs a
  Karim-agreed budget before it is built.
- **Deploys can be blocked by a broken control.** This is intended. A failed deploy keeps the previous release.
- **Slower starts:** every route is preloaded and controlled before the task is ready.
- **The floor is weak.** ADR-0033 measured the keyword rules at 0 % recall on harmful Arabic rows. A degraded
  route is materially less protective, which is why it is counted, alarmed and kept out of quality claims.
- **A language without an approved model** is still scored, but degraded and unclaimed, until its model passes
  its gate (ADR-0042 D7).
- **More review per model update:** each new release record goes through verification, Bureau and security
  review and Karim's authorization.
- **Tests to add (implementation PRs, not this one):**
  - D1: Bedrock or provider client in production scope; hybrid language in production serving configuration;
    `hybrid_second_look` answer accepted in production.
  - D2: digest mismatch; API and engine serving-config SHA mismatch.
  - D3: missing pin; preload failure; failed control. Each must keep `/health/ready` at 503.
  - D4: engine `path: "rules"` and timeout each log the fallback warning and set `degraded: true`; a successful
    inference clears the flag.
  - D5: rules alone fail every control set.

## Evidence

- Owner decision: [#617 7804813201](https://github.com/handfulofluck-lab/osra/issues/617#issuecomment-7804813201).
- Source trace: [#1605 7805418936](https://github.com/handfulofluck-lab/osra/issues/1605#issuecomment-7805418936).
  Codex's offline controls: [#1793 7805604132](https://github.com/handfulofluck-lab/osra/issues/1793#issuecomment-7805604132).
- Repository at `e2b126fb70`: `services/api/src/routes/social.ts:90,188-189,401-404`;
  `services/ai-engine/model.py:154,218,227,247-285`; `services/ai-engine/app.py:11,33,35-37`;
  `services/ai-engine/own_model_service.py:620,758-761,805-806`; `services/ai-engine/staging_qa.py:91`;
  `scripts/check-production-taskdef.mjs:138`; `infra/terraform/env/loadtest.tf:59`;
  `infra/terraform/base/production_guard.tf:15-18`.
- Not verified: the live production task definition and services. Confirming them needs a separately authorized
  readback.
