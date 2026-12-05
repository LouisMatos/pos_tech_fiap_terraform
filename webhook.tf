# Segredo do HMAC do webhook do pagamento (X-Webhook-Signature). O deploy do
# pagamento (workflow e scripts/deploy-services-dev.sh) copia para o Secret k8s
# pagamento-webhook-secret. Quem chama o webhook assina com o mesmo valor.
locals {
  environment = trimprefix(var.cluster_name, "jlapp-cluster-")
}

resource "random_password" "webhook" {
  length  = 48
  special = false
}

resource "aws_secretsmanager_secret" "webhook" {
  name                    = "jlapp-webhook-secret-${local.environment}"
  recovery_window_in_days = local.environment == "prod" ? 7 : 0
  tags                    = local.tags
}

resource "aws_secretsmanager_secret_version" "webhook" {
  secret_id     = aws_secretsmanager_secret.webhook.id
  secret_string = random_password.webhook.result
}
