# Partial configuration. Initialise with:
#   terraform init -backend-config=backend.hcl
# Copy backend.hcl.example to backend.hcl and fill in the bucket.
terraform {
  backend "s3" {}
}
