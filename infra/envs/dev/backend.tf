terraform {
  required_version = ">= 1.10"

  backend "s3" {
    # Supply `bucket` locally via: terraform init -backend-config=backend.hcl
    key          = "dev/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}