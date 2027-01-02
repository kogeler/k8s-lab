# The rules of vmalert (helm-vmalert.tf). Every file of alerts/platform/ and of alerts/custom/ becomes one VMRule, named after its directory
# and itself. The format is that of Prometheus, `groups` with their `rules`: a new file needs nothing here.

locals {
  alert_files = { for set in ["platform", "custom"] : set => {
    for name in fileset("${path.module}/alerts/${set}", "*.{yaml,yml}") :
    "${set}-${trimsuffix(trimsuffix(name, ".yml"), ".yaml")}" => yamldecode(file("${path.module}/alerts/${set}/${name}")).groups
  } }

  # The rules of the example without those of `alerts_disabled`, and without the groups and files nothing is left of.
  alert_rules = {
    custom = local.alert_files.custom
    platform = { for file, groups in { for file, groups in local.alert_files.platform : file => [
      for group in groups : merge(group, { rules = [for rule in group.rules : rule if !contains(var.alerts_disabled, rule.alert)] })
    ] } : file => [for group in groups : group if length(group.rules) > 0] if anytrue([for group in groups : length(group.rules) > 0]) }
  }

  alert_names = toset(flatten([for groups in local.alert_files.platform : [for group in groups : [for rule in group.rules : rule.alert]]]))
}

# Two releases: a mistake in a rule of your own does not keep those of the example from an update.
resource "helm_release" "alerts" {
  for_each = { for set, files in local.alert_rules : set => files if length(files) > 0 }

  name      = "alerts-${each.key}"
  namespace = "victoria-metrics"
  chart     = "${path.module}/charts/extra-objects"

  values = [yamlencode({ objects = { for file, groups in each.value : file => {
    apiVersion = "operator.victoriametrics.com/v1beta1"
    kind       = "VMRule"
    metadata   = { name = file }
    spec       = { groups = groups }
  } } })]

  depends_on = [helm_release.victoria_metrics_operator]

  lifecycle {
    precondition {
      condition     = length(setsubtract(var.alerts_disabled, local.alert_names)) == 0
      error_message = "alerts_disabled names what is no rule in alerts/platform/: ${join(", ", setsubtract(var.alerts_disabled, local.alert_names))}."
    }
  }
}
