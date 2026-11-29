**OSRA**

**FINAL IT IMPLEMENTATION AND REPOSITORY RELEASE LETTER**

**CLIENT LAUNCH APPROVED • FINAL TEXT • EVIDENCE HANDOVER MANDATORY**

| **STATUS** | **CONTROLLING INSTRUCTION** |
|---|---|
| Document | FINAL TEXT — 29 November 2026; implement through controlled release, with no silent change to customer meaning or OSRA-protective drafting |
| Client launch approval | APPROVED FOR IMMEDIATE CORE-APP IMPLEMENTATION AND PRODUCTION RELEASE PROCESSING; actual publication/deployment must be recorded only when completed through verified gates |
| Counsel review | CLIENT STATES COUNSEL HAS READ THE PACK; no counsel identity, US admission, written opinion or signature is supplied or assumed |
| Restricted US features | US Chat Check and US own-model AI learning remain OFF / NOT CLEARED; C22 remains OPEN / FAILED |
| Engineering evidence | MANDATORY — produce the exact-build technical evidence and share it with the OSRA Legal Review Team and responsible OSRA counsel before the related release or activation |

**To:** OSRA IT Team, Engineering, Mobile, Backend, AI/ML, DevOps, Security, QA, Product and Release Owners

**From:** Karim AbdelAziz, OSRA provider

**Date:** 29 November 2026

**Subject:** FINAL — immediate core-launch implementation, mandatory technical-evidence handover and repository finalization

Dear OSRA IT and Development Teams,

I approve the accompanying OSRA Final Production Implementation Pack for immediate core-app implementation and production release processing. I also record my statement that counsel has read the pack. This letter is the final implementation instruction. Treat every control in the pack as a release requirement, not as an optional design suggestion.

The launch approval does not authorize false evidence, a direct push to protected main, an unreviewed production deployment or activation of a restricted feature. Counsel having read the pack is not represented as a signed C22 opinion. US Chat Check and US own-model AI learning remain OFF until the exact signed C22 configuration/jurisdiction instrument and matching technical activation evidence exist.

**1. Final scope and controlling authority**

Implement the customer Terms, Privacy Policy, child/teen notice, two-stage approval flow, own-model AI controls, anonymization validation, retention schedule, vendor/security requirements, marketing controls and corporate-protection provisions in the accompanying final pack. Preserve maximum lawful OSRA protection, including the defense/indemnity structure, damages exclusions, aggregate monetary cap, claim limitation, Dubai/UAE governing law, DIAC individual arbitration and class/representative/jury waivers, always subject to non-waivable law.

The text is final. Engineering may map logical controls to actual code and configuration names, but may not silently alter a data purpose, consent default, notice, retention period, output field, provider route or legal meaning. Any material mismatch must be logged as a release blocker and returned through Product, Legal Review Team and client change control.

| **Release scope** | **Authorized position** |
|---|---|
| Core app and disclosed core service | Proceed immediately through implementation, evidence, independent QA, publication and verified repository/deployment gates. Do not claim the core app is live until the actual deployment record exists. |
| Restricted-feature code | May be implemented and deployed only behind restrictive server-side flags and negative tests. Code presence is not activation. |
| US Chat Check | Option C / OFF. No US content acquisition, server analysis, Alert Excerpt or participant processing under this launch approval. |
| US own-model AI learning | OFF. No US training intake, training copy, dataset, model run or checkpoint promotion; Approval 2 alone is insufficient. |
| Other regions | Enable only after the exact region/configuration has its documented legal, privacy, security and product release. No worldwide clearance is inferred. |

**2. Non-negotiable product and backend implementation**

**2.1 Approval 1 — required core acceptance**

Implement Schedule 3 Screen A verbatim as “Required Service and Safety Processing Acceptance”. It must use an unticked mandatory checkbox for the Terms of Use, Privacy Policy acknowledgment, adult/parental/device authority and disclosed core service and safety processing. The acceptance button is “Accept and continue”. Billing wording must be shown where applicable. Approval 1 excludes AI model learning and does not activate an optional or restricted feature.

