module "network" {
  source = "./modules/network"

  cluster_name = var.cluster_name
  aws_region   = var.aws_region
  nat_type     = var.nat_type
}

module "master" {
  source = "./modules/master"

  cluster_name = var.cluster_name
  aws_region   = var.aws_region
  k8s_version  = var.k8s_version

  cluster_vpc       = module.network.cluster_vpc
  private_subnet_1a = module.network.private_subnet_1a
  private_subnet_1c = module.network.private_subnet_1c

  public_access_cidrs = var.eks_public_access_cidrs
}

module "nodes" {
  source = "./modules/nodes"

  cluster_name = var.cluster_name
  aws_region   = var.aws_region
  k8s_version  = var.k8s_version

  cluster_vpc       = module.network.cluster_vpc
  private_subnet_1a = module.network.private_subnet_1a
  # node_azs_single: 1c recebe a 1a e o modulo deduplica (distinct) -> node group numa AZ so
  private_subnet_1c = var.node_azs_single ? module.network.private_subnet_1a : module.network.private_subnet_1c

  eks_cluster    = module.master.eks_cluster
  eks_cluster_sg = module.master.security_group

  nodes_instances_sizes = var.nodes_instances_sizes
  node_ami_type         = var.node_ami_type
  auto_scale_options    = var.auto_scale_options
}

module "rds_pedido" {
  source = "./modules/rds"

  identifier            = "${var.cluster_name}-pedido"
  engine                = "postgres"
  db_name               = "pedido"
  instance_class        = var.rds_instance_class
  multi_az              = var.rds_multi_az
  deletion_protection   = var.rds_multi_az
  backup_retention_days = var.rds_backup_retention_days
  secret_recovery_days  = local.secret_recovery_days

  cluster_vpc        = module.network.cluster_vpc
  private_subnet_ids = [module.network.private_subnet_1a.id, module.network.private_subnet_1c.id]
  eks_sg_id          = module.master.eks_cluster.vpc_config[0].cluster_security_group_id
  tags               = merge(local.tags, { Name = "${var.cluster_name}-rds-pedido" })
}

module "rds_producao" {
  source = "./modules/rds"

  identifier            = "${var.cluster_name}-producao"
  engine                = "mysql"
  db_name               = "producao"
  instance_class        = var.rds_instance_class
  multi_az              = var.rds_multi_az
  deletion_protection   = var.rds_multi_az
  backup_retention_days = var.rds_backup_retention_days
  secret_recovery_days  = local.secret_recovery_days

  cluster_vpc        = module.network.cluster_vpc
  private_subnet_ids = [module.network.private_subnet_1a.id, module.network.private_subnet_1c.id]
  eks_sg_id          = module.master.eks_cluster.vpc_config[0].cluster_security_group_id
  tags               = merge(local.tags, { Name = "${var.cluster_name}-rds-producao" })
}

module "documentdb_pagamento" {
  source = "./modules/documentdb"
  count  = var.enable_documentdb ? 1 : 0

  identifier     = "${var.cluster_name}-pagamento"
  instance_class = var.documentdb_instance_class
  instance_count = var.documentdb_instance_count

  cluster_vpc        = module.network.cluster_vpc
  private_subnet_ids = [module.network.private_subnet_1a.id, module.network.private_subnet_1c.id]
  eks_sg_id          = module.master.eks_cluster.vpc_config[0].cluster_security_group_id
  tags               = merge(local.tags, { Name = "${var.cluster_name}-documentdb-pagamento" })

  deletion_protection  = local.environment == "prod"
  secret_recovery_days = local.secret_recovery_days
}

module "mq_shared" {
  source = "./modules/mq"
  count  = var.enable_mq ? 1 : 0

  identifier      = "${var.cluster_name}-mq"
  instance_type   = var.mq_instance_type
  deployment_mode = var.mq_deployment_mode

  cluster_vpc        = module.network.cluster_vpc
  private_subnet_ids = [module.network.private_subnet_1a.id, module.network.private_subnet_1c.id]
  eks_sg_id          = module.master.eks_cluster.vpc_config[0].cluster_security_group_id
  tags               = merge(local.tags, { Name = "${var.cluster_name}-mq" })

  secret_recovery_days = local.secret_recovery_days
}

module "irsa_pedido" {
  source = "./modules/irsa"

  service_name      = "pedido"
  cluster_name      = var.cluster_name
  oidc_provider_arn = module.master.oidc_provider_arn
  oidc_provider_url = module.master.oidc_provider_url
  secret_arns       = compact([module.rds_pedido.secret_arn, one(module.mq_shared[*].secret_arn)])
}

module "irsa_pagamento" {
  source = "./modules/irsa"

  service_name          = "pagamento"
  cluster_name          = var.cluster_name
  oidc_provider_arn     = module.master.oidc_provider_arn
  oidc_provider_url     = module.master.oidc_provider_url
  secret_arns           = compact([one(module.documentdb_pagamento[*].secret_arn), one(module.mq_shared[*].secret_arn)])
  enable_secrets_access = var.enable_documentdb || var.enable_mq
}

module "irsa_producao" {
  source = "./modules/irsa"

  service_name      = "producao"
  cluster_name      = var.cluster_name
  oidc_provider_arn = module.master.oidc_provider_arn
  oidc_provider_url = module.master.oidc_provider_url
  secret_arns       = compact([module.rds_producao.secret_arn, one(module.mq_shared[*].secret_arn)])
}


#  private_subnet_1a = module.network.private_subnet_1a
#  private_subnet_1c = module.network.private_subnet_1c
#  cluster_vpc       = module.network.cluster_vpc.id
#  node_group        = module.nodes.node_group_arn
#  cluster_name      = var.cluster_name
#}
