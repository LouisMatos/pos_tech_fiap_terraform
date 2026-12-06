#!/usr/bin/env bash
# Sobe os 3 serviços (pedido, pagamento, producao) no EKS dev, sem depender do CI.
# Pré-requisito: scripts/deploy-dev-fresh-account.sh terminou (cluster, RDS, LBC,
# scripts/outputs-dev.json).
#
# Etapas: build/push das imagens -> secrets k8s -> RabbitMQ -> overlay dev de cada
# serviço (cópia temporária, o repo não é alterado) -> rollout -> ALB interno ->
# rotas do API Gateway (lambda_terraform com o ARN do ALB) -> smoke pelo API Gateway.
#
# Uso:
#   ./scripts/deploy-services-dev.sh
#
# Variáveis de ambiente:
#   IMAGE_PLATFORM  plataforma das imagens, default linux/arm64 (casar com node_ami_type)
#   DEPLOY_MONOLITO 1 (default) sobe também o monólito, no fim; 0 pula. Falha do
#                   monólito não derruba o resultado dos 3 serviços (rc próprio).

set -euo pipefail

# A região default da máquina pode ser sa-east-1; toda a infra é us-east-1.
export AWS_DEFAULT_REGION=us-east-1
REGION="${AWS_DEFAULT_REGION}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TERRAFORM_REPO="$(cd "${SCRIPT_DIR}/.." && pwd)"
WORKSPACE="$(cd "${TERRAFORM_REPO}/.." && pwd)"
LAMBDA_TF_REPO="${WORKSPACE}/pos_tech_fiap_lambda_terraform"
OUTPUTS_FILE="${SCRIPT_DIR}/outputs-dev.json"
IMAGE_PLATFORM="${IMAGE_PLATFORM:-linux/arm64}"
DEPLOY_MONOLITO="${DEPLOY_MONOLITO:-1}"
ENVIRONMENT=dev
NAMESPACE=default
SERVICES="pedido pagamento producao"

# CPF válido de teste (dígitos verificadores corretos) pro POST /jwt.
SMOKE_CPF="52998224725"

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$1"; }
warn() { printf '\n\033[1;33m!! %s\033[0m\n' "$1"; }
die() { printf '\n\033[1;31mERRO: %s\033[0m\n' "$1" >&2; exit 1; }

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "${TMP_ROOT}"' EXIT

# --- 1. Preflight -----------------------------------------------------------
log "Preflight"

for tool in aws kubectl docker jq openssl curl git terraform; do
  command -v "${tool}" >/dev/null 2>&1 || die "${tool} não encontrado."
done
[ -f "${OUTPUTS_FILE}" ] || die "${OUTPUTS_FILE} não existe. Rode scripts/deploy-dev-fresh-account.sh primeiro."

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)" || die "Credenciais AWS inválidas."
ECR_REGISTRY="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"
CLUSTER_NAME="$(jq -r '.terraform.eks_cluster_name.value' "${OUTPUTS_FILE}")"

aws eks update-kubeconfig --region "${REGION}" --name "${CLUSTER_NAME}" >/dev/null
echo "Conta ${ACCOUNT_ID}, cluster ${CLUSTER_NAME}, plataforma ${IMAGE_PLATFORM}"

# --- 2. Build e push das imagens --------------------------------------------
log "Build e push das imagens (${IMAGE_PLATFORM})"

aws ecr get-login-password --region "${REGION}" \
  | docker login --username AWS --password-stdin "${ECR_REGISTRY}"

build_push() { # diretório do repo, repositório ECR, chave do arquivo de tag
  local repo="$1" image="$2" key="$3" tag
  [ -d "${repo}" ] || die "Repo ${repo} não encontrado."

  # Tag sha-<sha>. O ECR é IMMUTABLE: working tree sujo ganha sufixo -d<ts>,
  # senão a tag colide com a imagem já publicada do mesmo commit.
  tag="sha-$(git -C "${repo}" rev-parse --short HEAD)"
  if [ -n "$(git -C "${repo}" status --porcelain)" ]; then
    tag="${tag}-d$(date +%Y%m%d%H%M%S)"
  fi
  echo "${tag}" >"${TMP_ROOT}/${key}.tag"

  if aws ecr describe-images --region "${REGION}" --repository-name "${image}" \
    --image-ids "imageTag=${tag}" >/dev/null 2>&1; then
    echo "${image}:${tag} já existe no ECR, pulando build."
  else
    docker buildx build --platform "${IMAGE_PLATFORM}" \
      -t "${ECR_REGISTRY}/${image}:${tag}" --push "${repo}"
  fi
}

