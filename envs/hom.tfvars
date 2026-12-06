cluster_name = "jlapp-cluster-hom"
aws_region   = "us-east-1"
k8s_version  = "1.35" # CONFIRME via `aws eks describe-cluster-versions` (aws-cli >= 2.19) antes de aplicar

nodes_instances_sizes = ["t4g.small"]

# 1 node t3.small nao comportava 3 servicos (384Mi cada) + coredns + LBC
auto_scale_options = {
  min     = 2
  max     = 3
  desired = 2
}

rds_instance_class        = "db.t4g.micro"
rds_multi_az              = false
documentdb_instance_class = "db.t4g.medium"
documentdb_instance_count = 1
mq_instance_type          = "mq.m7g.medium" # mq.t3.micro nao cria broker novo; medium = teste (AWS)
mq_deployment_mode        = "SINGLE_INSTANCE"

# Graviton (arm64): imagens dos servicos sao publicadas so em arm64 (runner ubuntu-24.04-arm)
node_ami_type = "AL2023_ARM_64_STANDARD"
nat_type      = "instance" # sem HA; hom tolera
