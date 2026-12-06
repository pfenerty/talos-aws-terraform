terraform {
  required_version = ">= 1.10"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 7.0"
    }
  }

  # State lives in Cloud Storage. A backend block can't take variables, so the
  # bucket and prefix are in a gitignored backend.hcl:
  #   tofu init -backend-config=backend.hcl
  backend "gcs" {}
}
