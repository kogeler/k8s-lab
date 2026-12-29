# Hands the variables of the test file back as outputs, for the runs that change a part of one.

variable "cluster" {
  type = any
}

variable "management" {
  type = any
}

output "cluster" {
  value = var.cluster
}

output "management" {
  value = var.management
}
