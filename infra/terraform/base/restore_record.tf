# --- What a restore must not undo (services/api/src/lib/restoreRecord.ts) ----------------------------
# After the database is brought back from a backup, deletions, withdrawals and ended sign-ins since that backup must be
# done again. The API therefore writes each of them, as a technical id and a time, to numbered files here, outside the
# database. A file is written once and never changed. Files go after 21 days, a week after the oldest backup.

locals {
  restore_record_enabled = var.environment == "production" && var.restore_record_enabled
  restore_record_bucket  = "${local.name_prefix}-restore-record-${data.aws_caller_identity.current.account_id}"
  restore_record_arn     = "arn:aws:s3:::${local.restore_record_bucket}"
}

resource "aws_s3_bucket" "restore_record" {
  count = local.restore_record_enabled ? 1 : 0

  bucket        = local.restore_record_bucket
  force_destroy = false

  lifecycle {
    prevent_destroy = true

    precondition {
      condition     = local.email_enabled
      error_message = "restore_record_enabled needs the API's task role: set email_domain."
    }
  }

  tags = {
    Name = "${local.name_prefix}-restore-record"
  }
}

resource "aws_s3_bucket_public_access_block" "restore_record" {
  count                   = local.restore_record_enabled ? 1 : 0
  bucket                  = aws_s3_bucket.restore_record[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "restore_record" {
  count  = local.restore_record_enabled ? 1 : 0
  bucket = aws_s3_bucket.restore_record[0].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# No versioning: an old version would outlive the 21 days, and nothing here can be overwritten.
resource "aws_s3_bucket_lifecycle_configuration" "restore_record" {
  count  = local.restore_record_enabled ? 1 : 0
  bucket = aws_s3_bucket.restore_record[0].id

  rule {
    id     = "gone-after-21-days"
    status = "Enabled"

    filter {}

    expiration {
      days = 21
    }
  }
}

# These rules bind administrators too: someone would first have to change this policy, which the audit trail shows.
# They don't stop the 21-day rule, which AWS runs by itself.
resource "aws_s3_bucket_policy" "restore_record" {
  count  = local.restore_record_enabled ? 1 : 0
  bucket = aws_s3_bucket.restore_record[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [local.restore_record_arn, "${local.restore_record_arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
      {
        Sid       = "WriteOnlyUnderAFreeName"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:PutObject"
        Resource  = "${local.restore_record_arn}/*"
        Condition = { Null = { "s3:if-none-match" = "true" } }
      },
      {
        Sid       = "NobodyDeletes"
        Effect    = "Deny"
        Principal = "*"
        Action    = ["s3:DeleteObject", "s3:DeleteObjectVersion"]
        Resource  = "${local.restore_record_arn}/*"
      },
      {
        # Ids and times only, but they show who ended what and when. The replay runs with the API's role too. A rehearsal
        # runs with another one, so it cannot reach this record. ListBucket stays out: Terraform's own look at the bucket
        # needs it, and the file names are numbers.
        Sid       = "OnlyTheApiReadsAndWrites"
        Effect    = "Deny"
        Principal = "*"
        Action    = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject"]
        Resource  = "${local.restore_record_arn}/*"
        Condition = { ArnNotEquals = { "aws:PrincipalArn" = one(aws_iam_role.api_task[*].arn) } }
      },
    ]
  })

  depends_on = [aws_s3_bucket_public_access_block.restore_record]
}

resource "aws_iam_role_policy" "api_task_restore_record" {
  count = local.restore_record_enabled && local.email_enabled ? 1 : 0

  name = "RestoreRecord"
  role = aws_iam_role.api_task[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadAndWriteFiles"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "${local.restore_record_arn}/restore-record/*"
      },
      {
        Sid      = "ListFiles"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = local.restore_record_arn
      },
    ]
  })
}
