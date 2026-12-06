terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.65"
    }
  }

  # State lives in S3. A backend block can't take variables, so the bucket,
  # key and region are in a gitignored backend.hcl:
  #   tofu init -backend-config=backend.hcl
  backend "s3" {}
}
