variable "prefix" { type = string }
variable "retention_days" { type = number }

locals {
  bucket = "${var.prefix}-files"
}

# Learner Lab: an SCP denies s3:GetBucketObjectLockConfiguration, which the
# aws_s3_bucket resource reads on every refresh. So the bucket itself is created
# with the AWS CLI; all its settings stay in Terraform below.
resource "null_resource" "bucket" {
  triggers = {
    bucket = local.bucket
    region = "us-east-1"
  }

  provisioner "local-exec" {
    command = <<-CMD
      aws s3api head-bucket --bucket ${self.triggers.bucket} 2>/dev/null || \
      aws s3api create-bucket --bucket ${self.triggers.bucket} --region ${self.triggers.region}
      aws s3api put-bucket-tagging --bucket ${self.triggers.bucket} \
        --tagging 'TagSet=[{Key=Project,Value=${var.prefix}}]'
    CMD
  }

  # Empties all versions and delete markers, then removes the bucket.
  provisioner "local-exec" {
    when    = destroy
    command = <<-CMD
      B=${self.triggers.bucket}
      for T in Versions DeleteMarkers; do
        aws s3api list-object-versions --bucket $B --query "$T[].[Key,VersionId]" --output text | \
        while read -r K V; do
          if [ -n "$K" ] && [ "$K" != "None" ]; then
            aws s3api delete-object --bucket $B --key "$K" --version-id "$V" > /dev/null
          fi
        done
      done
      aws s3api delete-bucket --bucket $B
    CMD
  }
}

resource "aws_s3_bucket_versioning" "this" {
  bucket     = local.bucket
  depends_on = [null_resource.bucket]
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket     = local.bucket
  depends_on = [null_resource.bucket]
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket                  = local.bucket
  depends_on              = [null_resource.bucket]
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket     = local.bucket
  depends_on = [aws_s3_bucket_versioning.this]

  rule {
    id     = "old-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = var.retention_days
    }
  }

  rule {
    id     = "attachments-to-cheaper-class"
    status = "Enabled"
    filter {
      prefix = "items/"
    }
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
  }

  rule {
    id     = "expire-backups"
    status = "Enabled"
    filter {
      prefix = "backups/"
    }
    expiration {
      days = var.retention_days
    }
  }
}

output "bucket_name" { value = local.bucket }
