# OSRA FINAL technical-evidence manifest

**Version:** FINAL-2026-11-29  
**Authority:** [OSRA Final Production Implementation Pack](OSRA-FINAL-PRODUCTION-IMPLEMENTATION-PACK.md), Schedules 12–15, and [FINAL IT Implementation and Repository Release Letter](OSRA-IT-IMPLEMENTATION-AND-REPOSITORY-RELEASE-LETTER.md), §3  
**Repository:** `handfulofluck-lab/osra`  
**Final-text branch:** `kimi/final-production-legal-pack-20261129`

## 1. Binding instruction

IT, Engineering, Mobile, Backend, AI/ML, DevOps, Security, Privacy, QA, Product and Release Owners must **produce the exact-build technical evidence below and share the complete evidence bundle with the OSRA Legal Review Team and responsible OSRA counsel for release review**. This is a binding handover requirement, not a request for further legal drafting.

Supply raw artifacts and exact-build results. Do not substitute a meeting, verbal assurance, screenshot without backend proof or a statement that a control “should” work. Bind every artifact to the repository, branch, pull request, commit SHA, app/build/backend/model/infrastructure version, test environment and UTC execution time. Identify the owner, commands or test IDs, unedited results, failures and remediation, independent verifier and cleanup record. A material change invalidates affected evidence and requires a targeted rerun.

The client’s immediate-launch approval authorizes core-app implementation and production release processing through the verified gates. It does not authorize false evidence, a direct push to protected `main`, an unreviewed production deployment or restricted-feature activation. US Chat Check and US own-model AI learning remain **OFF / NOT CLEARED** unless and until E-18 and every feature-specific gate are complete.

## 2. Confidential submission protocol

- Use synthetic or approved test data only. Never place real family content, child identifiers, credentials, tokens, keys, private addresses, account secrets, unredacted IAM/network details or exploitable procedures in the public OSRA repository or pull request.
- Submit sensitive evidence through OSRA’s approved confidential legal-release evidence channel, using `handfulofluck-lab/osra-security` where designated for security records. Give the Legal Review Team and responsible counsel the complete bundle or secure access.
- Public files may contain only redacted evidence IDs and non-sensitive references. This public manifest is an index and status record, not the evidence bundle itself.
- Record delivery, recipient access, review questions, responses, exceptions and the resulting `CLEARED`, `RESTRICTED` or `OFF` decision for each feature. Submission is mandatory; submission alone is not acceptance or activation.

## 3. Evidence register — initial release state

Every row starts **NOT SUPPLIED — GATE OPEN**. No row below is a representation that the evidence exists, has been reviewed or has passed. Replace the initial state only through the controlled release record, with a confidential evidence reference, exact commit/build binding, independent verification where required and an explicit feature decision.

| ID | Accountable owner | Required evidence to produce and share | Initial public status |
|---|---|---|---|
| E-01 | Release Engineering | Exact commit and verified PR; app/backend/model/infrastructure versions; build variants and artifact hashes; SBOM/dependency inventory; reproducible release manifest. | NOT SUPPLIED — GATE OPEN |
| E-02 | Mobile + Backend | Timestamped per-app/OS acquisition traces; allowlist; acquisition timing; exclusions for drafts/passwords/payments/notifications/SMS/MMS/calls unless expressly released; 240-character excerpt test. | NOT SUPPLIED — GATE OPEN |
| E-03 | Product + Mobile | Approval 1/2 screenshots and recordings; unticked defaults; exact text/links; consent/decline parity; English/Arabic and light/dark reviews; accessibility; child notice; withdrawal routes. | NOT SUPPLIED — GATE OPEN |
| E-04 | Backend + QA | Independent consent ledger/schema; no-leakage tests; intake and pre-run checks; every invalid-state fail-closed result; storage proof that no pre-consent archive exists. | NOT SUPPLIED — GATE OPEN |
| E-05 | Privacy Engineering | Enhanced-verification/COPPA method where applicable, direct notices, verification-event binding, transaction notices if used, failure and revocation behavior; no live credentials. | NOT SUPPLIED — GATE OPEN |
| E-06 | Backend + Mobile | Age/adulthood/custody/region/travel/group-chat/participant tests; unknown or conflicting signals and birth-year/region manipulation fail closed. | NOT SUPPLIED — GATE OPEN |
| E-07 | DevOps + Security | Redacted AWS architecture and tests: separate training environment, regions, private networking/endpoints, IAM/MFA, KMS duties, audit logs, default-deny egress and support access. | NOT SUPPLIED — GATE OPEN |
| E-08 | AI/ML + Security | Source/dependency and runtime proof of no third-party AI/external labeling; endpoint inventory, DNS/TLS egress traces, deny tests, vendors and no-independent-use contractual controls. | NOT SUPPLIED — GATE OPEN |
| E-09 | Privacy + AI/ML | Versioned anonymization method and measured results; identifier/cohort/free-text/linkability coverage; thresholds; batch decisions; failed-batch pseudonymization, isolation and deletion. | NOT SUPPLIED — GATE OPEN |
| E-10 | Data + Security | Raw/dataset/backup deletion jobs and logs; 24-hour/30-day/14-day targets; replica/cache reconciliation; restore-and-redelete tests; legal-hold segregation. | NOT SUPPLIED — GATE OPEN |
| E-11 | AI/ML + Security | Checkpoint registry/lineage; memorization, regurgitation, membership-inference, unauthorized-output and language/safety tests; quarantine, unlearning, retraining and deletion exercise. | NOT SUPPLIED — GATE OPEN |
| E-12 | Backend + Security | Parent-output encryption and authorization, family isolation, no full transcript, content-free logs/analytics/crash reports, support-export limits and unauthorized-access tests. | NOT SUPPLIED — GATE OPEN |
| E-13 | Backend + Privacy | Withdrawal stop-time and new-intake prevention; affected raw/dataset disposition; rights workflow and model-effect assessment without impossible-erasure claims. | NOT SUPPLIED — GATE OPEN |
| E-14 | Safety + Security + SRE | Incident/kill-switch drill for missing consent, unexpected capture, external routing, deletion failure and model leakage; quarantine, preservation, escalation and NCMEC/legal-hold separation. | NOT SUPPLIED — GATE OPEN |
| E-15 | Product + Marketing | Store Data Safety/privacy labels, Accessibility disclosure/video, permissions, website/screenshots/support/sales copy and translations matched to the released build. | NOT SUPPLIED — GATE OPEN |
| E-16 | QA + Independent Verifiers | API, probe, end-to-end, platform, security and device outputs; planted-fault/negative tests; independent verification; device lease/cleanup where applicable; explicit `NOT RUN` rows. | NOT SUPPLIED — GATE OPEN |
| E-17 | Release Engineering | Final branch/PR/commit, documentation/roadmap updates, text and DOCX hashes, non-sensitive manifest, reviewer signatures, merge verification and actual later tag/release reference. | NOT SUPPLIED — GATE OPEN |
| E-18 | Responsible Counsel + Legal Owner | Signed C22 exact configuration/jurisdiction instrument incorporating the build/evidence; covered persons/regions/sources/output/retention; separate secondary-training result; activation notice and expiry. | NOT SUPPLIED — C22 OPEN / FAILED; US RESTRICTED FEATURES OFF |

