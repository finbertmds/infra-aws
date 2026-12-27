# Copy to backend.hcl (git-ignored values are fine to commit only if they are not secret).
# State bucket is created by infra/bootstrap.
bucket       = "fna-488834261006-tfstate-dataint"
key          = "glue-dataint/dev/terraform.tfstate"
region       = "ap-northeast-1"
encrypt      = true
use_lockfile = true # S3 native locking, no DynamoDB table
