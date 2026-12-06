locals {
  environment = trimprefix(var.cluster_name, "jlapp-cluster-")

  tags = {
    Environment = local.environment
    Project     = "pos-tech-fiap"
    ManagedBy   = "terraform"
  }
}