## 4. Non-negotiable acceptance controls

### Two independent parent approvals

- **Approval 1 — Required Service and Safety Processing Acceptance:** mandatory for the disclosed core service; unticked before acceptance; excludes AI model learning and does not activate an optional or restricted feature.
- **Approval 2 — Optional Expanded AI Model Learning Consent:** separate, expanded, optional, unticked and disabled by default. Exact consent button: **“I consent to optional AI model learning”**. Exact decline button: **“Decline AI model learning”**.
- Never infer Approval 2 from Approval 1, payment, Chat Check activation, continued use, an app update, a device permission or a support request. Existing customers remain unset until they independently affirm Approval 2.
- Verify active Approval 2 for the exact account, child, content category, purpose, build and region at intake and again before every run. Pending, declined, withdrawn, expired, mismatched or unverifiable status fails closed. No pre-consent training archive is permitted.
- Declining or withdrawing Approval 2 must not block unrelated core services. An ordinary click does not replace COPPA verifiable parental consent or another enhanced legal requirement.

### Own-model, anonymization and retention controls

Use only OSRA-owned models in OSRA-controlled AWS accounts, storage, compute, networking, model registry and serving. AWS is third-party infrastructure acting under OSRA’s instructions; the controlling statement is **no third-party AI model/API and no provider independent use**, not “no third parties at all.” External AI APIs, third-party AI models and external labeling providers are prohibited for Chat Content and Training Content.

Apply automatic de-identification and anonymization validation before training. Only batches passing the approved method and measured threshold may be called anonymized where required. Failed batches remain pseudonymized personal data, isolated and encrypted, and may be used only where the lawful release permits pseudonymized training; otherwise delete them.

Verify the approved targets: raw training intake maximum 24 hours after preprocessing and quality checks; pseudonymized training datasets maximum 30 days after the approved run; validated anonymized datasets default 30-day target unless separately lawfully scheduled; encrypted backups 14-day expiry. Test memorization, regurgitation and membership inference; quarantine suspect checkpoints; apply output controls, retraining, unlearning or deletion where required.

## 5. Review, rejection and release decision

The Legal Review Team checks legal/configuration consistency; Privacy checks scope, notices, lawful release and anonymization claims; Security and QA independently test the controls. Engineering must answer every exception with evidence. The author’s own run is not independent verification where repository or release rules require another verifier.

Mark evidence **INSUFFICIENT** where it is detached from the release hash, relies on competitor behavior, omits negative tests, uses unapproved real family data, lacks required independent verification or conflicts with the actual system. Missing or insufficient evidence leaves the related implementation gate or feature OFF. Never record a pass to meet the launch date.

For each feature, the release owner must record one outcome only: `CLEARED` for a precisely bounded scope, `RESTRICTED` with enforceable conditions, or `OFF / NOT CLEARED`. No outcome may exceed the signed legal instrument or tested configuration.

## 6. Confidential handover record — operational fields

The fields below are operational release records, not unfinished legal drafting. Populate them only from actual delivery and review events; do not invent dates, recipients, signatures, locations or decisions.

| Field | Current controlled value |
|---|---|
| Exact release commit/build | NOT SUPPLIED |
| Confidential bundle reference | NOT SUPPLIED |
| Delivered by / UTC delivery time | NOT SUPPLIED |
| Legal Review Team access confirmed | NO |
| Responsible counsel access confirmed | NO |
| Independent QA/security verifier | NOT SUPPLIED |
| Exceptions and remediation record | NOT SUPPLIED |
| Core-release decision | PENDING APPLICABLE EVIDENCE AND VERIFIED RELEASE GATES |
| US Chat Check decision | OFF / NOT CLEARED |
| US own-model AI learning decision | OFF / NOT CLEARED |
| C22 / E-18 instrument | NOT SUPPLIED — OPEN / FAILED |
| Activation notice and expiry | NONE — NO RESTRICTED FEATURE ACTIVATION AUTHORIZED |

**FINAL TEXT — 29 November 2026.** Final text is not proof that an unseen production control exists, that counsel signed C22, that evidence was accepted, that deployment occurred or that a restricted feature may be enabled.