**2.2 Approval 2 — separate optional AI model learning**

Implement Schedule 3 Screen B verbatim as a separate expanded screen titled “Optional Expanded AI Model Learning Consent — Approval 2”. Its checkbox or toggle is unticked and disabled by default. The exact consent button is “I consent to optional AI model learning”; the decline button is “Decline AI model learning”. Declining or withdrawing must not block unrelated core services or lawfully enabled safety features.

Never create or infer Approval 2 from Approval 1, payment, Chat Check activation, continued use, an app update, a device permission or a support request. Existing customers remain unset until they independently affirm Approval 2. An ordinary click does not replace COPPA verifiable parental consent or another enhanced requirement; pending or failed verification keeps training disabled.

**2.3 Backend consent lifecycle and fail-closed enforcement**

-   Store Approval 1 and Approval 2 as independent event types and consent IDs with exact notice versions/hashes, wording, language, timestamp, account, child, device/build, region, scope, verification method and subsequent lifecycle changes.

-   At every training intake and again before every run, verify active Approval 2 for the exact account, child, content category, purpose, build and region. Pending, declined, withdrawn, expired, mismatched or unverifiable status fails closed.

-   Do not create a pre-consent training archive or queue content for later consent. Withdrawal promptly stops new intake and training copies; existing raw intake, datasets and Model Assets follow the approved retention, deletion, privacy and model-risk schedule.

-   Server-side controls prevail over modified clients, old builds, direct API calls and manual flag requests. Disabling AI learning must not disable unrelated core features.

**2.4 Own-model AWS, anonymization and retention**

Use only OSRA-owned models in OSRA-controlled AWS accounts, storage, compute, networking, model registry and serving. AWS is third-party infrastructure acting under OSRA’s instructions; the accurate statement is no third-party AI model/API and no provider independent use, not ‘no third parties at all’. External AI APIs, third-party AI models and external labeling providers are prohibited for Chat Content and Training Content.

Implement automatic de-identification and anonymization validation before training. Detect and remove, replace, tokenize or generalize direct and contextual identifiers; apply cohort/rare-combination controls; test residual identifiers and linkability. Only batches passing the approved method and measured threshold may be called anonymized where required. Failed batches remain pseudonymized personal data, isolated and encrypted, and may be used only where the lawful release permits pseudonymized training; otherwise delete them.

Implement and monitor the approved schedules: raw training intake target maximum 24 hours after preprocessing and quality checks; pseudonymized training datasets target maximum 30 days after the approved run; validated anonymized datasets default 30-day target unless separately lawfully scheduled; encrypted backups 14-day expiry. Test memorization, regurgitation and membership inference; quarantine suspect checkpoints; apply output controls, retraining, unlearning or deletion where required.

**3. Mandatory technical evidence — produce it and share it**

IT and Engineering are expressly instructed to produce the following technical evidence and share the complete evidence bundle with the OSRA Legal Review Team and responsible OSRA counsel for release review. This is a binding handover requirement. Supply the raw artifacts and exact-build results; do not substitute a meeting, verbal assurance, screenshot without backend proof or statement that a control ‘should’ work.

Bind every artifact to the repository, branch, pull request, commit SHA, app/build/backend/model/infrastructure version, test environment and UTC execution time. Identify the owner, commands or test IDs, unedited results, failures and remediation, independent verifier and cleanup record. Any material change invalidates affected evidence and requires a targeted rerun.

**3.1 Confidential submission protocol**

-   Use synthetic or approved test data. Never place real family content, child identifiers, credentials, tokens, keys, private addresses, account secrets, unredacted IAM/network details or exploitable procedures in the public OSRA repository or pull request.

-   Submit sensitive evidence through OSRA’s approved confidential legal-release evidence channel, using handfulofluck-lab/osra-security where designated for security records. Give the Legal Review Team and responsible counsel the complete bundle or secure access. Public files may contain only redacted evidence IDs and non-sensitive references.