for svc in ${SERVICES}; do
  build_push "${WORKSPACE}/pos_tech_fiap_${svc}" "jlapp-${svc}" "${svc}"
done
if [ "${DEPLOY_MONOLITO}" = "1" ]; then
  build_push "${WORKSPACE}/pos_tech_fiap" "jlapp-monolith" "monolito"
fi

# --- 3. Secrets k8s -----------------------------------------------------------
log "Secrets k8s"

# create + apply: idempotente (create sozinho falha se o secret já existe).
apply_secret() { # nome, args de 'kubectl create secret generic'...
  local name="$1"
  shift
  kubectl create secret generic "${name}" -n "${NAMESPACE}" "$@" --dry-run=client -o yaml \
    | kubectl apply -f -
}

# Valor de uma chave de secret existente; vazio se o secret não existe.
secret_value() { # nome, chave
  kubectl get secret "$1" -n "${NAMESPACE}" -o "jsonpath={.data.$2}" 2>/dev/null | base64 -d 2>/dev/null || true
}

# Bancos (RDS): credenciais vêm do Secrets Manager criado pelo Terraform.
# As RDS recusam conexão sem TLS (parameter group): a URL pede TLS explicitamente.
db_secret() { # serviço, esquema jdbc, parâmetro de TLS do driver
  local svc="$1" scheme="$2" tls="$3" json
  json="$(aws secretsmanager get-secret-value --region "${REGION}" \
    --secret-id "jlapp-cluster-${ENVIRONMENT}-${svc}-db-credentials" \
    --query SecretString --output text)"
  apply_secret "${svc}-db-secret" \
    --from-literal=url="jdbc:${scheme}://$(echo "${json}" | jq -r .host):$(echo "${json}" | jq -r .port)/$(echo "${json}" | jq -r .dbname)?${tls}" \
    --from-literal=username="$(echo "${json}" | jq -r .username)" \
    --from-literal=password="$(echo "${json}" | jq -r .password)"
}
db_secret pedido postgresql "sslmode=require"
db_secret producao mysql "sslMode=REQUIRED"

# RabbitMQ: senha gerada uma vez e reaproveitada (o broker já inicializou com ela).
MQ_USER="jlapp"
MQ_PASS="$(secret_value rabbitmq-credentials password)"
[ -n "${MQ_PASS}" ] || MQ_PASS="$(openssl rand -hex 16)"
apply_secret rabbitmq-credentials --from-literal=username="${MQ_USER}" --from-literal=password="${MQ_PASS}"
apply_secret shared-mq-secret \
  --from-literal=host=rabbitmq --from-literal=port=5672 \
  --from-literal=username="${MQ_USER}" --from-literal=password="${MQ_PASS}"

# MongoDB do pagamento (StatefulSet do overlay dev): mesma regra, não regerar a senha.
MONGO_USER="root"
MONGO_PASS="$(secret_value mongo-creds password)"
[ -n "${MONGO_PASS}" ] || MONGO_PASS="$(openssl rand -hex 16)"
apply_secret mongo-creds --from-literal=username="${MONGO_USER}" --from-literal=password="${MONGO_PASS}"
apply_secret pagamento-db-secret \
  --from-literal=uri="mongodb://${MONGO_USER}:${MONGO_PASS}@mongodb-0.mongodb.${NAMESPACE}.svc.cluster.local:27017/jlapp-pagamento?authSource=admin"

# Webhook do pagamento: segredo do HMAC gerado pelo Terraform (webhook.tf).
WEBHOOK_SECRET="$(aws secretsmanager get-secret-value --region "${REGION}" \
  --secret-id "jlapp-webhook-secret-${ENVIRONMENT}" --query SecretString --output text)"
apply_secret pagamento-webhook-secret --from-literal=secret="${WEBHOOK_SECRET}"

# --- 4. RabbitMQ ---------------------------------------------------------------
log "RabbitMQ (StatefulSet)"

kubectl apply -n "${NAMESPACE}" -f "${TERRAFORM_REPO}/k8s-bootstrap/dev/rabbitmq.yaml"
kubectl rollout status statefulset/rabbitmq -n "${NAMESPACE}" --timeout=300s

