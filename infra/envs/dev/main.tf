provider "aws" {
  region = "ap-south-1"
}

module "vpc" {
  source = "../../modules/vpc"
  name   = "dev"
}

resource "aws_ecr_repository" "app" {
  name         = "dev-demo-app"
  force_delete = true

  image_scanning_configuration {
    scan_on_push = true
  }
}

output "ecr_repo_url" {
  value = aws_ecr_repository.app.repository_url
}