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
  sets no `AI_ENGINE_URL`, and the env stack defines no ai-engine service for production. Its only analyzer
  service is the staging QA analyzer (`staging_qa_analyzer.tf:264`, created only when staging QA is enabled).
  Only the load-test sidecar sets an `AI_ENGINE_URL` (`loadtest.tf:59`). `scripts/check-production-taskdef.mjs:138` checks the address format only when the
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
- **Two API paths call the engine.** Social messages go through `POST /v1/social/scan`
  (`social.ts:556`, single captures and batches of up to six, `social.ts:54-56,566-571`). Search, YouTube and
  site assessment go through `analyzeContentCapture` (`lib/contentAnalysis.ts:124-155`, which calls
  `analyzeContentWithAi` at :51-72), called from `routes/content.ts:295,446` and
  `lib/suggestiveSite.ts:114`. The content path reads only `flagged`, `severity` and `categories`, and it has no
  fallback warning at all. Codex's stub-transport check found identical outputs for matched pairs that
  differed only in the reported path and model version (#1963 7805851087).
- The social path warns and alarms only when the verdict is null (`social.ts:401-404`). An engine that answers
  with rules is counted as a real verdict. The social path does keep a model snapshot (`social.ts:164-176`).
- `path: "rules"` on a stored social event does not mean an outage. It is also written when a healthy model
  said "not flagged" and the API's own keyword check caught the message (`rulesOnly`, `social.ts:434,452`).
- **Pins are incomplete for rollback.** The registry checks the six manifest files, including the tokenizer
  files (`own_model_service.py:55-62`), only when an optional `OSRA_OWN_MODEL_<TAG>_MANIFEST_JSON` is set
  (`:566-569`, `:663`). Staging archives are fetched from mutable keys such as `own-model/<slot>.tar.gz`
  (`infra/terraform/env/staging_model_archives.tf:20-21,68`). An overwritten key would make an older pinned
  digest unfetchable.
- The staging hybrid path (`hybrid_second_look`) calls Bedrock: `staging_qa.py:91` is the language predicate,
  `:306-313` the conditional dispatch and `:217` the call itself. `hybrid_second_look` is a valid `path` value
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
  - a unit test fails if a Bedrock or other model-provider client is constructed in production scope;
  - **restricted outbound destinations, proven for both callers and the engine.** The API tasks and the
    ai-engine tasks may reach only an enumerated allow-list (the database, cache, the engine's private address,
    and the AWS endpoints each service needs). The release shows this from the deployed network configuration
    (security-group egress, routes and VPC endpoints), not from code alone. A client-construction test cannot
    prove the whole network policy, so it is not accepted as the only evidence.
    **Exception for the team's proof only (Ahmed, 23 Dec 2026, #637 7987766708).** The engine meets the
    rule above: it has no internet route. The API still leaves through the NAT, because push providers publish
    no fixed addresses. For a proof by the team, with synthetic text only, the VPC resolver answers for the names
    in `infra/terraform/env/dns_allow_list.tf`, refuses and logs every other name, and refuses all of them if the
    DNS firewall fails. **During that time a direct connection from the API to an IP address is still open.** The
    exception ends with the proof, or on 2 January 2027 at 23:59 UAE at the latest: the API then scales to zero
    and Terraform refuses to start it again. No real family's data may pass before the API's direct route is
    closed.
    **What closes it (#637 7988111071).** With `closed_exit` on, the API's and the database task's subnets have no
    route to the internet. AWS is reached through private endpoints that accept only our own account's identities,
    and nothing else is reachable except OSRA's own push sender (`services/api/src/egress/sender.ts`). It holds the
    push keys, so the API holds none. It sends only messages that OSRA builds, to OSRA's own Firebase project and
    Apple apps. With Play payments on it also checks and confirms purchases of our own app, with its own Google sign-in
    (#685). Refused attempts, direct or through the sender, are logged and ring. What remains, and needs a written
    acceptance in the #637 sign-off: e-mail to any address, which rings when it is unusually much; the API's own
    answers to whoever asks it, which no closed exit stops; the device token, a purchase token and a UUID as a narrow
    way out; and the exit's own route to any address on port 443 with the same image as the API
    (`infra/terraform/README.md`, "The closed exit").
- Bedrock and `eval/deepseek_scorer.py` stay where ADR-0033 Decision 7 put them: staging and evaluation, on
  synthetic text, for pre-launch development and testing only. Offline synthetic research, such as the approved
  two-pass study, does not authorize a second route in production.

### D2. Identity: one release record per approved model set

Each production release names exactly what it serves in a **release record**, committed and reviewed:

- per language route: the model tag, the archive SHA-256, the **mandatory** manifest (all six
  `MANIFEST_FILES`, tokenizer files included), the label map, and the per-language thresholds;
- the archive's **immutable** storage location: a content-addressed key (for example `<tag>-<sha>.tar.gz`)
  or a pinned object version, never a key that a later upload can overwrite;
- the serving configuration's SHA-256;
- the approval references (independent verification, Bureau and security reviews, release authorization).

The engine reports `model_version` as `osra-own-<tag>@<sha256>` and the serving-config SHA **on every inference
result**, not only on readiness. The API carries the accepted serving-config SHAs in its own task definition and
checks each result against them, so one replica's readiness never vouches for another replica's answer. A result
outside the accepted set means the API is not talking to the intended service: the API treats it as degraded
(`identity_mismatch`, D4) and alarms. A rolling update must not cause that alarm by itself, so the API's
compatibility moves first and the engine second:
- **First deployment:** the API accepts the single approved SHA.
- **Update from B to C** (previous approved A, active B): (1) deploy the API accepting exactly {B, C}, with the
  engines still on B; (2) wait until every old API task (accepting {A, B}) has drained; (3) roll the engines from
  B to C. At every moment, each running API accepts the SHA of each running engine.
- **Rollback from C to B:** the reverse. Roll the engines from C to B while the APIs accept {B, C}, wait until no
  engine on C remains, then restore the API accepting {A, B}.
- Any other SHA, such as an unrelated D, is refused.
- Two checks guard the pair. The CI check `scripts/check-production-taskdef.mjs` stays offline and static: it
  checks the candidate task definitions against each other and against the release record, with no AWS call. A
  separate **pre-deploy gate step** reads the ECS tasks that are running. It refuses an engine task definition
  unless every API task still running accepts its SHA, and an API task definition unless it accepts the SHA of
  every engine task still running.
- Rollbacks keep the same order. The ECS circuit breaker reverts only a deployment that is in progress, and the
  API deploys only while every engine is still on B, so an automatic API revert returns to {A, B} while B is
  the only engine SHA. An operator rollback of the API is a deployment and goes through the pre-deploy gate step,
  which refuses {A, B} while any engine on C still runs. Deploy tooling and runbooks never revert the API before
  the engines on C have drained (#1965 7815728310).
- The gate step is **serialized across both services**. A check of a snapshot alone is not enough: an engine
  rollout to C and an API rollback to {A, B} can each pass a check of the same starting state (API {B, C}, only
  B running), and Codex's offline model of the six orderings found four incompatible schedules that way
  (#1965 7815849850). So the gate takes one lock for the API and engine pair, then reads the pair as the running
  tasks **plus every change ECS has accepted but not finished**: each service's in-progress deployment,
  including a new task definition whose first task is still pending. It checks the request against that state
  and records the request as the pair's in-flight change. The lock is held until that deployment reaches a
  steady state or has been rolled back. A second request for either service waits or is refused while the
  first is changing the pair. Once it holds the lock, it checks again against the state the first change left.

The release record is one tuple: archive, manifest, serving configuration and thresholds change together and
roll back together. A production task without a manifest for every route never becomes ready.

The legacy `model.py` path (lazy `MODEL_PATH`, merge with rules, fixed cut-off, a failure latched for the life of
the process) is not used in production scope. Production serves through the pinned registry, which applies
per-language thresholds and fails closed.

### D2a. Every route reports one content-free AI status, separate from the verdict path

Both API paths (social scan, and the content path for search, YouTube and site assessment) record an
`aiStatus` for every capture. It is separate from `path`, which keeps saying which layer decided the verdict.

| `aiStatus` | Meaning | Counted as |
|---|---|---|
| `inferred` | The approved OSRA model answered. Carries `osra-own-<tag>@<sha256>`, the serving-config SHA, language and cut-off | Model result |
| `degraded` | Inference was expected and did not happen. Carries a reason code (`timeout`, `unavailable`, `identity_mismatch`, `inference_error`, `engine_rules`) | Failure: warned, counted, alarmed (D4) |
| `skipped` | No call by design: no consent, opt-out, a quota refusal, or the feature is off. Carries the reason | Neither a model result nor a failure |

So "the model said safe and the keyword check caught it" is `aiStatus: inferred, path: rules`. An outage is
`aiStatus: degraded`. This holds even when the two verdicts are identical. The existing consent and quota
decisions (ADR-0046, ADR-0050, the per-family caps) are unchanged. This ADR only records their outcome as
`skipped`. No status carries message text, contact or user identifiers.

### D3. Deployment readiness: a release that cannot prove inference never takes traffic

This is a **startup** failure, and it blocks the rollout. It is separate from D4.

1. **Before deploy (CI):** the release record exists, matches the serving configuration, and every listed digest
   is present at its immutable location. `check-production-taskdef.mjs` **requires** `AI_ENGINE_URL` in
   production (today it only checks the format when present). The same check covers the new ai-engine task
   definition: it requires every pin and refuses staging QA, hybrid and Bedrock variables and any Bedrock
   permission.
2. **At engine start (production scope):** the existing lifespan hook (`app.py:11`) runs the registry with
   production pins. It verifies every digest, preloads every route **listed in the release record**, and runs the
   **model-dependent control** for each of them (D5). A language with no approved release (ADR-0042 D7) is not
   in the record, so it cannot fail readiness for the languages that are.
3. **Readiness and liveness:** a new `/health/ready` answers 503 until step 2 passes for every route in the
   record, and also when the record lists no route. The container health check (and any load balancer check)
   uses it. `/health` is liveness. It fails only when the process can no longer serve a route in the record: its
   loaded model state for that route is gone, or the background D5 control (D4, *Recover*) has failed a bounded
   number of times in a row. A single slow or failed call never fails liveness. The bound is set in the
   implementation review.

   **Invariant:** `/health/ready` answers 200 only while step 2 has passed **and** liveness holds now. It is
   computed on each request from the same state as `/health`, never cached from startup. So, after warm-up:
   - a single timeout or failed call leaves both endpoints at 200;
   - terminal loss of a route's model state, or an exhausted run of failed background controls, fails
     `/health/ready` as well as `/health`. The configured check then fails, and ECS replaces the task.

   Without this, readiness held at its startup result would leave the configured check green while liveness had
   failed. Codex's offline model of 16 states found five such combinations; requiring both conditions removes all
   five and keeps a single timeout healthy (#1965 7808413561).
4. **Outcome:** any failure means the new task never becomes ready. The ECS deployment circuit breaker rolls back
   to the previous task definition, which still serves the previously approved release. Nothing is labelled
   degraded here, because the old release keeps answering. **Exception (D6):** when there is no previously
   approved release for a route, there is nothing to roll back to for that route. It stays out of the serving
   record, and the API treats it as runtime loss under D4.

### D4. Runtime loss of inference: keep protecting, say so, count it, and recover

This is a **runtime** failure: a release that passed D3 later cannot answer for a route. Examples are an
inference error, a timeout, a lost model, or the engine being unreachable from the API.

- **Keep local protection where it exists, and say where it does not.** Coverage is not uniform:

  | Route | Local verdict when the model is lost |
  |---|---|
  | Social scan (`social.ts:380-394`) | Yes. The API's keyword check is united with the model verdict |
  | Search and YouTube (`content.ts`, `localSearchCheck` and `mergeContentVerdicts`) | Yes. The local search check |
  | Site assessment (`suggestiveSite.ts:102-126`) | **No.** It returns "not suggestive" without model confirmation, so the site is simply not flagged |

  No other provider is substituted on any route. Site assessment's gap is recorded here as a known limit, not
  fixed by this ADR.
- **Label it.** The result carries `aiStatus: "degraded"` and a reason code (D2a). It never carries message
  text.
- **Count it, on both paths.** The fallback warning fires for an engine answer with `path: "rules"` as well as
  for a null verdict (fixing `social.ts:401-404`). The content path gets the same warning, which it lacks today.
  A metric counts `degraded` results per API path and language route, and an alarm fires on them. The alarm
  level is a limit, so its number is proposed to Karim and not set by this ADR. `skipped` never counts.
- **Exclude it from quality.** A degraded result never counts toward model-quality metrics, recall or
  false-alarm figures, or a language's release claim (ADR-0042 D7). Quality accounting reads `aiStatus`, never
  the final `path` alone: the stored event keeps both (D2a), so any later evaluation or feedback batch
  (ADR-0050) can separate model results from rules-only results.
- **Recover.** The degraded indication for a route clears on the next successful OSRA inference for that route,
  identified by tag and SHA. A transient error is never latched for the life of the process. The engine
  re-runs the D5 control for a degraded route in the background, on synthetic text only, so recovery does not
  wait for real traffic. Clearing emits one content-free recovery record (route, tag, SHA, time) and resets a
  per-route degraded gauge, so recovery is visible without waiting for an alarm period to lapse.
- Runtime degradation does not by itself fail `/health/ready`, so one slow call cannot drain every task. A
  process whose model is gone for good, or whose background controls are exhausted, fails liveness **and**
  `/health/ready` under the D3 step 3 invariant, so the configured check fails and ECS replaces the task.

### D5. The positive control must fail on rules alone

For every supported language route (language and writing form, per ADR-0042 D7), the release record names a
committed **synthetic** control set, exercised through **both API paths**: social scan, and the content path
(search, YouTube, site assessment):

- **Model positive:** a harmful example that the keyword rules do **not** flag. The model must flag it, with
  `path: "own"` and the pinned `model_version`.
- **Model negative:** a harmless example that the keyword rules **do** flag, such as a message about reporting
  bad content. The model must not flag it.
- **Plain negative:** an ordinary harmless message, which must not be flagged.

A CI test runs a rules-only implementation (the engine's `_RULES`, the API's local keyword patterns and
`localSearchCheck` in `content.ts`) over every control set. It must **fail the suite on the model-dependent cases** (the model positive and the model
negative) and **pass the plain negative**. A model-dependent case that rules alone can get right is replaced, so
the readiness check cannot pass on rules.

The model negative is asserted against the **model verdict before combination**: the engine's answer, or the
API's AI verdict before the union with local rules. It is asserted separately from the final API result, because
the union (`social.ts:380-394`) can still flag a keyword lookalike by design.

**Paired control.** For each API path, the same input is run twice against a stub engine: once answering as the
pinned OSRA model and once answering with rules. The verdicts may be identical, but `aiStatus` and the identity
must differ (`inferred` with the pinned identity, against `degraded` with reason `engine_rules`), even when
the final API output is the same. This is the check that today's content path would fail; Codex reproduced the
identical outputs across 16 offline inputs (#1963 7805851087). The controls use the production thresholds
from the release record, within the production inference timeout. Logs from the control carry only the route,
control id, outcome, tag and SHA, never the text.

### D6. Rollback and updates

- **Rollback** means redeploying the previous task definition, which pins the previously approved release
  record as one tuple, fetched from its immutable location. Engines and APIs roll back in the order D2 sets. If
  no approved OSRA release exists for a route, that route is not in the serving record, and the API keeps it on
  the rules floor, `degraded` and alarmed (D4). If a candidate fails readiness and no earlier task definition
  exists at all, readiness stays 503 and every route is degraded. It never falls back to an external model.
- Two rollback tests:
  - a bad candidate is rejected at readiness, and the previous approved release keeps serving;
  - with no previous approved release, readiness stays 503, the API answers `degraded` with the alarm active,
    and no external client is created.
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
- ADR-0006 storage, as it applies to each data type. The policy for social messages is that safe text is
  dropped and a flagged snippet is encrypted into the vault. Searches differ in current behaviour: both branches
  encrypt the query preview. An unflagged search is stored at `info` so the parent sees what was searched
  (`content.ts:309-317`, #1305 item 4), and a flagged search is stored at the verdict's severity
  (`content.ts:335-343`). This ADR changes neither.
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
  route is materially less protective, which is why it is counted, alarmed and kept out of quality claims. Site
  assessment has no floor at all while the model is lost.
- **A language without an approved model** is still scored, but degraded and unclaimed, until its model passes
  its gate (ADR-0042 D7).
- **More review per model update:** each new release record goes through verification, Bureau and security
  review and Karim's authorization.
- **Tests to add (implementation PRs, not this one):**
  - D1: Bedrock or provider client in production scope; hybrid language in production serving configuration;
    `hybrid_second_look` answer accepted in production.
  - D2: digest mismatch; missing manifest or tokenizer digest; mutable archive key; API and engine
    serving-config SHA mismatch; every API/engine pair that can coexist during first deployment, update B to C
    and rollback C to B raises no `identity_mismatch`; an unrelated SHA D is refused; a result is checked against
    the serving identity it carries, so a stale or different replica's readiness cannot vouch for it; the
    pre-deploy gate step refuses an engine C while an API accepting only {A, B} is still running. With a
    synthetic scheduler, starting at API {B, C} with only B running, an engine rollout to C and an operator API
    rollback to {A, B} are requested together in all six orderings of checks and starts. The serialized gate must
    admit no incompatible schedule, including when the first change is accepted but its first new task is still
    pending, and a snapshot-only gate must fail the test (#1965 7815849850).
  - D2a: `inferred`, `degraded` and `skipped` on both API paths, including "model said safe, keywords
    flagged" as `inferred` with `path: rules`; one test per skip reason (no consent, opt-out, quota refusal,
    feature off) asserting zero model invocations and zero fallback warnings; no status line contains text,
    contact or user ids.
  - D1: the deployed outbound allow-list for the API and the engine, read from the network configuration.
  - D3: missing pin; preload failure; failed control. Each must keep `/health/ready` at 503. An empty record
    keeps it at 503. A language absent from the record does not. After warm-up, one timeout leaves both
    `/health` and `/health/ready` at 200. Terminal loss of a route's model state, and the bounded run of failed
    background controls, each fail both endpoints. A stale-200 test passes startup, then forces each of those two
    states, and fails if `/health/ready` (the configured check) still answers 200. A multi-route control makes
    route A lose its model state (and, in a second run, exhaust its background controls), then lets route B
    complete a healthy inference and a healthy background control. Both endpoints must stay non-200, so a later
    healthy route can neither overwrite nor reset route A's failure (#1965 7808639134).
  - D4: engine `path: "rules"` and timeout each log the fallback warning and set `degraded: true`; a successful
    inference clears the flag.
  - D5: rules alone fail the model-dependent cases of every control set and pass the plain negative; the paired
    control gives different `aiStatus` on both API paths.
  - D6: both rollback tests.

## Acceptance matrix (for #1963)

Each cell is a check that the implementation PRs must show, with synthetic inputs only.

| #1963 criterion | Social scan (`/v1/social/scan`) | Content path (search, YouTube, site assessment) |
|---|---|---|
| 1. No external inference (D1) | No Bedrock or provider client; `hybrid_second_look` refused | Same |
| 2. Identity and intended service (D2) | `inferred` carries the pinned tag@sha; each result's serving-config SHA is in the API's accepted set | Same, through `analyzeContentCapture` |
| 3. Model-dependent control (D5) | Positive, model negative and plain negative per language; rules alone fail; paired control differs | Same per context (`search`, `web`) |
| 4. Startup vs runtime (D3, D4) | Readiness 503 on a missing pin or failed control, and on terminal loss or exhausted background controls (no stale 200); at runtime `degraded` with reason, warned, counted, cleared by the next inference; the local keyword verdict still applies | Same status and warning, which the content path lacks today; search and YouTube keep the local search check, while site assessment has no local verdict (D4 table) |
| 4. Opt-outs kept distinct (D2a) | `skipped` with its reason; not counted as degraded | Same, for consent, quota and feature-off cases |
| 5. Rollback (D6) | Bad candidate rejected, previous tuple keeps serving; with no previous approved release, the route stays degraded with no external call | Same |

## Evidence

- Owner decision: [#617 7804813201](https://github.com/handfulofluck-lab/osra/issues/617#issuecomment-7804813201).
- Source trace: [#1605 7805418936](https://github.com/handfulofluck-lab/osra/issues/1605#issuecomment-7805418936).
  Codex's offline controls: [#1793 7805604132](https://github.com/handfulofluck-lab/osra/issues/1793#issuecomment-7805604132).
- Repository at `e2b126fb70`: `services/api/src/routes/social.ts:90,188-189,401-404`;
  `services/api/src/routes/social.ts:54-56,164-176,380-394,434,452,556,566-571`;
  `services/api/src/lib/contentAnalysis.ts:51-72,124-155`;
  `services/api/src/routes/content.ts:295,309-317,335-343,446`; `services/api/src/lib/suggestiveSite.ts:102-126`;
  `services/ai-engine/model.py:154,218,227,247-285`; `services/ai-engine/app.py:11,33,35-37`;
  `services/ai-engine/own_model_service.py:55-62,566-569,620,663,758-761,805-806`;
  `services/ai-engine/staging_qa.py:91,217,306-313`; `scripts/check-production-taskdef.mjs:138`;
  `infra/terraform/env/loadtest.tf:59`; `infra/terraform/env/staging_model_archives.tf:20-21,68`;
  `infra/terraform/env/staging_qa_analyzer.tf:264`;
  `infra/terraform/base/production_guard.tf:15-18`.
- Reviews folded in: Antigravity's acceptance review ([#1963 7805764425](https://github.com/handfulofluck-lab/osra/issues/1963#issuecomment-7805764425))
  and Codex's content-path check ([#1963 7805851087](https://github.com/handfulofluck-lab/osra/issues/1963#issuecomment-7805851087)).
  Codex's design review on #1965 (7806084500, 7806589916, 7808413561, 7816498231) and Antigravity's check on #1965
  (7806131112, 7815728310), and Codex's schedule check (7815849850).
- Not verified: the live production task definition and services. Confirming them needs a separately authorized
  readback.
