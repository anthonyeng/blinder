# Blinder on AWS: the "fully managed, scalable" architecture (see README.md in this folder).
# Run with OpenTofu (`tofu`); the HCL also works with Terraform >= 1.9.

terraform {
  required_version = ">= 1.9"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.6, < 4.0"
    }
  }

  # State lives in the S3 bucket made by ./bootstrap. The bucket, key and region come from
  # backend.hcl, which scripts/aws/bootstrap.sh writes (it is gitignored):
  #   tofu init -backend-config=backend.hcl
  backend "s3" {}
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = var.name
      ManagedBy = "opentofu"
    }
  }
}

# CloudFront's web firewall (WAF) must live in us-east-1, whatever the main region is.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = {
      Project   = var.name
      ManagedBy = "opentofu"
    }
  }
}