-   Record delivery, recipient access, review questions, responses, exceptions and the resulting CLEARED / RESTRICTED / OFF decision for each feature. Sharing evidence is mandatory, but submission alone does not mean acceptance or activation.

**3.2 Evidence required from release, mobile, product and backend teams**

| **ID** | **Owner** | **Evidence to produce and share** |
|---|---|---|
| E-01 | Release Engineering | Exact commit and verified PR; app/backend/model/infrastructure versions; build variants and artifact hashes; SBOM/dependency inventory; reproducible release manifest. |
| E-02 | Mobile + Backend | Timestamped per-app/OS acquisition traces; allowlist; acquisition timing; exclusions for drafts/passwords/payments/notifications/SMS/MMS/calls unless expressly released; 240-character excerpt test. |
| E-03 | Product + Mobile | Approval 1/2 screenshots and recordings; unticked defaults; exact text/links; consent/decline parity; English/Arabic and light/dark reviews; accessibility; child notice; withdrawal routes. |
| E-04 | Backend + QA | Independent consent ledger/schema; no-leakage tests; intake and pre-run checks; every invalid-state fail-closed result; storage proof that no pre-consent archive exists. |
| E-05 | Privacy Engineering | Enhanced-verification/COPPA method where applicable, direct notices, verification-event binding, transaction notices if used, failure and revocation behavior; no live credentials. |
| E-06 | Backend + Mobile | Age/adulthood/custody/region/travel/group-chat/participant tests; unknown or conflicting signals and birth-year/region manipulation fail closed. |
| E-07 | DevOps + Security | Redacted AWS architecture and tests: separate training environment, regions, private networking/endpoints, IAM/MFA, KMS duties, audit logs, default-deny egress and support access. |
| E-08 | AI/ML + Security | Source/dependency and runtime proof of no third-party AI/external labeling; endpoint inventory, DNS/TLS egress traces, deny tests, vendors and no-independent-use contractual controls. |
| E-09 | Privacy + AI/ML | Versioned anonymization method and measured results; identifier/cohort/free-text/linkability coverage; thresholds; batch decisions; failed-batch pseudonymization, isolation and deletion. |

**3.3 Evidence required from data, model, security, QA and legal release owners**

| **ID** | **Owner** | **Evidence to produce and share** |
|---|---|---|
| E-10 | Data + Security | Raw/dataset/backup deletion jobs and logs; 24-hour/30-day/14-day targets; replica/cache reconciliation; restore-and-redelete tests; legal-hold segregation. |
| E-11 | AI/ML + Security | Checkpoint registry/lineage; memorization, regurgitation, membership-inference, unauthorized-output and language/safety tests; quarantine, unlearning, retraining and deletion exercise. |
| E-12 | Backend + Security | Parent-output encryption and authorization, family isolation, no full transcript, content-free logs/analytics/crash reports, support-export limits and unauthorized-access tests. |
| E-13 | Backend + Privacy | Withdrawal stop-time and new-intake prevention; affected raw/dataset disposition; rights workflow and model-effect assessment without impossible-erasure claims. |
| E-14 | Safety + Security + SRE | Incident/kill-switch drill for missing consent, unexpected capture, external routing, deletion failure and model leakage; quarantine, preservation, escalation and NCMEC/legal-hold separation. |
| E-15 | Product + Marketing | Store Data Safety/privacy labels, Accessibility disclosure/video, permissions, website/screenshots/support/sales copy and translations matched to the released build. |
| E-16 | QA + Independent Verifiers | API, probe, end-to-end, platform, security and device outputs; planted-fault/negative tests; independent verification; device lease/cleanup where applicable; explicit NOT RUN rows. |
| E-17 | Release Engineering | Final branch/PR/commit, documentation/roadmap updates, text and DOCX hashes, non-sensitive manifest, reviewer signatures, merge verification and actual later tag/release reference. |
| E-18 | Responsible Counsel + Legal Owner | Signed C22 exact configuration/jurisdiction instrument incorporating the build/evidence; covered persons/regions/sources/output/retention; separate secondary-training result; activation notice and expiry. |

