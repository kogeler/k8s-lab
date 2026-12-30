# Hands the variable of the test file back as an output, for the runs that change a part of it.

variable "cluster" {
  type = any
}

output "cluster" {
  value = var.cluster
}
