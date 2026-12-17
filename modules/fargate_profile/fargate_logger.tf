locals {
  region          = coalesce(var.region, data.aws_region.current.region)
  partition       = var.partition != "" ? var.partition : data.aws_partition.current[0].partition
  account_id      = var.account_id != "" ? var.account_id : data.aws_caller_identity.current[0].account_id
  cwlog_group     = "/aws/eks/${var.cluster_name}/fargate-fluentbit-logs"
  cwlog_group_arn = "arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:${local.cwlog_group}"

  # https://docs.fluentbit.io/manual/v/1.5/pipeline/outputs/cloudwatch
  default_config = {
    # log_stream_template does not exist on 1.5
    output_conf  = <<-EOF
    [OUTPUT]
        Name cloudwatch_logs
        Match   kube.*
        region ${local.region}
        log_group_name ${local.cwlog_group}
        log_stream_prefix fluentbit-
        auto_create_group false
    EOF
    filters_conf = <<-EOF
    [FILTER]
        Name parser
        Match *
        Key_name log
        Parser crio
    [FILTER]
        Name kubernetes
        Match kube.*
        Merge_Log On
        Keep_Log Off
        Buffer_Size 0
        Kube_Meta_Cache_TTL 300s
        K8S-Logging.Exclude On
    EOF
    parsers_conf = <<-EOF
    [PARSER]
        Name crio
        Format Regex
        Regex ^(?<time>[^ ]+) (?<stream>stdout|stderr) (?<logtag>P|F) (?<log>.*)$
        Time_Key time
        Time_Format %Y-%m-%dT%H:%M:%S.%L%z
    EOF
  }

  config = merge(
    local.default_config,
    var.addon_config
  )
}

#tfsec:ignore:aws-cloudwatch-log-group-customer-key Not using CMK to save cost
resource "aws_cloudwatch_log_group" "fargate" {
  #checkov:skip=CKV_AWS_158:Not using CMK to save cost
  #checkov:skip=CKV_AWS_338:"Ensure CloudWatch log groups retains logs for at least 1 year"

  count = var.create_fargate_log_group ? 1 : 0

  region            = var.region
  name              = local.cwlog_group
  retention_in_days = var.fargate_log_group_retention_days
}

########################
### K8s resources ######
########################

resource "kubernetes_namespace_v1" "aws_observability" {

  count = var.create_aws_observability_ns ? 1 : 0

  metadata {
    name = "aws-observability"

    labels = {
      aws-observability = "enabled"
    }
  }
}

# fluent-bit-cloudwatch value as the name of the CloudWatch log group that is automatically created as soon as your apps start logging
resource "kubernetes_config_map_v1" "aws_logging" {
  count = var.create_fargate_logger_configmap ? 1 : 0

  metadata {
    name      = "aws-logging"
    namespace = var.create_aws_observability_ns ? kubernetes_namespace_v1.aws_observability[0].metadata[0].name : "aws-observability"
  }

  data = {
    "parsers.conf" = local.config["parsers_conf"]
    "filters.conf" = local.config["filters_conf"]
    "output.conf"  = local.config["output_conf"]
  }
}

resource "aws_iam_policy" "fargate_logging" {
  count = var.create_fargate_logging_policy ? 1 : 0

  name        = "${var.cluster_name}-${var.fargate_logging_policy_suffix}"
  path        = "/"
  description = "Fargate Cloudwatch Logging"
  policy      = data.aws_iam_policy_document.fargate_logging.json
}

#tfsec:ignore:aws-iam-no-policy-wildcards Scoped to cluster Fargate log group; Fluent Bit generates log stream names dynamically
data "aws_iam_policy_document" "fargate_logging" {
  statement {
    sid    = "AllowFargateFluentBitLogDelivery"
    effect = "Allow"
    resources = [
      local.cwlog_group_arn,
      "${local.cwlog_group_arn}:log-stream:*",
    ]

    actions = [
      "logs:CreateLogStream",
      "logs:DescribeLogStreams",
      "logs:PutLogEvents",
    ]
  }
}