**3.4 Evidence acceptance and rejection**

The Legal Review Team will check legal/configuration consistency; Privacy will check scope, notices, lawful release and anonymization claims; Security and QA will independently test the controls. Engineering must answer every exception with evidence. The author’s own run is not independent verification where repository or release rules require another verifier.

Mark evidence INSUFFICIENT where it is detached from the release hash, relies on competitor behavior, omits negative tests, uses unapproved real family data, lacks required independent verification or conflicts with the actual system. Missing or insufficient evidence leaves the related implementation gate or feature OFF. Never record a pass to meet the launch date.

**4. QA, migration and production deployment**

**4.1 Required release tests**

-   Run the repository’s applicable API, adversarial probe, end-to-end, mobile, desktop, AI/ML, infrastructure and security suites. Add fail-first and planted-fault tests for every new gate. Record NOT RUN where a required environment or device was unavailable; never convert it into PASS.

-   Prove no training for absent, pending, declined, withdrawn, expired, wrong-account, wrong-child, wrong-category, wrong-purpose, wrong-build or wrong-region Approval 2. Prove no bypass through a modified client, direct API call, support request or database-only change.

-   Prove exclusion and incident handling for unexpected drafts, passwords, payments, notifications, out-of-scope apps and adults. Prove external AI/labeling, public storage, unapproved endpoints and unauthorized downloads fail.

-   Prove withdrawal during preprocessing and during a queued run, deletion failure, backup restoration, failed model-risk promotion and kill-switch activation all reach the required safe state.

-   Complete UI/UX and Arabic reviews for every affected screen in light/dark and English/Arabic. Complete independent security review for consent, children’s data, infrastructure and other high-risk changes under the repository’s risk-tier rules.

**4.2 Existing customers**

Preserve prior documents and lifecycle records. Present any required revised Approval 1 without expanding it into AI learning. Leave Approval 2 unset until the parent separately reviews the expanded notice and affirmatively consents. Do not create a historical training archive while awaiting consent, and do not use pre-consent content unless a separate lawful release expressly authorizes it.

**4.3 Deployment order**

1.  Freeze the release candidate, final text, dependencies, models, configuration and restrictive flags; create E-01 and the manifest.

2.  Produce E-02 through E-17 as applicable, complete environment/device cleanup, and submit the evidence bundle to the Legal Review Team and responsible counsel.

3.  Publish verified Terms, Privacy Policy, notices and store disclosures together with actual effective dates; preserve prior versions and verify that production serves the same wording.

4.  Deploy only the independently verified core release using the approved repository process, observability and rollback plan. Record the actual deployment result and commit; do not equate a prepared release with a completed launch.

5.  Activate a restricted feature only after E-18 and every feature-specific gate, through a written notice identifying exact accounts, builds, sources, regions, purposes, owners, activation time and expiry.

**4.4 Rollback and kill switches**

Suspend the affected acquisition, cloud path, training intake/run, checkpoint or parent output immediately upon unexpected capture; invalid consent; participant/region conflict; external AI/labeling; provider independent use; unauthorized access; content in logs; deletion failure; material model leakage; custody dispute; legal change; opinion expiry; material complaint; regulator/store inquiry; or production/evidence mismatch.

Stop new processing first; revoke access and egress; quarantine affected data/checkpoints; preserve minimum incident evidence; assess deletion and notification duties; and restore only a known-good verified build/configuration. Reactivation requires documented legal, privacy, security and engineering clearance against a new release record, not merely a technical repair.

**5. Repository finalization — save the FINAL version**

The confirmed repository is handfulofluck-lab/osra and the final-text branch is kimi/final-production-legal-pack-20261129. Save the final editable documents and non-sensitive manifest under docs/legal/final/. Do not push directly to protected main. Complete a pull request and independent non-author review before any merge, and record only the actual PR, commit, merge and release references created.

