locals {
  essentials_namespaces  = ["opentelemetry-operator-system", "cert-manager"] # to add more if the essentials module deploys in any new namespaces
  kube_system_namespaces = ["kube-system"]

  fargate_namespaces = concat(local.essentials_namespaces, local.kube_system_namespaces)

  subnets_by_az = var.fargate_cluster && var.enable_legacy_per_az_kube_system_fargate_profiles ? {
    for subnet_id in var.subnet_ids :
    data.aws_subnet.subnets[subnet_id].availability_zone => subnet_id...
  } : {}

  kube_system_sg_match_expressions = concat(
    length(var.fargate_security_group_policy_excluded_apps) > 0 ? [
      {
        key      = "app"
        operator = "NotIn"
        values   = var.fargate_security_group_policy_excluded_apps
      }
    ] : [],
    length(var.fargate_security_group_policy_excluded_k8s_apps) > 0 ? [
      {
        key      = "k8s-app"
        operator = "NotIn"
        values   = var.fargate_security_group_policy_excluded_k8s_apps
      }
    ] : [],
    length(var.fargate_security_group_policy_excluded_names) > 0 ? [
      {
        key      = "app.kubernetes.io/name"
        operator = "NotIn"
        values   = var.fargate_security_group_policy_excluded_names
      }
    ] : []
  )

  default_fargate_profiles = merge(
    {
      essentials = {
        iam_role_name = "fargate_profile_essentials"
        subnet_ids    = var.subnet_ids
        selectors = [
          for ns_value in local.essentials_namespaces : {
            namespace = ns_value
          }
        ]
      }
      # Single multi-AZ profile across all cluster subnets. Sorts alphabetically
      # before legacy `kube-system-<az>` profiles so restarted pods migrate cleanly.
      kube-system = {
        iam_role_name = "fargate_profile_kube_system"
        subnet_ids    = var.subnet_ids
        selectors = [
          { namespace = "kube-system" }
        ]
      }
    },
    { for az, az_subnets in local.subnets_by_az :
      "kube-system-${substr(az, -2, 2)}" => {
        iam_role_name = "fargate_profile_${substr(az, -2, 2)}"
        selectors = [
          { namespace = "kube-system" }
        ]
        # Legacy per-AZ profile kept for zero-downtime brownfield migration;
        # disable via enable_legacy_per_az_kube_system_fargate_profiles = false.
        subnet_ids = az_subnets
      }
    },
  )

  fargate_profiles = merge(
    local.default_fargate_profiles,
    var.fargate_profiles,
  )
}

module "fargate_profiles" {
  source = "./modules/fargate_profile"

  count = var.fargate_cluster ? 1 : 0

  region       = var.region
  partition    = data.aws_partition.current.partition
  account_id   = data.aws_caller_identity.current.account_id
  cluster_name = split("/", data.aws_arn.cluster.resource)[1]
  # Only pass ipv6 when this module creates the account-local AmazonEKS_CNI_IPv6_Policy;
  # upstream attaches it whenever cluster_ip_family == "ipv6" and iam_role_attach_cni_policy == true.
  cluster_ip_family                = var.ip_family == "ipv6" && var.create_cni_ipv6_iam_policy ? "ipv6" : "ipv4"
  fargate_profiles                 = local.fargate_profiles
  fargate_profile_defaults         = var.fargate_profile_defaults
  create_aws_observability_ns      = var.create_aws_observability_ns
  create_fargate_logger_configmap  = var.create_fargate_logger_configmap
  fargate_log_group_retention_days = var.fargate_log_group_retention_days

  tags = var.tags
}

resource "kubernetes_manifest" "fargate_node_security_group_policy" {
  for_each = var.fargate_cluster && var.create_node_security_group ? toset(local.fargate_namespaces) : []

  manifest = {
    apiVersion = "vpcresources.k8s.aws/v1beta1"
    kind       = "SecurityGroupPolicy"
    metadata = {
      name      = "fargate-${each.value}-namespace-sg"
      namespace = each.value
    }
    spec = {
      podSelector = merge(
        each.value == "kube-system" && length(local.kube_system_sg_match_expressions) > 0 ? {
          matchExpressions = local.kube_system_sg_match_expressions
        } : {},
        each.value != "kube-system" || length(local.kube_system_sg_match_expressions) == 0 ? {
          matchLabels = {}
        } : {}
      )
      securityGroups = {
        groupIds = [tostring(module.eks.node_security_group_id)]
      }
    }
  }

  # Wait for cluster API and access entries (via module.eks.cluster_arn) without
  # blocking behind coredns/ebs-csi addon readiness so pods get the SG at admission.
  depends_on = [data.aws_arn.cluster]
}
