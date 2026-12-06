resource "random_password" "this" {
  length  = 24
  special = false
}

resource "aws_db_subnet_group" "this" {
  name       = "${var.identifier}-subnet-group"
  subnet_ids = var.private_subnet_ids
}

resource "aws_security_group" "this" {
  name        = "${var.identifier}-sg"
  description = "Permite acesso ao RDS ${var.identifier} apenas a partir do EKS"
  vpc_id      = var.cluster_vpc.id

  ingress {
    from_port       = var.engine == "postgres" ? 5432 : 3306
    to_port         = var.engine == "postgres" ? 5432 : 3306
    protocol        = "tcp"
    security_groups = [var.eks_sg_id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Familia do parameter group do engine/versao em uso (engine_version null = default da AWS)
data "aws_rds_engine_version" "this" {
  engine       = var.engine
  version      = var.engine_version
  default_only = true # com version null, pega a versão default (a mesma que a instância usa ao ser criada)
}

# Conexao sem TLS recusada no servidor (postgres: rds.force_ssl; mysql: require_secure_transport)
resource "aws_db_parameter_group" "this" {
  name   = "${var.identifier}-tls"
  family = data.aws_rds_engine_version.this.parameter_group_family

  parameter {
    name  = var.engine == "postgres" ? "rds.force_ssl" : "require_secure_transport"
    value = "1"
  }

  tags = var.tags
}

resource "aws_db_instance" "this" {
  identifier                = var.identifier
  engine                    = var.engine
  engine_version            = var.engine_version
  instance_class            = var.instance_class
  allocated_storage         = var.allocated_storage
  storage_type              = "gp3" # mesmo preco do gp2 em 20 GiB, com 3000 IOPS de base
  backup_retention_period   = var.backup_retention_days
  multi_az                  = var.multi_az
  deletion_protection       = var.deletion_protection
  db_name                   = var.db_name
  username                  = var.username
  password                  = random_password.this.result
  db_subnet_group_name      = aws_db_subnet_group.this.name
  vpc_security_group_ids    = [aws_security_group.this.id]
  skip_final_snapshot       = !var.deletion_protection
  final_snapshot_identifier = var.deletion_protection ? "${var.identifier}-final" : null
  parameter_group_name      = aws_db_parameter_group.this.name
  publicly_accessible       = false
  storage_encrypted         = true
  tags                      = var.tags
}

resource "aws_secretsmanager_secret" "this" {
  name                    = "${var.identifier}-db-credentials"
  recovery_window_in_days = var.secret_recovery_days # 0 no dev (destroy+redeploy com o mesmo nome)
}

resource "aws_secretsmanager_secret_version" "this" {
  secret_id = aws_secretsmanager_secret.this.id
  secret_string = jsonencode({
    engine   = var.engine
    host     = aws_db_instance.this.address
    port     = aws_db_instance.this.port
    dbname   = var.db_name
    username = var.username
    password = random_password.this.result
  })
}
