cluster_name = "jlapp-cluster-prod"
aws_region   = "us-east-1"
k8s_version  = "1.35" # CONFIRME via `aws eks describe-cluster-versions` (aws-cli >= 2.19) antes de aplicar

nodes_instances_sizes = ["t4g.medium"] # ~2.3Gi de requests (3 svc x 2 replicas x 384Mi)

auto_scale_options = {
  min     = 2
  max     = 4
  desired = 2
}

rds_instance_class        = "db.t4g.small"
rds_multi_az              = true
documentdb_instance_class = "db.t4g.medium"
documentdb_instance_count = 1
mq_instance_type          = "mq.m7g.large" # AWS: large ou maior para producao
mq_deployment_mode        = "SINGLE_INSTANCE"

# Graviton (arm64): imagens dos servicos sao publicadas so em arm64 (runner ubuntu-24.04-arm)
node_ami_type             = "AL2023_ARM_64_STANDARD"
rds_backup_retention_days = 7
