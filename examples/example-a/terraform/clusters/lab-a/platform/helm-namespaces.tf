# First made, last removed: `tofu destroy` takes the namespaces with all that is left in them, volumes included.
# The policies are here and not with each service, so that they are there before its first Pod.
resource "helm_release" "namespaces" {
  name      = "platform-namespaces"
  namespace = "default"
  chart     = "${path.module}/charts/namespaces"
  timeout   = local.timeout
  values    = [file("${path.module}/helm-values-namespaces.yaml")]
}