# --- 5. Serviços -----------------------------------------------------------------
for svc in ${SERVICES}; do
  log "Deploy: ${svc}"

  repo="${WORKSPACE}/pos_tech_fiap_${svc}"
  tag="$(cat "${TMP_ROOT}/${svc}.tag")"
  role_arn="$(jq -r --arg k "irsa_${svc}_role_arn" '.terraform[$k].value' "${OUTPUTS_FILE}")"
  [ -n "${role_arn}" ] && [ "${role_arn}" != "null" ] || die "Output irsa_${svc}_role_arn ausente em ${OUTPUTS_FILE}."

  # Copia k8s/ inteiro (o overlay referencia ../../base) e edita só a cópia.
  work="${TMP_ROOT}/${svc}"
  mkdir -p "${work}"
  cp -R "${repo}/k8s" "${work}/k8s"
  overlay="${work}/k8s/overlays/${ENVIRONMENT}"

  sed "s#REPLACE_IRSA_ROLE_ARN#${role_arn}#" "${overlay}/service-account-patch.yaml" >"${overlay}/service-account-patch.yaml.new"
  mv "${overlay}/service-account-patch.yaml.new" "${overlay}/service-account-patch.yaml"

  cat >>"${overlay}/kustomization.yaml" <<EOF

images:
  - name: jlapp-${svc}
    newName: ${ECR_REGISTRY}/jlapp-${svc}
    newTag: ${tag}
EOF

  kubectl apply -k "${overlay}"
done

# Aplica os 3 antes de esperar: com maxSurge 0 e nodes no limite de memória, o
# rollout de um serviço só cabe depois que os outros liberam o request antigo.
for svc in ${SERVICES}; do
  kubectl rollout status "deployment/jlapp-${svc}-deployment" -n "${NAMESPACE}" --timeout=300s
done

# --- 6. Hostname do ALB (polling) --------------------------------------------------
# Não usar 'kubectl wait' em condition do Ingress: o LBC 2.13 não seta a condição
# Programmed e o wait trava. O sinal confiável é o hostname em .status.loadBalancer.
log "Aguardando o hostname do ALB interno (até 10 min)"

ALB_HOST=""
for _ in $(seq 1 60); do
  ALB_HOST="$(kubectl get ingress jlapp-pedido-ingress -n "${NAMESPACE}" \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
  [ -n "${ALB_HOST}" ] && break
  sleep 10
done
[ -n "${ALB_HOST}" ] || die "ALB sem hostname após 10 min (veja: kubectl describe ingress jlapp-pedido-ingress; logs do aws-load-balancer-controller)."
echo "ALB interno: ${ALB_HOST}"

# --- 7. Rotas /api/v1/* no API Gateway ---------------------------------------------
# O ALB é interno: de fora só se chega pelo API Gateway (VPC Link v2). O
# lambda_terraform acha o ALB por tag; o *.auto.tfvars é lido por qualquer apply
# seguinte (inclusive reexecução do deploy-dev-fresh-account.sh), então as rotas
# não somem. O destroy apaga o arquivo.
log "API Gateway: rotas dos serviços via VPC Link v2"

cat >"${LAMBDA_TF_REPO}/alb.auto.tfvars" <<EOF
# Gerado por pos_tech_fiap_terraform/scripts/deploy-services-dev.sh (ALB interno já existe)
eks_routes_enabled = true
EOF
(cd "${LAMBDA_TF_REPO}" \
  && terraform init -input=false >/dev/null \
  && terraform apply -input=false -auto-approve -var-file="envs/${ENVIRONMENT}.tfvars")
API_URL="$(terraform -chdir="${LAMBDA_TF_REPO}" output -raw main_url)"
STAFF_KEY="$(terraform -chdir="${LAMBDA_TF_REPO}" output -raw staff_api_key)"

# --- 8. Smoke (pelo API Gateway) ------------------------------------------------------
log "Smoke test"

# DNS do ALB, registro dos targets e VPC Link demoram um pouco: tenta por até
# ~5 min até o código esperado.
smoke() { # código esperado, método, url, [args extras do curl...]
  local expected="$1" method="$2" url="$3" code=000
  shift 3
  for _ in $(seq 1 30); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -X "${method}" "$@" "${url}" || true)"
    [ "${code}" = "${expected}" ] && break
    sleep 10
  done
  echo "${method} ${url} -> HTTP ${code} (esperado ${expected})"
  [ "${code}" = "${expected}" ]
}

SMOKE_FAILED=0
JSON_HEADER=(-H 'Content-Type: application/json')
TOKEN="$(curl -s --max-time 15 -X POST "${JSON_HEADER[@]}" -d "{\"cpf\":\"${SMOKE_CPF}\"}" \
  "${API_URL}/jwt" | jq -r '.token // empty')"
