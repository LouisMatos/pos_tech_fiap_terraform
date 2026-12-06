resource "aws_eks_cluster" "eks_cluster" {

  name     = var.cluster_name
  version  = var.k8s_version
  role_arn = aws_iam_role.eks_cluster_role.arn

  vpc_config {

    security_group_ids = [
      aws_security_group.cluster_master_sg.id
    ]

    subnet_ids = [
      var.private_subnet_1a.id,
      var.private_subnet_1c.id
    ]

    # Nodes falam com a API pelo endpoint privado (sem passar pela NAT: NAT
    # instance caindo nao deixa node NotReady). O publico continua para kubectl
    # local e GitHub Actions (runners hospedados nao tem IP fixo).
    endpoint_private_access = true
    endpoint_public_access  = true
    public_access_cidrs     = var.public_access_cidrs
  }

  # Secrets do Kubernetes (credenciais de banco/MQ/webhook) cifrados com KMS
  # proprio, alem da criptografia padrao do etcd. Nao da para remover depois.
  encryption_config {
    provider {
      key_arn = aws_kms_key.eks_secrets.arn
    }
    resources = ["secrets"]
  }

  # Explicito: sem isso a API do EKS tenta habilitar Auto Mode por
  # default, que exige k8s >= 1.29 e usa um modelo de compute diferente
  # do managed node group provisionado em modules/nodes.
  compute_config {
    enabled = false
  }

  # access_entries.tf (operadores e roles do GitHub Actions) exige modo API.
  # Correção do deploy de ago/2026 que tinha se perdido (gotcha 4).
  access_config {
    authentication_mode = "API_AND_CONFIG_MAP"
    # ForceNew: precisa casar com o valor de criação (true), senão recria o cluster.
    bootstrap_cluster_creator_admin_permissions = true
  }

  tags = {
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }

}

resource "aws_kms_key" "eks_secrets" {
  description             = "${var.cluster_name} - envelope encryption dos Secrets do Kubernetes"
  enable_key_rotation     = true
  deletion_window_in_days = 7
}

resource "aws_kms_alias" "eks_secrets" {
  name          = "alias/${var.cluster_name}-eks-secrets"
  target_key_id = aws_kms_key.eks_secrets.key_id
}
