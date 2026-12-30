# Guía 3: soluciones

Anterior: [Guía 2: validaciones y ejercicios](02-validaciones-y-ejercicios.md)

> Las soluciones E10–E13 se validaron con `helm lint --strict`, `helm template` y `kubeconform`. E14–E16 se presentan como guía y no se ejecutaron.

---

## Nivel 1

**E1.**
```bash
helm get values demo-api -n demo-dev            # 1. lo pasado con -f / --set
helm get manifest demo-api -n demo-dev | grep '^kind:' | sort | uniq -c    # 2.
kubectl get secret -n demo-dev -l owner=helm    # 3. un Secret por revisión
helm history demo-api -n demo-dev
```
El Job de migración y el Pod de test **no** aparecen en `get manifest`, porque son hooks: se consultan con `helm get hooks`.

**E2.** `--set` siempre tiene prioridad sobre `-f`, sin importar el orden en la línea de comandos. El orden solo importa **entre varios `-f`** (gana el último) y entre varios `--set`.

**E3.** Helm nunca reescribe el historial: un rollback aplica el manifiesto de la revisión N como una revisión **nueva** (N+k), con descripción `Rollback to N`. Así queda trazado quién cambió qué y cuándo.

**E4.** Sin `checksum/config`, el ConfigMap se actualiza pero el pod template del Deployment no cambia, así que no hay rollout y las variables de entorno del proceso son las viejas (solo se leen al arrancar el contenedor).

## Nivel 2

**E5.** El release queda `failed`. La API sigue respondiendo porque `maxUnavailable: 0` mantiene el pod viejo hasta que el nuevo esté *Ready*, y el nuevo nunca lo está (`ErrImageNeverPull` en kind, `ImagePullBackOff` con un registry).
Diagnóstico: `kubectl get pods`, `kubectl describe pod <nuevo>`. Recuperación: `make rollback`.

**E6.** Falla la **readinessProbe** (`/readyz` devuelve 503 durante 60 s), y `--wait` espera a que el Deployment esté disponible. Con un timeout de 2 minutos el upgrade terminaría bien. Con `--rollback-on-failure` aparece una revisión `failed` seguida de una `Rollback to N` automática.

**E7.** `kubectl describe pod` muestra `Error: secret "demo-api-prod-credentials" not found` (`CreateContainerConfigError`). Recuperación sin desinstalar: crear el Secret y repetir `make install ENV=prod`. El kubelet también reintenta solo, así que a veces basta con crear el Secret.

**E8.** `Error: UPGRADE FAILED: another operation (install/upgrade/rollback) is in progress`. El release quedó en `pending-upgrade`. Desbloqueo: `helm history` para ver la última revisión `deployed` y `helm rollback demo-api <esa-revisión>`.

**E9.** `spec.selector` de un Deployment es inmutable: `Deployment.apps "demo-api" is invalid: spec.selector: ... field is immutable`. Si el cambio fuera intencional, exigiría borrar y recrear el Deployment (con downtime) en cada instalación existente: es un cambio incompatible y, por tanto, versión **major**.

## Nivel 3

### E10. extraEnv

`values.yaml`:
```yaml
extraEnv: []
```
`templates/deployment.yaml`, debajo de la variable `PORT`:
```yaml
          env:
            - name: PORT
              value: {{ .Values.containerPort | quote }}
            {{- with .Values.extraEnv }}
            {{- toYaml . | nindent 12 }}
            {{- end }}
```
Schema (opcional):
```json
"extraEnv": { "type": "array", "items": { "type": "object", "required": ["name"] } }
```

### E11. NetworkPolicy

`values.yaml`: `networkPolicy: { enabled: false }`

`templates/networkpolicy.yaml`:
```yaml
{{- if .Values.networkPolicy.enabled }}
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: {{ include "demo-api.fullname" . }}
  labels:
    {{- include "demo-api.labels" . | nindent 4 }}
spec:
  podSelector:
    matchLabels:
      {{- include "demo-api.selectorLabels" . | nindent 6 }}
  policyTypes: ["Ingress"]
  ingress:
    - from:
        - podSelector: {}          # cualquier pod del MISMO namespace
      ports:
        - port: http
          protocol: TCP
{{- end }}
```

### E12. Hook post-upgrade de verificación

`values.yaml`: `verifyHook: { enabled: false }`

