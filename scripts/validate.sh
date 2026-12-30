#!/usr/bin/env bash
# Valida el chart en 4 niveles:
#   1. lint      2. render por entorno      3. casos que DEBEN fallar      4. dry-run contra el clúster (si hay)
# Uso: scripts/validate.sh [ruta-chart]
set -uo pipefail

CHART="${1:-charts/demo-api}"
CONTEXT="${KUBE_CONTEXT:-kind-helm-lab}"
ENVS=(environments/values-*.yaml)
PASS=0; FAIL=0

ok()   { echo "  ✅ $1"; PASS=$((PASS+1)); }
ko()   { echo "  ❌ $1"; FAIL=$((FAIL+1)); }

# Ejecuta un comando que debe terminar OK
expect_ok() {
  local desc="$1"; shift
  if out=$("$@" 2>&1); then ok "$desc"; else ko "$desc"; echo "$out" | sed 's/^/     /' | head -5; fi
}

# Ejecuta un comando que debe FALLAR con un mensaje que contenga $pattern
expect_fail() {
  local desc="$1" pattern="$2"; shift 2
  if out=$("$@" 2>&1); then
    ko "$desc (debía fallar y no falló)"
  elif grep -q "$pattern" <<<"$out"; then
    ok "$desc"
  else
    ko "$desc (falló, pero sin el mensaje esperado: '$pattern')"; echo "$out" | sed 's/^/     /' | head -3
  fi
}

echo "== 1. Lint =="
expect_ok "helm lint (valores por defecto)" helm lint "$CHART" --strict
for f in "${ENVS[@]}"; do
  expect_ok "helm lint -f $f" helm lint "$CHART" -f "$f" --strict
done

echo "== 2. Render por entorno =="
for f in "${ENVS[@]}"; do
  expect_ok "helm template -f $f" helm template t "$CHART" -f "$f"
done
# Comprobaciones de contenido renderizado
render() { helm template t "$CHART" "$@" 2>/dev/null; }
grep -q "kind: HorizontalPodAutoscaler" <(render -f environments/values-prod.yaml) \
  && ok "prod renderiza HPA" || ko "prod debería renderizar HPA"
grep -q "kind: HorizontalPodAutoscaler" <(render -f environments/values-dev.yaml) \
  && ko "dev NO debería renderizar HPA" || ok "dev no renderiza HPA"
grep -q "kind: Secret" <(render -f environments/values-prod.yaml) \
  && ko "prod NO debería crear Secret (usa existingSecret)" || ok "prod usa existingSecret"
grep -qE "^  replicas:" <(render -f environments/values-prod.yaml) \
  && ko "con HPA el Deployment no debe fijar replicas" || ok "con HPA no se fija replicas"
grep -q "checksum/config" <(render) && ok "Deployment tiene checksum/config" || ko "falta checksum/config"
grep -q 'image: "demo-api:2.0.0"' <(render --set image.tag=2.0.0) \
  && ok "image.tag sobreescribe appVersion" || ko "image.tag no se aplica"

echo "== 3. Casos que deben fallar =="
expect_fail "schema: environment inválido"   "value must be one of" helm template t "$CHART" --set config.environment=qa
expect_fail "schema: replicaCount negativo"  "minimum"              helm template t "$CHART" --set replicaCount=-1
expect_fail "schema: service.type inválido"  "value must be one of" helm template t "$CHART" --set service.type=Foo
expect_fail "required: apiKey vacío"         "obligatorio"          helm template t "$CHART" --set secret.apiKey=""
expect_fail "fail: minReplicas > maxReplicas" "no puede ser mayor"  helm template t "$CHART" --set autoscaling.enabled=true --set autoscaling.minReplicas=9

echo "== 4. Validación contra el API server ($CONTEXT) =="
if kubectl --context "$CONTEXT" version --request-timeout=3s >/dev/null 2>&1; then
  for f in "${ENVS[@]}"; do
    expect_ok "dry-run=server -f $f" helm --kube-context "$CONTEXT" install dryrun-check "$CHART" -n default -f "$f" --dry-run=server
  done
else
  echo "  ⏭️  sin clúster accesible, se omite"
fi

if command -v kubeconform >/dev/null; then
  for f in "${ENVS[@]}"; do
    expect_ok "kubeconform -f $f" bash -c "helm template t '$CHART' -f '$f' | kubeconform -strict -summary -ignore-missing-schemas"
  done
else
  echo "  ⏭️  kubeconform no instalado (brew install kubeconform), se omite"
fi

echo
echo "Resultado: $PASS OK, $FAIL fallos"
[ "$FAIL" -eq 0 ]
