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

  mock_data "aws_arn" {
    defaults = {
      resource = "cluster/test-cluster"
    }
  }

  mock_data "aws_subnet" {
    defaults = {
      availability_zone = "ap-southeast-1a"
    }
  }

  mock_data "aws_iam_session_context" {
    defaults = {
      issuer_arn = "arn:aws:iam::123456789012:role/test-creator"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/test-role"
    }
  }

  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::123456789012:policy/test-policy"
    }
  }

  mock_resource "aws_kms_key" {
    defaults = {
      arn = "arn:aws:kms:ap-southeast-1:123456789012:key/12345678-1234-1234-1234-123456789012"
    }
  }

  mock_resource "aws_eks_cluster" {
    defaults = {
      arn      = "arn:aws:eks:ap-southeast-1:123456789012:cluster/test-cluster"
      endpoint = "https://test-cluster.eks.amazonaws.com"
      identity = [{
        oidc = [{
          issuer = "https://oidc.eks.ap-southeast-1.amazonaws.com/id/12345678901234567890123456789012"
        }]
      }]
      certificate_authority = [{
        data = "dGVzdA=="
      }]
    }
  }
}

mock_provider "kubernetes" {}
mock_provider "kubectl" {}
mock_provider "helm" {}
mock_provider "tls" {}
mock_provider "time" {}
mock_provider "null" {}
mock_provider "cloudinit" {}

variables {
  name             = "test-cluster"
  region           = "ap-southeast-1"
  vpc_id           = "vpc-12345678"
  subnet_ids       = ["subnet-1a", "subnet-1b", "subnet-1c"]
  fargate_cluster  = true
  autoscaling_mode = "cluster_autoscaler"
}

run "brownfield_default_creates_multi_az_and_legacy_profiles" {
  command = plan

  assert {
    condition     = contains(keys(local.fargate_profiles), "kube-system")
    error_message = "Expected multi-AZ kube-system profile to be created."
  }

  assert {
    condition     = local.fargate_profiles["kube-system"].iam_role_name == "fargate_profile_kube_system" && length(local.fargate_profiles["kube-system"].subnet_ids) == 3
    error_message = "Expected kube-system profile to span all 3 subnets."
  }

  assert {
    condition     = local.fargate_profiles["kube-system"].selectors == [{ namespace = "kube-system" }]
    error_message = "Expected kube-system profile selector to match kube-system namespace."
  }

  assert {
    condition     = contains(keys(local.fargate_profiles), "kube-system-1a")
    error_message = "Expected legacy per-AZ kube-system-1a profile when brownfield toggle is true."
  }

  assert {
    condition     = index(sort(keys(local.fargate_profiles)), "kube-system") < index(sort(keys(local.fargate_profiles)), "kube-system-1a")
    error_message = "Expected kube-system to sort alphabetically ahead of legacy kube-system-1a."
  }

  assert {
    condition     = length(kubernetes_manifest.fargate_node_security_group_policy["kube-system"].manifest.spec.podSelector.matchExpressions) == 3
    error_message = "Expected default kube-system SecurityGroupPolicy to populate 3 matchExpressions exclusions."
  }

  assert {
    condition     = length(data.aws_subnet.subnets) == 3
    error_message = "Expected 3 subnet data lookups when legacy profiles are enabled."
  }
}

run "greenfield_disables_legacy_profiles_and_subnet_lookups" {
  command = plan

  variables {
    enable_legacy_per_az_kube_system_fargate_profiles = false
  }

  assert {
    condition     = contains(keys(local.fargate_profiles), "kube-system") && contains(keys(local.fargate_profiles), "essentials")
    error_message = "Expected essentials and kube-system profiles when legacy profiles are disabled."
  }

  assert {
    condition     = !contains(keys(local.fargate_profiles), "kube-system-1a") && !contains(keys(local.fargate_profiles), "kube-system-1b") && !contains(keys(local.fargate_profiles), "kube-system-1c")
    error_message = "Expected no legacy kube-system-<az> profiles when disabled."
  }

  assert {
    condition     = length(data.aws_subnet.subnets) == 0
    error_message = "Expected zero subnet data lookups when legacy profiles are disabled."
  }
}

run "empty_sg_exclusions_fall_back_to_match_labels" {
  command = plan

  variables {
    enable_legacy_per_az_kube_system_fargate_profiles = false
    fargate_security_group_policy_excluded_apps       = []
    fargate_security_group_policy_excluded_k8s_apps   = []
    fargate_security_group_policy_excluded_names      = []
  }

  assert {
    condition     = contains(keys(kubernetes_manifest.fargate_node_security_group_policy["kube-system"].manifest.spec.podSelector), "matchLabels") && !contains(keys(kubernetes_manifest.fargate_node_security_group_policy["kube-system"].manifest.spec.podSelector), "matchExpressions")
    error_message = "Expected empty exclusion lists to fall back to matchLabels = {}."
  }
}

run "non_fargate_cluster_skips_subnet_lookups_and_profiles" {
  command = plan

  variables {
    fargate_cluster         = false
    eks_managed_node_groups = { default = { subnet_ids = [] } }
  }

  assert {
    condition     = length(data.aws_subnet.subnets) == 0 && length(module.fargate_profiles) == 0
    error_message = "Expected non-fargate clusters to skip subnet lookups and fargate_profiles module."
  }
}

run "ipv6_cluster_guards_fargate_cni_policy_when_ipv6_policy_absent" {
  command = plan

  variables {
    enable_legacy_per_az_kube_system_fargate_profiles = false
    ip_family                                         = "ipv6"
    create_cni_ipv6_iam_policy                        = false
  }

  assert {
    condition     = length(module.fargate_profiles) == 1 && contains(keys(local.fargate_profiles), "kube-system")
    error_message = "Expected ipv6 cluster with create_cni_ipv6_iam_policy = false to safely fall back for Fargate profiles."
  }
}

run "ipv6_cluster_forwards_ip_family_when_ipv6_policy_created" {
  command = plan

  variables {
    enable_legacy_per_az_kube_system_fargate_profiles = false
    ip_family                                         = "ipv6"
    create_cni_ipv6_iam_policy                        = true
  }

  assert {
    condition     = length(module.fargate_profiles) == 1 && contains(keys(local.fargate_profiles), "kube-system")
    error_message = "Expected ipv6 cluster with create_cni_ipv6_iam_policy = true to plan fargate_profiles cleanly."
  }
}