`templates/verify-hook.yaml`:
```yaml
{{- if .Values.verifyHook.enabled }}
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ include "demo-api.fullname" . }}-verify
  labels:
    {{- include "demo-api.labels" . | nindent 4 }}
  annotations:
    "helm.sh/hook": post-install,post-upgrade
    "helm.sh/hook-weight": "10"
    "helm.sh/hook-delete-policy": before-hook-creation,hook-succeeded
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      securityContext:
        {{- toYaml .Values.podSecurityContext | nindent 8 }}
      containers:
        - name: verify
          image: busybox:1.36
          securityContext:
            {{- toYaml .Values.securityContext | nindent 12 }}
          command: ["sh", "-c"]
          args:
            - |
              EXPECTED='"version":"{{ include "demo-api.imageTag" . }}"'
              BODY=$(wget -qO- http://{{ include "demo-api.fullname" . }}:{{ .Values.service.port }}/version) || exit 1
              echo "$BODY"
              echo "$BODY" | grep -q "$EXPECTED" || { echo "Versión inesperada, se esperaba $EXPECTED"; exit 1; }
{{- end }}
```
Importante: los hooks `post-*` solo esperan a que los recursos estén listos si el upgrade se lanza con `--wait`. Sin `--wait`, el hook puede ejecutarse contra los pods viejos.

### E13. ServiceMonitor condicionado a la CRD

`values.yaml`:
```yaml
metrics:
  serviceMonitor:
    enabled: false
    interval: 30s
```
`templates/servicemonitor.yaml`:
```yaml
{{- if and .Values.metrics.serviceMonitor.enabled (.Capabilities.APIVersions.Has "monitoring.coreos.com/v1") }}
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: {{ include "demo-api.fullname" . }}
  labels:
    {{- include "demo-api.labels" . | nindent 4 }}
spec:
  selector:
    matchLabels:
      {{- include "demo-api.selectorLabels" . | nindent 6 }}
  endpoints:
    - port: http
      path: /metrics
      interval: {{ .Values.metrics.serviceMonitor.interval }}
{{- end }}
```
Así el chart se puede instalar en clústeres **sin** Prometheus Operator sin fallar por `no matches for kind ServiceMonitor`.

### E14. helm-unittest (guía, no ejecutada)

`charts/demo-api/tests/hpa_test.yaml`:
```yaml
suite: autoscaling
templates:
  - templates/hpa.yaml
  - templates/deployment.yaml
tests:
  - it: no crea HPA por defecto
    template: templates/hpa.yaml
    asserts:
      - hasDocuments: { count: 0 }
  - it: crea HPA cuando autoscaling.enabled
    template: templates/hpa.yaml
    set: { autoscaling.enabled: true }
    asserts:
      - isKind: { of: HorizontalPodAutoscaler }
  - it: con HPA el Deployment no fija replicas
    template: templates/deployment.yaml
    set: { autoscaling.enabled: true }
    asserts:
      - notExists: { path: spec.replicas }
```
Los tests que usan `include` con checksums necesitan listar también `configmap.yaml` y `secret.yaml` en `templates:`.

### E15. Library chart (guía)

1. `helm create charts/common`, borrar `templates/*` excepto `_helpers.tpl` y poner `type: library` en su `Chart.yaml`.
2. Renombrar los `define` a `common.fullname`, `common.labels`, etc.
3. En `charts/demo-api/Chart.yaml`:
   ```yaml
   dependencies:
     - name: common
       version: 0.1.0
       repository: file://../common
   ```
4. `helm dependency update charts/demo-api` y sustituir los `include "demo-api.*"` por `include "common.*"`.
5. Verificar que el diff de `helm template` antes y después esté vacío.

### E16. GitOps con Flux (guía)

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata: { name: helm-lab, namespace: flux-system }
spec:
  interval: 1m
  url: https://<su-repo>.git
  ref: { branch: main }
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata: { name: demo-api, namespace: demo-dev }
spec:
  interval: 5m
  chart:
    spec:
      chart: ./charts/demo-api
      sourceRef: { kind: GitRepository, name: helm-lab, namespace: flux-system }
  valuesFiles:
    - ./environments/values-dev.yaml
```

## Respuestas teóricas

1. `template` renderiza en local sin contactar al clúster. `--dry-run=server` envía los manifiestos al API server, que ejecuta validación y admission sin persistir nada.
2. El `values.yaml` acaba en Git y en el Secret del release. Alternativas: `existingSecret`, External Secrets Operator, Sealed Secrets, SOPS (helm-secrets) o CSI Secrets Store.
3. Los hooks no forman parte del release: `helm uninstall` no los borra (salvo que se ejecuten como `pre/post-delete`). Por eso conviene poner una `hook-delete-policy`.
4. `lookup` lee recursos existentes del clúster (por ejemplo, para reutilizar una contraseña ya generada). En `helm template` y en `--dry-run=client` no hay conexión, así que devuelve vacío.
5. `--reuse-values` reutiliza los valores del release e **ignora los defaults nuevos** del chart. `--reset-then-reuse-values` parte de los defaults del chart nuevo y aplica encima los valores del release.
6. Cada upgrade devolvería las réplicas al valor fijo, peleando con el HPA y provocando escalados bruscos.
7. Se reutiliza la infraestructura de registries de imágenes (autenticación, replicación, firma con cosign) y no hay que mantener un `index.yaml`.
8. Desinstala los recursos pero conserva los Secrets de historial: `helm history` sigue funcionando y se puede hacer `helm rollback` para restaurar.
