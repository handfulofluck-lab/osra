# --- OSRA's own models in production (ADR-0077): what must outlive a deployment ---------------------
# The image repository and the store of released model archives. A rollback fetches the previous archive
# from here, so nothing deletes or overwrites one: keys contain the archive's SHA-256, versions are kept,
# and the bucket cannot be destroyed with files in it.

locals {
  ai_engine_enabled = var.environment == "production" && var.ai_engine_enabled
  ai_release_bucket = "${local.name_prefix}-ai-releases-${data.aws_caller_identity.current.account_id}"
}

resource "aws_ecr_repository" "ai_engine" {
  count = local.ai_engine_enabled ? 1 : 0

  name                 = "${local.name_prefix}/ai-engine"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Name = "${local.name_prefix}/ai-engine"
  }
}

resource "aws_s3_bucket" "ai_releases" {
  count = local.ai_engine_enabled ? 1 : 0

  bucket        = local.ai_release_bucket
  force_destroy = false

  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Name = "${local.name_prefix}-ai-releases"
  }
}

resource "aws_s3_bucket_versioning" "ai_releases" {
  count  = local.ai_engine_enabled ? 1 : 0
  bucket = aws_s3_bucket.ai_releases[0].id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "ai_releases" {
  count                   = local.ai_engine_enabled ? 1 : 0
  bucket                  = aws_s3_bucket.ai_releases[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "ai_releases" {
  count  = local.ai_engine_enabled ? 1 : 0
  bucket = aws_s3_bucket.ai_releases[0].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_policy" "ai_releases" {
  count  = local.ai_engine_enabled ? 1 : 0
  bucket = aws_s3_bucket.ai_releases[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = ["arn:aws:s3:::${local.ai_release_bucket}", "arn:aws:s3:::${local.ai_release_bucket}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.ai_releases]
}
