# Runbook: WhatsApp authentication template (`osra_verification_code`)

**When to use it:** after Karim links OSRA's WhatsApp Business Account (WABA) in AWS End User
Messaging Social, before enabling `WHATSAPP_PROVIDER=aws` on staging or production, or when adding
or updating a locale of the OTP template (#1689, #1645).
**Owner:** operations / rollout thread (Claude, with Kimi as fallback per AGENTS.md §6.6). Linking
the WABA in Meta's embedded sign-up is **Karim only**.
**Goal:** submit `osra_verification_code` in `en` first (and all seven launch locales `en`, `ar`,
`fr`, `id`, `ms`, `tr`, `ur`), verify Meta `APPROVED` status, and confirm exact contract alignment
with `services/api/src/lib/otp/index.ts`.

## Template files in this repository

All seven ready-to-submit Meta `AUTHENTICATION` template definitions live under
`infra/whatsapp/templates/`:

| Locale | File | `language` | `COPY_CODE` button `text` (max 25 chars) |
|---|---|---|---|
| English | `infra/whatsapp/templates/osra_verification_code.en.json` | `en` | `Copy code` |
| Arabic | `infra/whatsapp/templates/osra_verification_code.ar.json` | `ar` | `نسخ الرمز` |
| French | `infra/whatsapp/templates/osra_verification_code.fr.json` | `fr` | `Copier le code` |
| Indonesian | `infra/whatsapp/templates/osra_verification_code.id.json` | `id` | `Salin kode` |
| Malay | `infra/whatsapp/templates/osra_verification_code.ms.json` | `ms` | `Salin kod` |
| Turkish | `infra/whatsapp/templates/osra_verification_code.tr.json` | `tr` | `Kodu kopyala` |
| Urdu | `infra/whatsapp/templates/osra_verification_code.ur.json` | `ur` | `کوڈ کاپی کریں` |

Each `COPY_CODE` button label is copied verbatim from the shipped `copyCode` key in
`apps/parent-app/lib/l10n/app_<lang>.arb` and is pinned by
`services/api/test/whatsapp-auth-template-1689.test.ts`.

## Region and prerequisite

AWS End User Messaging Social (`socialmessaging`) is available in `eu-central-1` (Frankfurt) and
`me-central-1` (UAE). Per the `#1689` region decision (`22:25 UAE, 11 Dec`), OSRA links its WABA
in **Frankfurt (`eu-central-1`)** — where the SMS side already lives and where production runs. Even
though the staging API runs in Stockholm (`eu-north-1`), `resolveAwsWhatsAppRegion()` in
`services/api/src/lib/otp/index.ts` reads `AWS_WHATSAPP_REGION` before `AWS_SMS_REGION` and
`AWS_REGION`, so staging sets `AWS_WHATSAPP_REGION=eu-central-1` and calls the Frankfurt WABA
cross-region.

Run every command below in **`eu-central-1`** (never `eu-north-1`), because a linked WABA belongs to
a single AWS Region.

Prerequisite: AWS CLI v2 with `social-messaging:ListLinkedWhatsAppBusinessAccounts`,
`social-messaging:GetLinkedWhatsAppBusinessAccount`,
`social-messaging:CreateWhatsAppMessageTemplate`, `social-messaging:ListWhatsAppMessageTemplates`,
and `social-messaging:GetWhatsAppMessageTemplate` permissions in the target account.

## Steps

### 1. Find the linked AWS WABA ID and phone-number record

```bash
AWS_REGION=eu-central-1

aws socialmessaging list-linked-whatsapp-business-accounts \
  --region "$AWS_REGION"
```

From the response, take **`linkedAccounts[].id`** (format `waba-...`) as `WABA_ID` — do **not** use
`linkedAccounts[].wabaId`, which is Meta's numeric WABA ID and fails AWS CLI `--id` calls. Because
`list-linked-whatsapp-business-accounts` does not return phone numbers, fetch the account details:

```bash
WABA_ID="<linkedAccounts[].id-from-above>"

aws socialmessaging get-linked-whatsapp-business-account \
  --region "$AWS_REGION" \
  --id "$WABA_ID"
```

From `account.phoneNumbers[]`, record:
- `account.phoneNumbers[].phoneNumberId` (format `phone-number-id-...`) for the ECS task definition
  setting `WHATSAPP_ORIGINATION_PHONE_NUMBER_ID`.
- `account.phoneNumbers[].arn` (format `arn:aws:social-messaging:eu-central-1:<account>:phone-number-id/<id>`)
  to compare verbatim against the planned IAM policy `Resource` in `#1693`.

Never commit any WABA ID, phone number ID, ARN, or real phone number to git.

### 2. Submit the English template first (unblocks tonight's real send)

`--template-definition` is a binary blob parameter in AWS CLI v2. Pass `fileb://` so AWS CLI reads
the raw UTF-8 JSON bytes without requiring `--cli-binary-format` (an equivalent form is
`--cli-binary-format raw-in-base64-out --template-definition file://...`):

```bash
WABA_ID="<waba-id-from-step-1>"
AWS_REGION=eu-central-1

aws socialmessaging create-whatsapp-message-template \
  --region "$AWS_REGION" \
  --id "$WABA_ID" \
  --template-definition fileb://infra/whatsapp/templates/osra_verification_code.en.json
```

Expected response: JSON containing `metaTemplateId`, `templateStatus` (`PENDING` or `APPROVED`),
and `category` (`AUTHENTICATION`).

### 3. Submit the remaining six launch locales

**Bash:**

```bash
for lang in ar fr id ms tr ur; do
  aws socialmessaging create-whatsapp-message-template \
    --region "$AWS_REGION" \
    --id "$WABA_ID" \
    --template-definition "fileb://infra/whatsapp/templates/osra_verification_code.${lang}.json"
done
```

**PowerShell:**

```powershell
$WABA_ID = "<waba-id-from-step-1>"
$AWS_REGION = "eu-central-1"

foreach ($lang in @("ar", "fr", "id", "ms", "tr", "ur")) {
  aws socialmessaging create-whatsapp-message-template `
    --region $AWS_REGION `
    --id $WABA_ID `
    --template-definition "fileb://infra/whatsapp/templates/osra_verification_code.$lang.json"
}
```

### 4. Wait for Meta approval (`APPROVED`)

List all submitted language variants of `osra_verification_code`:

```bash
aws socialmessaging list-whatsapp-message-templates \
  --region "$AWS_REGION" \
  --id "$WABA_ID"
