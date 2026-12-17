mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
      arn        = "arn:aws:iam::123456789012:root"
      user_id    = "123456789012"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::123456789012:policy/test-fargate-logging"
    }
  }
}

mock_provider "kubernetes" {}

variables {
  cluster_name = "test-cluster"
  region       = "ap-southeast-1"
  partition    = "aws"
  account_id   = "123456789012"
  fargate_profiles = {
    kube-system = {
      iam_role_name = "fargate_profile_kube_system"
      subnet_ids    = ["subnet-1a", "subnet-1b", "subnet-1c"]
      selectors     = [{ namespace = "kube-system" }]
    }
  }
}

run "fargate_logger_iam_and_namespace_plan" {
  command = plan

  assert {
    condition     = local.cwlog_group_arn == "arn:aws:logs:ap-southeast-1:123456789012:log-group:/aws/eks/test-cluster/fargate-fluentbit-logs"
    error_message = "Expected cwlog_group_arn to be scoped to the cluster log group ARN."
  }

  assert {
    condition     = kubernetes_config_map_v1.aws_logging[0].metadata[0].namespace == "aws-observability"
    error_message = "Expected aws-logging ConfigMap to target aws-observability."
  }

  assert {
    condition     = var.create_aws_observability_ns ? kubernetes_namespace_v1.aws_observability[0].metadata[0].name == "aws-observability" : true
    error_message = "Expected aws-observability namespace to be created."
  }

  assert {
    condition     = !contains(data.aws_iam_policy_document.fargate_logging.statement[0].actions, "logs:CreateLogGroup")
    error_message = "Expected logs:CreateLogGroup to be removed from fargate_logging policy."
  }

  assert {
    condition     = !contains(data.aws_iam_policy_document.fargate_logging.statement[0].actions, "logs:PutRetentionPolicy")
    error_message = "Expected logs:PutRetentionPolicy to be removed from fargate_logging policy."
  }

  assert {
    condition     = !contains(data.aws_iam_policy_document.fargate_logging.statement[0].resources, "*")
    error_message = "Expected wildcard resource '*' to be removed from fargate_logging policy."
  }

  assert {
    condition     = data.aws_iam_policy_document.fargate_logging.statement[0].sid == "AllowFargateFluentBitLogDelivery"
    error_message = "Expected readable Sid AllowFargateFluentBitLogDelivery."
  }
}

run "fargate_logger_standalone_fallback_data_sources" {
  command = plan

  variables {
    region     = null
    partition  = ""
    account_id = ""
  }

  assert {
    condition     = length(data.aws_partition.current) == 1 && length(data.aws_caller_identity.current) == 1
    error_message = "Expected fallback partition and caller identity data sources when omitted."
  }

  assert {
    condition     = startswith(local.cwlog_group_arn, "arn:aws:logs:") && endswith(local.cwlog_group_arn, ":123456789012:log-group:/aws/eks/test-cluster/fargate-fluentbit-logs")
    error_message = "Expected fallback data sources to resolve cwlog_group_arn."
  }
}
