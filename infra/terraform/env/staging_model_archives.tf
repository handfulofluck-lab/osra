# Retain the artifacts between windows; only the task-role read follows the arm switch.
variable "staging_qa_model_archives" {
  type = object({
    v9_sha256   = optional(string)
    v9b_sha256  = string
    v11_sha256  = optional(string)
    v11b_sha256 = optional(string)
    allow_read  = optional(bool, false)
    # Receipt pins checked by the in-process scorer before every own-model call:
    # SHA-256 of each archive's model.safetensors and of the serving thresholds file.
    v9_model_sha256   = optional(string)
    v9b_model_sha256  = optional(string)
    v11_model_sha256  = optional(string)
    v11b_model_sha256 = optional(string)
    thresholds_sha256 = optional(string)
    # Optional opt-in serving config filename (under services/ai-engine) + canonical LF SHA-256.
    serving_config_path   = optional(string)
    serving_config_sha256 = optional(string)
    # Optional object key per serving slot, when a slot serves a checkpoint stored under another name
    # (9 Dec 2026: the v11b slot serves own-model/r14b.tar.gz for en/id/tr/ur). Unset slots keep
    # own-model/<slot>.tar.gz. The IAM read policy and the S3 key env both follow this map.
    s3_keys = optional(map(string), {})
    # Further archives the task role may read, each one full key. They change the read policy only:
    # no slot, no environment value, no preload. A task definition registered by hand can then be
    # tried and taken back while the files of the slots stay readable.
    extra_read_keys = optional(list(string), [])
  })
  default     = null
  description = "Optional digest-pinned staging checkpoints. Provision storage before the upload, then enable reads for an approved analyzer window."

  validation {
    condition = var.staging_qa_model_archives == null ? true : (
      var.environment == "staging" && var.region == "eu-north-1" && var.assume_role_arn == "" &&
      length(var.allowed_account_ids) == 1 &&
      var.staging_qa_model_archives.v9b_sha256 != null &&
      alltrue([for digest in [
        var.staging_qa_model_archives.v9_sha256,
        var.staging_qa_model_archives.v9b_sha256,
        var.staging_qa_model_archives.v11_sha256,
        var.staging_qa_model_archives.v11b_sha256,
      ] : can(regex("^[a-f0-9]{64}$", digest)) if digest != null]) &&
      length(distinct([for digest in [
        var.staging_qa_model_archives.v9_sha256,
        var.staging_qa_model_archives.v9b_sha256,
        var.staging_qa_model_archives.v11_sha256,
        var.staging_qa_model_archives.v11b_sha256,
        ] : digest if digest != null])) == length([for digest in [
        var.staging_qa_model_archives.v9_sha256,
        var.staging_qa_model_archives.v9b_sha256,
        var.staging_qa_model_archives.v11_sha256,
        var.staging_qa_model_archives.v11b_sha256,
      ] : digest if digest != null]) &&
      alltrue([for digest in [
        var.staging_qa_model_archives.v9_model_sha256,
        var.staging_qa_model_archives.v9b_model_sha256,
        var.staging_qa_model_archives.v11_model_sha256,
        var.staging_qa_model_archives.v11b_model_sha256,
        var.staging_qa_model_archives.thresholds_sha256,
        var.staging_qa_model_archives.serving_config_sha256,
      ] : can(regex("^[a-f0-9]{64}$", digest)) if digest != null]) &&
      ((var.staging_qa_model_archives.serving_config_path == null) == (var.staging_qa_model_archives.serving_config_sha256 == null)) &&
      (var.staging_qa_model_archives.serving_config_path == null || can(regex("^serving-[a-z0-9-]+\\.json$", var.staging_qa_model_archives.serving_config_path))) &&
      (var.staging_qa_model_archives.serving_config_sha256 == null || var.staging_qa_model_archives.thresholds_sha256 == null || var.staging_qa_model_archives.serving_config_sha256 == var.staging_qa_model_archives.thresholds_sha256) &&
      alltrue([for slot, key in coalesce(var.staging_qa_model_archives.s3_keys, {}) :
        contains(["v9", "v9b", "v11", "v11b"], slot) &&
        lookup({
          v9   = var.staging_qa_model_archives.v9_sha256
          v9b  = var.staging_qa_model_archives.v9b_sha256
          v11  = var.staging_qa_model_archives.v11_sha256
          v11b = var.staging_qa_model_archives.v11b_sha256
        }, slot, null) != null &&
        can(regex("^own-model/[a-z0-9]+\\.tar\\.gz$", key))
      ]) &&
      length(distinct(values(coalesce(var.staging_qa_model_archives.s3_keys, {})))) == length(values(coalesce(var.staging_qa_model_archives.s3_keys, {}))) &&
      alltrue([for key in coalesce(var.staging_qa_model_archives.extra_read_keys, []) : can(regex("^own-model/[a-z0-9]+\\.tar\\.gz$", key))]) &&
      length(distinct(coalesce(var.staging_qa_model_archives.extra_read_keys, []))) == length(coalesce(var.staging_qa_model_archives.extra_read_keys, []))
    )
    error_message = "Staging archives require a pinned Stockholm staging account, valid distinct lowercase SHA-256 archive digests (including v9b), valid 64-hex model/threshold digests, and if serving_config_path is set a matching serving-*.json filename and pinned serving_config_sha256, and s3_keys only for pinned slots, as distinct own-model/<name>.tar.gz keys, and extra_read_keys as distinct full own-model/<name>.tar.gz keys without a wildcard."
  }
}