| **Final repository file** | **Instruction** |
|---|---|
| docs/legal/final/OSRA-FINAL-PRODUCTION-IMPLEMENTATION-PACK.md | Complete final pack, including Terms, Privacy Policy and Schedules 1–15; generated from the validated Word pack and checked for substantive text loss. |
| docs/legal/final/OSRA-IT-IMPLEMENTATION-AND-REPOSITORY-RELEASE-LETTER.md | This FINAL letter, including the mandatory evidence handover to the Legal Review Team and responsible counsel. |
| docs/legal/final/TECHNICAL-EVIDENCE-MANIFEST.md | E-01 through E-18 owners, artifacts, initial NOT SUPPLIED / OFF statuses and confidential channel rules; no secrets or family data. |
| docs/legal/final/RELEASE-MANIFEST.json | Final version/date, repository base, final-text and Word SHA-256 hashes, feature statuses, approval requirements, evidence index and verification state. |
| docs/README.md and docs/ROADMAP.md | Index and roadmap row linking the final text and recording that implementation evidence and restricted-feature clearance remain separate. |

The repository Markdown and manifest are the reviewable source of truth for committed final text. The Word files are distribution copies. Do not upload DOCX through a text-only mechanism, commit built application binaries, or place confidential evidence in this public documentation commit. A later amendment requires a new version and preserves this record as history.

**5.1 Pull-request and verification record**

-   Restate the client’s final-text and core-launch instruction, cite roadmap item 5.14, list every changed file and identify what was not changed or verified.

-   Run the documentation/link and manifest checks that apply. Paste raw results. Software/device suites that were not applicable to a Markdown-only commit must be marked NOT RUN — NO CODE CHANGE, not passed.

-   A non-author must review the complete diff, links, hashes, status statements and evidence requirements. Do not self-certify, fabricate a Verified-sha signature or claim main-branch inclusion before the actual verified merge.

-   After any verified merge, update the release record with the actual merge commit and any tag or release actually created. Absence of a release tool is not evidence that a release exists.

**6. Final release-owner instruction**

Treat this letter and the accompanying pack as FINAL. Implement them now through the controlled core-release process. Produce and share the technical evidence as directed; preserve two independent parent approvals, no third-party AI, automatic anonymization validation, verified deletion, model-risk controls, no advertising/sale and maximum lawful OSRA protection. Keep every restricted US feature OFF unless and until its independent legal and technical activation record is complete.

No further legal drafting is requested from Engineering. The required next deliverable is the verified implementation and exact-build evidence bundle, followed by the repository/release record showing what was actually published, deployed or activated.

Approved and issued as FINAL TEXT,

Karim AbdelAziz

OSRA provider

P.O. Box 27242, Arjan, Dubai, United Arab Emirates

support@osratech.com

**Annex A — Two-approval acceptance summary**

| **Element** | **Approval 1 — required** | **Approval 2 — optional AI learning** |
|---|---|---|
| Title | Required Service and Safety Processing Acceptance | Optional Expanded AI Model Learning Consent — Approval 2 |
| Default | Unticked; required before account/service use | Unticked and disabled; never preselected or bundled |
| Scope | Terms, Privacy acknowledgment, authority, billing and core service/safety processing | Disclosed Training Content and own-model training, fine-tuning, evaluation, testing and benchmarking in OSRA-controlled AWS |
| Primary button | Accept and continue | I consent to optional AI model learning |
| Refusal effect | Do not use the Service | Decline AI model learning; unrelated core services remain available |
| Enhanced gate | Feature-specific notices/permissions and COPPA method where applicable | Separate enhanced consent and participant/regional/special-category authorization where required; click alone may be insufficient |
| Backend rule | Never usable as an AI-training flag | Verify at intake and before every run; every invalid state fails closed |
| Withdrawal | Accurately disclosed account/feature consequences | Stops new intake/copies; existing data/models follow retention, deletion, privacy and model-risk controls |

This annex is a summary only. Schedule 3 of the accompanying final pack contains the complete verbatim screen notices, checkbox wording, enhanced-verification requirements and consent-record schema.
