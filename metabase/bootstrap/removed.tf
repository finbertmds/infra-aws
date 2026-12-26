# Migration from the former S3 backend: stop managing the old state storage
# without deleting its objects or the KMS key needed to read encrypted backups.
# Fresh bootstraps create no storage resources from these migration declarations.

removed {
  from = aws_s3_bucket.state

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_versioning.state

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_server_side_encryption_configuration.state

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_public_access_block.state

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_ownership_controls.state

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_lifecycle_configuration.state

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_policy.state

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_kms_alias.state

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_kms_key.state

  lifecycle {
    destroy = false
  }
}
