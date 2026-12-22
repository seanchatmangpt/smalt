terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "= 6.75.0"
    }
  }
}

provider "aws" {
  default_tags {
    tags = {
      CalVer         = "26.12.21"
      ProfileID      = "0x0014"
      NonBindingDemo = "true"
      Standing       = "PARTIAL_ALIVE"
      GaEligible     = "false"
      DcatEnabled    = "false"
    }
  }
}