```

Inspect a single language variant (or pass `--meta-template-id <id>` from step 2):

```bash
aws socialmessaging get-whatsapp-message-template \
  --region "$AWS_REGION" \
  --id "$WABA_ID" \
  --template-name osra_verification_code \
  --template-language-code en
```

Authentication templates typically clear Meta's automated review in seconds to a few minutes. Do not
switch `WHATSAPP_PROVIDER=aws` until `en` shows `APPROVED`.

### 5. Delete and recreate if a locale needs a change

Meta restricts editing approved authentication templates, and deleting an active template interrupts
OTP delivery for any parent using that locale until a replacement reaches `APPROVED`. Before
removing an active locale:

- For a non-fallback locale (`ar`, `fr`, `id`, `ms`, `tr`, `ur`): remove it from
  `WHATSAPP_TEMPLATE_LANGS` first (so parents fall back cleanly to `en`), delete and recreate it,
  and re-add it only after `get-whatsapp-message-template` shows `APPROVED`.
- For the fallback locale (`en`): because `WHATSAPP_TEMPLATE_NAME` is shared across `en` and every
  locale in `WHATSAPP_TEMPLATE_LANGS` (`#1692`), before switching `WHATSAPP_TEMPLATE_NAME` to a
  versioned replacement name, confirm `APPROVED` under that new name for **every** language that
  remains in `WHATSAPP_TEMPLATE_LANGS` (or temporarily reduce `WHATSAPP_TEMPLATE_LANGS` to the
  locales already `APPROVED` under the new name, including `en`, so live non-English sends do not
  hit an unapproved variant). Delete the old `en` template only after the rollout is live on the
  new name.

To remove a single language variant by `--meta-template-id` (keep `--no-delete-all-languages` so
other locales remain live) and re-run step 2/3 for that file:

```bash
aws socialmessaging delete-whatsapp-message-template \
  --region "$AWS_REGION" \
  --id "$WABA_ID" \
  --template-name osra_verification_code \
  --meta-template-id "<meta-template-id>" \
  --no-delete-all-languages
```

## Contract with `buildWhatsAppAuthTemplatePayload`

The API builds outbound WhatsApp OTP payloads in `buildWhatsAppAuthTemplatePayload`
(`services/api/src/lib/otp/index.ts`). Every field in `infra/whatsapp/templates/osra_verification_code.*.json`
is pinned against that function by `services/api/test/whatsapp-auth-template-1689.test.ts`:

