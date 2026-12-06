locals {
  environment = trimprefix(var.cluster_name, "jlapp-cluster-")

  # prod: secrets apagados ficam 7 dias recuperaveis; dev/hom apagam na hora (redeploy)
  secret_recovery_days = local.environment == "prod" ? 7 : 0

  tags = {
    Environment = local.environment
    Project     = "pos-tech-fiap"
    ManagedBy   = "terraform"
  }
}