locals {
  staging_model_store      = var.staging_qa_model_archives != null
  staging_model_read       = local.staging_qa_armed && try(var.staging_qa_model_archives.allow_read, false)
  staging_model_bucket     = "${local.name_prefix}-qa-model-archives-${local.staging_qa_account}"
  staging_model_bucket_arn = "arn:aws:s3:::${local.staging_model_bucket}"
  staging_model_pins = {
    for tag, digest in {
      v9   = try(var.staging_qa_model_archives.v9_sha256, null)
      v9b  = try(var.staging_qa_model_archives.v9b_sha256, null)
      v11  = try(var.staging_qa_model_archives.v11_sha256, null)
      v11b = try(var.staging_qa_model_archives.v11b_sha256, null)
    } : tag => digest if digest != null
  }
  staging_model_keys = {
    for tag in keys(local.staging_model_pins) :
    tag => lookup(coalesce(try(var.staging_qa_model_archives.s3_keys, null), {}), tag, "own-model/${tag}.tar.gz")
  }
  # The slots' files first, in the order the policy always had, then the extra ones.
  staging_model_read_keys = distinct(concat(
    values(local.staging_model_keys),
    coalesce(try(var.staging_qa_model_archives.extra_read_keys, null), []),
  ))
  staging_model_weights_pins = {
    for tag, pin in {
      v9   = try(var.staging_qa_model_archives.v9_model_sha256, null)
      v9b  = try(var.staging_qa_model_archives.v9b_model_sha256, null)
      v11  = try(var.staging_qa_model_archives.v11_model_sha256, null)
      v11b = try(var.staging_qa_model_archives.v11b_model_sha256, null)
    } : tag => pin if pin != null
  }
  staging_model_serving_config_env = (
    local.staging_model_read &&
    try(var.staging_qa_model_archives.serving_config_path, null) != null &&
    try(var.staging_qa_model_archives.serving_config_sha256, null) != null
    ) ? [
    { name = "OSRA_OWN_MODEL_SERVING_CONFIG", value = var.staging_qa_model_archives.serving_config_path },
    { name = "OSRA_OWN_MODEL_SERVING_CONFIG_SHA256", value = var.staging_qa_model_archives.serving_config_sha256 },
  ] : []
  staging_model_env = local.staging_model_read ? concat([
    { name = "OSRA_OWN_MODEL_S3_BUCKET", value = local.staging_model_bucket },
    { name = "OSRA_STAGING_QA_OWN_MODEL_ENABLED", value = "1" },
    { name = "OSRA_OWN_MODEL_REGION", value = var.region },
    { name = "OSRA_OWN_MODEL_S3_REGION", value = var.region },
    { name = "OSRA_OWN_MODEL_PRELOAD_TAGS", value = join(",", keys(local.staging_model_keys)) },
    ],
    local.staging_model_serving_config_env,
    flatten([
      for tag, digest in local.staging_model_pins : [
        { name = "OSRA_OWN_MODEL_${upper(tag)}_S3_KEY", value = local.staging_model_keys[tag] },
        { name = "OSRA_OWN_MODEL_${upper(tag)}_ARCHIVE_SHA256", value = digest },
      ]
    ]),
    flatten([
      for tag, pin in local.staging_model_receipt_pins : [
        { name = "OSRA_STAGING_QA_${upper(tag)}_MODEL_SHA256", value = pin },
        { name = "OSRA_STAGING_QA_${upper(tag)}_THRESHOLDS_SHA256", value = var.staging_qa_model_archives.thresholds_sha256 },
      ]
  ])) : []
  # Rendered only when every configured archive tag has a weights pin and thresholds_sha256 is set,
  # so a partial set never reaches the scorer.
  staging_model_receipt_pins = (
    length(local.staging_model_pins) > 0 &&
    try(var.staging_qa_model_archives.thresholds_sha256, null) != null &&
    alltrue([for tag in keys(local.staging_model_pins) : contains(keys(local.staging_model_weights_pins), tag)]) &&
    alltrue([for tag in keys(local.staging_model_weights_pins) : contains(keys(local.staging_model_pins), tag)])
  ) ? local.staging_model_weights_pins : {}
}

resource "aws_s3_bucket" "staging_model_archives" {
  count         = local.staging_model_store ? 1 : 0
  bucket        = local.staging_model_bucket
  force_destroy = false
}

resource "aws_s3_bucket_public_access_block" "staging_model_archives" {
  count                   = local.staging_model_store ? 1 : 0
  bucket                  = aws_s3_bucket.staging_model_archives[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "staging_model_archives" {
  count  = local.staging_model_store ? 1 : 0
  bucket = aws_s3_bucket.staging_model_archives[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_policy" "staging_model_archives" {
  count  = local.staging_model_store ? 1 : 0
  bucket = aws_s3_bucket.staging_model_archives[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [local.staging_model_bucket_arn, "${local.staging_model_bucket_arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.staging_model_archives]
}

resource "aws_iam_role_policy" "staging_model_archive_read" {
  count = local.staging_model_read ? 1 : 0
  role  = aws_iam_role.staging_qa_analyzer_task[0].name
  name  = "ReadStagingModelArchives"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = [for key in local.staging_model_read_keys : "${local.staging_model_bucket_arn}/${key}"]
    }]
  })
  depends_on = [aws_s3_bucket_policy.staging_model_archives, aws_s3_bucket_server_side_encryption_configuration.staging_model_archives]
}
