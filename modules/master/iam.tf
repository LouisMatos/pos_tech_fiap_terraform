data "aws_iam_policy_document" "eks_cluster_role" {

  version = "2012-10-17"

  statement {

    actions = [
      "sts:AssumeRole"
    ]

    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }

  }

}

resource "aws_iam_role" "eks_cluster_role" {
  name               = format("%s-eks-cluster-role", var.cluster_name)
  assume_role_policy = data.aws_iam_policy_document.eks_cluster_role.json
}

resource "aws_iam_role_policy_attachment" "eks-cluster-cluster" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.eks_cluster_role.name
}

resource "aws_iam_role_policy_attachment" "eks-cluster-service" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSServicePolicy"
  role       = aws_iam_role.eks_cluster_role.name
}

# AdministratorAccess removido: AmazonEKSClusterPolicy + AmazonEKSServicePolicy
# ja cobrem o que a role do control plane precisa. AdministratorAccess nunca
# foi necessario aqui - provavelmente foi anexado por engano durante setup manual.

# O EKS usa a role do cluster para cifrar/decifrar os Secrets com a chave KMS
data "aws_iam_policy_document" "eks_kms" {
  statement {
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:DescribeKey", "kms:ListGrants", "kms:CreateGrant"]
    resources = [aws_kms_key.eks_secrets.arn]
  }
}

resource "aws_iam_role_policy" "eks_kms" {
  name   = "eks-secrets-kms"
  role   = aws_iam_role.eks_cluster_role.id
  policy = data.aws_iam_policy_document.eks_kms.json
}
