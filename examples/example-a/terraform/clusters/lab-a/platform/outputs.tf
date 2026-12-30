output "host_address" {
  description = "Where the internal services answer, on port `port`."
  value       = local.handoff.lxd_host_address
}

output "domain" {
  description = "Their zone."
  value       = var.domain
}

output "port" {
  description = "Their port."
  value       = var.port
}
