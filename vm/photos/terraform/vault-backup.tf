# =============================================================================
# Vaultwarden Backup - S3 Standard in Two Regions
# =============================================================================
# Written by the backup job in cluster/helm/vaultwarden. Separate from the cold
# storage buckets, which move everything to Glacier at once: this has to be readable at once.
# =============================================================================

locals {
  vault_prefix = "homecloud-${var.environment}-vault"
  vault_tags   = merge(local.common_tags, { Project = "homecloud", Type = "vault-backup" })
}

# -----------------------------------------------------------------------------
# Bucket 1 (us-west-1 - N. California)
# -----------------------------------------------------------------------------
resource "aws_s3_bucket" "vault_1" {
  provider = aws.primary
  bucket   = "${local.vault_prefix}-1-${random_id.bucket_suffix.hex}"
  tags     = merge(local.vault_tags, { Name = "${local.vault_prefix}-1" })
}

resource "aws_s3_bucket_versioning" "vault_1" {
  provider = aws.primary
  bucket   = aws_s3_bucket.vault_1.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "vault_1" {
  provider = aws.primary
  bucket   = aws_s3_bucket.vault_1.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Keeps 5: the newest, and the 4 before it. A day is the shortest that AWS allows
resource "aws_s3_bucket_lifecycle_configuration" "vault_1" {
  provider   = aws.primary
  bucket     = aws_s3_bucket.vault_1.id
  depends_on = [aws_s3_bucket_versioning.vault_1]

  rule {
    id     = "old-versions"
    status = "Enabled"

    filter {
      prefix = ""
    }

    noncurrent_version_expiration {
      noncurrent_days           = 1
      newer_noncurrent_versions = 4
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# -----------------------------------------------------------------------------
# Bucket 2 (us-west-2 - Oregon)
# -----------------------------------------------------------------------------
resource "aws_s3_bucket" "vault_2" {
  provider = aws.backup
  bucket   = "${local.vault_prefix}-2-${random_id.bucket_suffix.hex}"
  tags     = merge(local.vault_tags, { Name = "${local.vault_prefix}-2" })
}

resource "aws_s3_bucket_versioning" "vault_2" {
  provider = aws.backup
  bucket   = aws_s3_bucket.vault_2.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "vault_2" {
  provider = aws.backup
  bucket   = aws_s3_bucket.vault_2.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "vault_2" {
  provider   = aws.backup
  bucket     = aws_s3_bucket.vault_2.id
  depends_on = [aws_s3_bucket_versioning.vault_2]

  rule {
    id     = "old-versions"
    status = "Enabled"

    filter {
      prefix = ""
    }

    noncurrent_version_expiration {
      noncurrent_days           = 1
      newer_noncurrent_versions = 4
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# -----------------------------------------------------------------------------
# The backup job's own user. It can only add, so a key stolen from the cluster can neither
# read nor delete a backup. To restore, use your own AWS login.
# -----------------------------------------------------------------------------
resource "aws_iam_user" "vault_backup" {
  name = "${local.vault_prefix}-backup"
  tags = local.vault_tags
}

resource "aws_iam_access_key" "vault_backup" {
  user = aws_iam_user.vault_backup.name
}

resource "aws_iam_user_policy" "vault_backup" {
  name = "${local.vault_prefix}-add-only"
  user = aws_iam_user.vault_backup.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = "s3:PutObject"
        Resource = [
          "${aws_s3_bucket.vault_1.arn}/vaultwarden/*",
          "${aws_s3_bucket.vault_2.arn}/vaultwarden/*"
        ]
      }
    ]
  })
}

# -----------------------------------------------------------------------------
# The same buckets also take the backups of the master, the postgres Pi and the VM, see
# backups/README.md. Their key cannot touch the passwords, and it can only add too.
# -----------------------------------------------------------------------------
resource "aws_iam_user" "machine_backup" {
  name = "${local.vault_prefix}-machines"
  tags = local.vault_tags
}

resource "aws_iam_access_key" "machine_backup" {
  user = aws_iam_user.machine_backup.name
}

resource "aws_iam_user_policy" "machine_backup" {
  name = "${local.vault_prefix}-machines-add-only"
  user = aws_iam_user.machine_backup.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = "s3:PutObject"
        Resource = [
          "${aws_s3_bucket.vault_1.arn}/machines/*",
          "${aws_s3_bucket.vault_2.arn}/machines/*"
        ]
      }
    ]
  })
}
