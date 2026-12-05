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

module "github_oidc" {
  source = "../modules/github_oidc"

  github_org = var.github_org

  repos = {
    "pos_tech_fiap_pedido"           = { policy_arns = ["arn:aws:iam::aws:policy/AmazonEKSClusterPolicy", "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPowerUser"] }
    "pos_tech_fiap_pagamento"        = { policy_arns = ["arn:aws:iam::aws:policy/AmazonEKSClusterPolicy", "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPowerUser"] }
    "pos_tech_fiap_producao"         = { policy_arns = ["arn:aws:iam::aws:policy/AmazonEKSClusterPolicy", "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPowerUser"] }
    "pos_tech_fiap_lambda"           = { policy_arns = ["arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPowerUser", "arn:aws:iam::aws:policy/AWSLambda_FullAccess"] }
    "pos_tech_fiap_terraform"        = { policy_arns = ["arn:aws:iam::aws:policy/AWSCloudFormationFullAccess", "arn:aws:iam::aws:policy/AmazonEC2FullAccess", "arn:aws:iam::aws:policy/AmazonRDSFullAccess", "arn:aws:iam::aws:policy/AmazonVPCFullAccess", "arn:aws:iam::aws:policy/IAMFullAccess", "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPowerUser", "arn:aws:iam::aws:policy/AWSKeyManagementServicePowerUser"] }
    "pos_tech_fiap_db"               = { policy_arns = ["arn:aws:iam::aws:policy/AmazonDynamoDBFullAccess", "arn:aws:iam::aws:policy/SecretsManagerReadWrite"] }
    "pos_tech_fiap_lambda_terraform" = { policy_arns = ["arn:aws:iam::aws:policy/AWSLambda_FullAccess", "arn:aws:iam::aws:policy/AmazonAPIGatewayAdministrator", "arn:aws:iam::aws:policy/IAMFullAccess", "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPowerUser", "arn:aws:iam::aws:policy/AWSKeyManagementServicePowerUser"] }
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