[ -n "${TOKEN}" ] || { warn "POST /jwt não devolveu token."; SMOKE_FAILED=1; }

# Totem (JWT), staff (API key) e o que a borda tem que barrar.
smoke 200 GET "${API_URL}/api/v1/produtos" -H "Authorization: Bearer ${TOKEN}" || SMOKE_FAILED=1
smoke 401 GET "${API_URL}/api/v1/produtos" || SMOKE_FAILED=1
smoke 200 GET "${API_URL}/api/v1/pedidos" -H "x-api-key: ${STAFF_KEY}" || SMOKE_FAILED=1
smoke 403 GET "${API_URL}/api/v1/pedidos" -H "Authorization: Bearer ${TOKEN}" || SMOKE_FAILED=1


# Webhook: evento que o pagamento aceita e ignora (tipo_evento desconhecido), assinado
# com o HMAC; sem assinatura o próprio serviço devolve 401.
WEBHOOK_BODY='{"id_notificacao":"smoke","tipo_evento":"smoke_test","data_evento":"","id_webhook":"smoke","data":{}}'
SIG="$(printf '%s' "${WEBHOOK_BODY}" | openssl dgst -sha256 -hmac "${WEBHOOK_SECRET}" | awk '{print $NF}')"
smoke 202 POST "${API_URL}/api/v1/webhook" "${JSON_HEADER[@]}" -H "X-Webhook-Signature: ${SIG}" \
  -d "${WEBHOOK_BODY}" || SMOKE_FAILED=1
smoke 401 POST "${API_URL}/api/v1/webhook" "${JSON_HEADER[@]}" -d "${WEBHOOK_BODY}" || SMOKE_FAILED=1

# --- 9. Monólito (opcional, por último) ------------------------------------------------
# Por último e isolado: o dev já roda perto do limite de RAM. Se o monólito não
# couber (Pending) ou falhar, os 3 serviços já foram validados acima.
deploy_monolito() {
  kubectl apply -f "${TERRAFORM_REPO}/k8s-bootstrap/namespace-monolito.yaml" || return 1
  # Senha gerada uma vez: regerar quebraria o Postgres já inicializado.
  kubectl get secret monolito-db-secret -n monolito >/dev/null 2>&1 \
    || kubectl create secret generic monolito-db-secret -n monolito \
      --from-literal=username=jlapp --from-literal=password="$(openssl rand -hex 16)" \
    || return 1

  local work="${TMP_ROOT}/monolito"
  mkdir -p "${work}"
  cp -R "${WORKSPACE}/pos_tech_fiap/k8s" "${work}/k8s"
  cat >>"${work}/k8s/overlays/${ENVIRONMENT}/kustomization.yaml" <<EOF

images:
  - name: jlapp-monolith
    newName: ${ECR_REGISTRY}/jlapp-monolith
    newTag: $(cat "${TMP_ROOT}/monolito.tag")
EOF
  kubectl apply -k "${work}/k8s/overlays/${ENVIRONMENT}" \
    && kubectl rollout status statefulset/postgres -n monolito --timeout=300s \
    && kubectl rollout status deployment/jlapp-deployment -n monolito --timeout=300s \
    && smoke 200 GET "${API_URL}/legado/produtos" -H "x-api-key: ${STAFF_KEY}" \
    && smoke 403 GET "${API_URL}/legado/produtos"
}

MONOLITO_RC="pulado"
if [ "${DEPLOY_MONOLITO}" = "1" ]; then
  log "Deploy: monólito (namespace monolito)"
  if deploy_monolito; then
    MONOLITO_RC=0
  else
    MONOLITO_RC=1
    warn "Monólito não subiu (Pending por memória? kubectl get pods -n monolito). Os 3 serviços seguem válidos."
  fi
fi

log "Deploy dos serviços concluído (smoke rc=${SMOKE_FAILED}, monólito rc=${MONOLITO_RC})"
echo "API Gateway: ${API_URL}"
echo "ALB interno: ${ALB_HOST} (só de dentro da VPC)"
echo "API key    : terraform -chdir=${LAMBDA_TF_REPO} output -raw staff_api_key"
echo "Imagens    : $(for svc in ${SERVICES}; do printf '%s:%s ' "${svc}" "$(cat "${TMP_ROOT}/${svc}.tag")"; done)"
echo "Quando terminar: ./scripts/destroy-dev-fresh-account.sh"
exit "${SMOKE_FAILED}"
