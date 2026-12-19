terraform {
  required_version = ">= 1.11.0"
  backend "s3" { use_lockfile = true }
  required_providers {
    aws     = { source = "hashicorp/aws", version = "5.100.0" }
    azurerm = { source = "hashicorp/azurerm", version = "4.30.0" }
  }
}
provider "aws" { region = "us-east-1" }
provider "azurerm" {
  features {}
}
