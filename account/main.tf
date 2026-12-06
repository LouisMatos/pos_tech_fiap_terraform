# Recursos unicos por conta AWS, compartilhados por dev/hom/prod: repos ECR,
# provider OIDC do GitHub, roles github-actions-* e a role de logs do API
# Gateway. Ficam fora do stack de ambiente para hom/prod nao colidirem com o
# dev e para o destroy do dev nao
# apagar imagens nem roles de CI. A role de CI do repo terraform tambem nao
# consegue alterar a propria permissao, porque o CI so aplica o stack de ambiente.
#
# Aplicar manualmente, uma vez por conta, antes do stack de ambiente:
#   cd account && terraform init && terraform apply
# Com state remoto (conta com hom/prod):
#   terraform init -backend-config=../envs/account-backend.hcl

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "local" {
    path = "state/terraform.tfstate"
  }
}

provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "github_org" {
  description = "Organizacao/usuario dono dos repos no GitHub, usado pelo trust policy do OIDC"
  type        = string
  default     = "LouisMatos"
}

module "ecr" {
  source = "../modules/ecr"
}

data "aws_caller_identity" "this" {}

# Permissoes de CI montadas a partir das chamadas AWS reais de cada workflow
# (nada de *FullAccess/IAMFullAccess). Repos de infra so fazem plan: apply e
# destroy sao manuais, da maquina do operador (decisao 2026-12-05).
locals {
  account = data.aws_caller_identity.this.account_id
  arn     = "arn:aws:%s:${var.aws_region}:${local.account}:%s"

  # Secret ARN termina com sufixo aleatorio: nome + "-*"
  secret = { for k, nome in {
    mq           = "jlapp-cluster-*-mq-mq-credentials"
    pedido       = "jlapp-cluster-*-pedido-db-credentials"
    producao     = "jlapp-cluster-*-producao-db-credentials"
    pagamento_db = "jlapp-cluster-*-pagamento-db-credentials"
    webhook      = "jlapp-webhook-secret-*"
    jlapp        = "jlapp-*"
  } : k => format(local.arn, "secretsmanager", "secret:${nome}-*") }

  ecr_push_actions = [
    "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:CompleteLayerUpload",
    "ecr:DescribeImages", "ecr:GetDownloadUrlForLayer", "ecr:InitiateLayerUpload",
    "ecr:PutImage", "ecr:UploadLayerPart",
  ]

  # Build/push da propria imagem + kubeconfig + secrets que o deploy sincroniza
  servico = { for svc, secrets in {
    pedido    = [local.secret.pedido, local.secret.mq]
    pagamento = [local.secret.pagamento_db, local.secret.mq, local.secret.webhook]
    producao  = [local.secret.producao, local.secret.mq]
    } : svc => jsonencode({
      Version = "2012-10-17"
      Statement = [
        { Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = "*" },
        { Effect = "Allow", Action = local.ecr_push_actions, Resource = format(local.arn, "ecr", "repository/jlapp-${svc}") },
        { Effect = "Allow", Action = ["eks:DescribeCluster"], Resource = format(local.arn, "eks", "cluster/jlapp-cluster-*") },
        { Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = secrets },
      ]
  }) }

  # Monólito: build/push da própria imagem + kubeconfig (DB é Postgres no cluster)
  monolito = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = "*" },
      { Effect = "Allow", Action = local.ecr_push_actions, Resource = format(local.arn, "ecr", "repository/jlapp-monolith") },
      { Effect = "Allow", Action = ["eks:DescribeCluster"], Resource = format(local.arn, "eks", "cluster/jlapp-cluster-*") },
    ]
  })

  lambda = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = "*" },
      { Effect = "Allow", Action = local.ecr_push_actions, Resource = format(local.arn, "ecr", "repository/jlapp-lambda") },
      { Effect = "Allow", Action = ["lambda:UpdateFunctionCode", "lambda:GetFunction", "lambda:GetFunctionConfiguration"], Resource = format(local.arn, "lambda", "function:jlapp-lambda-cliente-*") },
    ]
  })

  # Plan: ReadOnlyAccess + lock do state + leitura dos secrets (o refresh de
  # aws_secretsmanager_secret_version le o valor). Nenhuma escrita na conta.
  plan_only = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:DeleteItem"], Resource = format(local.arn, "dynamodb", "table/postechfiap-tfstate-lock") },
      { Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = local.secret.jlapp },
      # ReadOnlyAccess le itens do DynamoDB; o plan so precisa de DescribeTable.
      # Customers-* guarda PII (CPF, nome, email).
      { Effect = "Deny", Action = ["dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:Query", "dynamodb:Scan", "dynamodb:GetRecords"], Resource = format(local.arn, "dynamodb", "table/Customers-*") },
    ]
  })
  read_only = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
}

module "github_oidc" {
  source = "../modules/github_oidc"

  github_org = var.github_org

  repos = {
    "pos_tech_fiap_pedido"           = { inline_policy = local.servico["pedido"] }
    "pos_tech_fiap_pagamento"        = { inline_policy = local.servico["pagamento"] }
    "pos_tech_fiap_producao"         = { inline_policy = local.servico["producao"] }
    "pos_tech_fiap_lambda"           = { inline_policy = local.lambda }
    "pos_tech_fiap"                  = { inline_policy = local.monolito }
    "pos_tech_fiap_terraform"        = { policy_arns = local.read_only, inline_policy = local.plan_only }
    "pos_tech_fiap_db"               = { policy_arns = local.read_only, inline_policy = local.plan_only }
    "pos_tech_fiap_lambda_terraform" = { policy_arns = local.read_only, inline_policy = local.plan_only }
  }
}

# Role de CloudWatch das configuracoes do API Gateway: e por conta/regiao e
# exigida pelo access log do stage (pos_tech_fiap_lambda_terraform).
data "aws_iam_policy_document" "apigw_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["apigateway.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "apigw_cloudwatch" {
  name               = "apigateway-cloudwatch-logs"
  assume_role_policy = data.aws_iam_policy_document.apigw_assume.json
}

resource "aws_iam_role_policy_attachment" "apigw_cloudwatch" {
  role       = aws_iam_role.apigw_cloudwatch.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonAPIGatewayPushToCloudWatchLogs"
}

resource "aws_api_gateway_account" "this" {
  cloudwatch_role_arn = aws_iam_role.apigw_cloudwatch.arn
  depends_on          = [aws_iam_role_policy_attachment.apigw_cloudwatch]
}

output "ecr_repository_urls" {
  value = module.ecr.repository_urls
}

output "github_actions_role_arns" {
  value = module.github_oidc.role_arns
}
