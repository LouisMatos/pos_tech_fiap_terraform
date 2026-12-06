# As roles github-actions-* (account/, modules/github_oidc) tem permissao IAM pra
# "eks:DescribeCluster" (policy inline em account/main.tf), o que basta pro
# `aws eks update-kubeconfig` funcionar. Mas sem access entry o `kubectl`
# do workflow retorna Unauthorized - autenticacao IAM != autorizacao RBAC.

locals {
  service_repos = [
    "pos_tech_fiap_pedido",
    "pos_tech_fiap_pagamento",
    "pos_tech_fiap_producao",
  ]
}

# Roles de CI vivem no stack account/ (uma por conta, compartilhadas pelos envs).
data "aws_iam_role" "github_actions" {
  for_each = toset(local.service_repos)
  name     = "github-actions-${each.key}"
}

resource "aws_eks_access_entry" "service_repos" {
  for_each      = toset(local.service_repos)
  cluster_name  = module.master.eks_cluster.name
  principal_arn = data.aws_iam_role.github_actions[each.key].arn
}

# principal_arn vem do entry (dependência implícita): sem isso a association
# corre em paralelo com o entry e falha com 404 ResourceNotFoundException.
resource "aws_eks_access_policy_association" "service_repos_edit" {
  for_each      = toset(local.service_repos)
  cluster_name  = module.master.eks_cluster.name
  principal_arn = aws_eks_access_entry.service_repos[each.key].principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy"

  access_scope {
    type = "cluster"
  }
}

# Operadores extras (kubectl/helm locais). Quem cria o cluster já ganha admin via
# bootstrap_cluster_creator_admin_permissions = true (modules/master): NÃO liste
# o criador aqui, senão o CreateAccessEntry falha com 409 ResourceInUseException.
resource "aws_eks_access_entry" "operators" {
  for_each      = toset(var.operator_principal_arns)
  cluster_name  = module.master.eks_cluster.name
  principal_arn = each.value
}

resource "aws_eks_access_policy_association" "operators_admin" {
  for_each      = toset(var.operator_principal_arns)
  cluster_name  = module.master.eks_cluster.name
  principal_arn = each.value
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }

  depends_on = [aws_eks_access_entry.operators]
}

# Sem access entry para a role de CI do repo terraform: ela so faz plan
# (account/main.tf) e nao precisa de kubectl. Antes tinha ClusterAdmin.

# Monólito (repo pos_tech_fiap): CI só edita o próprio namespace
data "aws_iam_role" "github_actions_monolito" {
  name = "github-actions-pos_tech_fiap"
}

resource "aws_eks_access_entry" "monolito" {
  cluster_name  = module.master.eks_cluster.name
  principal_arn = data.aws_iam_role.github_actions_monolito.arn
}

resource "aws_eks_access_policy_association" "monolito_edit" {
  cluster_name  = module.master.eks_cluster.name
  principal_arn = aws_eks_access_entry.monolito.principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy"

  access_scope {
    type       = "namespace"
    namespaces = ["monolito"]
  }
}
