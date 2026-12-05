# cd account && terraform init -backend-config=../envs/account-backend.hcl
# Bucket/tabela criados pelo bootstrap/ (aplicado manualmente uma unica vez).
bucket         = "postechfiap-tfstate-<account-id>"
key            = "pos_tech_fiap_terraform/account/terraform.tfstate"
region         = "us-east-1"
dynamodb_table = "postechfiap-tfstate-lock"
encrypt        = true
