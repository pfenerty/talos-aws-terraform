# Cluster state. The key schema, the stream and the TTL attribute are what
# Teleport creates when it makes this table itself; created here instead so
# the role needs no CreateTable and the table outlives a destroyed instance.
# The stream is how the auth service watches for changes.
#
# hash_key and range_key rather than key_schema: provider 6.75 deprecates them,
# but key_schema is not in the 6.65 floor this repository supports.
resource "aws_dynamodb_table" "backend" {
  # checkov:skip=CKV_AWS_119:Encrypted with the AWS managed key. The instance role is the only principal that reads it, and a customer managed key would grant that same role decrypt.
  name         = local.backend_table
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "HashKey"
  range_key    = "FullPath"

  attribute {
    name = "HashKey"
    type = "S"
  }

  attribute {
    name = "FullPath"
    type = "S"
  }

  stream_enabled   = true
  stream_view_type = "NEW_IMAGE"

  ttl {
    attribute_name = "Expires"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }

  deletion_protection_enabled = var.deletion_protection

  tags = var.tags
}

# The audit log. timesearchV2 is the index the web UI's audit view queries
# by date.
resource "aws_dynamodb_table" "events" {
  # checkov:skip=CKV_AWS_119:Encrypted with the AWS managed key, for the same reason as the backend table.
  name         = local.events_table
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "SessionID"
  range_key    = "EventIndex"

  attribute {
    name = "SessionID"
    type = "S"
  }

  attribute {
    name = "EventIndex"
    type = "N"
  }

  attribute {
    name = "CreatedAtDate"
    type = "S"
  }

  attribute {
    name = "CreatedAt"
    type = "N"
  }

  global_secondary_index {
    name            = "timesearchV2"
    hash_key        = "CreatedAtDate"
    range_key       = "CreatedAt"
    projection_type = "ALL"
  }

  ttl {
    attribute_name = "Expires"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }

  deletion_protection_enabled = var.deletion_protection

  tags = var.tags
}

# Session recordings. Teleport requires versioning on the bucket.
resource "aws_s3_bucket" "sessions" {
  bucket        = "${var.name}-sessions-${data.aws_caller_identity.current.account_id}"
  force_destroy = !var.deletion_protection

  tags = var.tags
}

resource "aws_s3_bucket_versioning" "sessions" {
  bucket = aws_s3_bucket.sessions.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "sessions" {
  bucket = aws_s3_bucket.sessions.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "sessions" {
  bucket = aws_s3_bucket.sessions.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "sessions" {
  bucket = aws_s3_bucket.sessions.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Recordings are uploaded in parts. A part orphaned by an instance replaced
# mid-upload would otherwise be billed forever.
resource "aws_s3_bucket_lifecycle_configuration" "sessions" {
  bucket = aws_s3_bucket.sessions.id

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "sessions_bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.sessions.arn,
      "${aws_s3_bucket.sessions.arn}/*",
    ]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "sessions" {
  bucket = aws_s3_bucket.sessions.id
  policy = data.aws_iam_policy_document.sessions_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.sessions]
}