| API runtime field (`buildWhatsAppAuthTemplatePayload`) | Template definition field | Invariant |
|---|---|---|
| `template.name` (`DEFAULT_WHATSAPP_TEMPLATE_NAME = "osra_verification_code"`) | `name: "osra_verification_code"` | Exact lowercase match; validated by `normalizeWhatsAppTemplateName`. |
| `template.language.code` (`DEFAULT_WHATSAPP_TEMPLATE_LANG = "en"`, later parent locale) | `language: "<en\|ar\|fr\|id\|ms\|tr\|ur>"` | **Strict exact match.** Registering `en_US` while the API sends `en` fails with Meta error `132001` (template not found). |
| `template.components[0]`: `{ type: "body", parameters: [{ type: "text", text: code }] }` | `components[0]`: `{ type: "BODY", add_security_recommendation: true }` | Meta's fixed `AUTHENTICATION` body expects **1** text parameter (`{{1}}`, the 6-digit OTP). |
| `template.components[1]`: `{ type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: code }] }` | `components[2]`: `{ type: "BUTTONS", buttons: [{ type: "OTP", otp_type: "COPY_CODE", text: "..." }] }` | Meta's Cloud API addresses a `COPY_CODE` OTP button at send time as `sub_type: "url"`, `index: "0"` with **1** text parameter (the 6-digit OTP). |
| `LOGIN_CHALLENGE_TTL_MS` (5 min) / `LINK_CHALLENGE_TTL_MS` (10 min) in `services/api/src/lib/phoneMfa.ts` | `components[1]`: `{ type: "FOOTER", code_expiration_minutes: 5 }` | Both login 2FA (5 min) and phone link/change (10 min) share one template. Setting `5` matches the stricter server TTL so a parent is never told a login code lasts longer than the server accepts. |

## What Language Bureaus can and cannot change

Meta enforces a locked layout for `category: "AUTHENTICATION"` templates to prevent phishing and
keep authentication pricing eligibility.

| Element | Editable by OSRA / Bureaus? | Details |
|---|---|---|
| Main body sentence (`{{1}} is your verification code.`) | **No (Meta-locked)** | Hard-coded and translated by Meta per locale. Supplying custom `BODY.text`, links, media, or emojis causes Meta to reject the submission. |
| Security recommendation text (`For your security, do not share this code.`) | **Toggle only** (`add_security_recommendation: true \| false`) | Wording is fixed by Meta per locale. OSRA keeps `true`. |
| Footer expiry sentence (`This code expires in 5 minutes.`) | **Number / presence only** (`code_expiration_minutes`: integer `1`–`90`, or omit `FOOTER`) | Wording is fixed by Meta per locale. Must stay `<= 5` (`LOGIN_CHALLENGE_TTL_MS / 60_000`) while one template serves both login and phone link/change. |
| `COPY_CODE` button label (`buttons[0].text`) | **Yes (max 25 chars, or omit for Meta default)** | Bureaus may adjust `buttons[0].text` within 25 characters (or omit `text` to fall back to Meta's built-in localized label). Currently matches `copyCode` in `apps/parent-app/lib/l10n/app_<lang>.arb`. |

## Staging rollout settings checklist (#1689 rule D)

Once `osra_verification_code` (`en`) is `APPROVED` and the task role Terraform PR is applied, the
staging ECS task definition uses these variables (exact names from `services/api/src/lib/otp/index.ts`):

| Env var | Staging value (real WhatsApp) | Notes |
|---|---|---|
| `OTP_CHANNEL` | `whatsapp` | Keeps SOS on `getSmsSender()`; routes parent phone OTP to WhatsApp. |
| `WHATSAPP_PROVIDER` | `aws` | Replaces `mock` after template approval and IAM apply. |
| `AWS_WHATSAPP_REGION` | `eu-central-1` | Region where OSRA's WABA is linked (Frankfurt; overrides staging's `AWS_REGION=eu-north-1`). |
| `WHATSAPP_ORIGINATION_PHONE_NUMBER_ID` | `<phone-number-id-from-step-1>` | Supplied via ECS task definition / Secrets/SSM variable; never committed. |
| `WHATSAPP_TEMPLATE_NAME` | `osra_verification_code` | Optional (matches default `DEFAULT_WHATSAPP_TEMPLATE_NAME`). |
| `WHATSAPP_TEMPLATE_LANG` | `en` | Optional (matches default `DEFAULT_WHATSAPP_TEMPLATE_LANG`); fallback language when per-parent locale is not listed in `WHATSAPP_TEMPLATE_LANGS`. |
| `WHATSAPP_TEMPLATE_LANGS` | _(unset until `#1692` merges and additional locales are `APPROVED`)_ | Per-parent locale allowlist added by `#1692` (e.g. `en,ar,fr,id,ms,tr,ur`); list a language only after Meta shows it `APPROVED` for the linked number. |
| `WHATSAPP_META_API_VERSION` | `v25.0` | **Set explicitly** (Meta Graph API `v20.0` is retired; matches `#1693` staging Terraform pin so sends do not depend on AWS fallback/upgrade behavior). |

## Related

- Runtime payload builder & AWS sender: `services/api/src/lib/otp/index.ts`
- OTP TTLs (`LOGIN_CHALLENGE_TTL_MS`, `LINK_CHALLENGE_TTL_MS`): `services/api/src/lib/phoneMfa.ts`
- Template-contract unit test: `services/api/test/whatsapp-auth-template-1689.test.ts`
- Issue tracker: `#1689` (real WhatsApp rollout), `#1645` (WhatsApp OTP provider seam)
