data "aws_region" "current" {}

data "aws_partition" "current" {
  count = var.partition == "" ? 1 : 0
}

data "aws_caller_identity" "current" {
  count = var.account_id == "" ? 1 : 0
}
