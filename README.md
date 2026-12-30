# Laboratorio: construcción y gestión de Helm charts

Ejercicio práctico para construir un Helm chart desde cero, desplegarlo en Kubernetes local (kind) y gestionar su ciclo de vida completo: install, upgrade, rollback, tests, entornos y empaquetado.

## Documentación

| Guía | Contenido |
|---|---|
| [01: construir un chart desde cero](docs/01-construir-chart-desde-cero.md) | Paso a paso y el porqué de cada pieza del chart |
| [02: validaciones y ejercicios](docs/02-validaciones-y-ejercicios.md) | Estrategia de validación por capas y ejercicios E1–E16 |
| [03: soluciones](docs/03-soluciones.md) | Soluciones de los ejercicios y respuestas teóricas |

Validación automatizada del chart: `make validate` (ver [scripts/validate.sh](scripts/validate.sh)).

## Objetivos

Al terminar, el participante debe poder:

1. Explicar la estructura de un chart y para qué sirve cada archivo.
2. Parametrizar manifiestos con `values.yaml`, helpers (`_helpers.tpl`) y funciones de plantilla.
3. Validar un chart antes de desplegarlo (`lint`, `template`, `values.schema.json`, `required`, `fail`).
4. Gestionar releases: install, upgrade, history, rollback, uninstall.
5. Usar hooks (migraciones) y `helm test`.
6. Separar la configuración por entorno sin duplicar manifiestos.
7. Diagnosticar un despliegue fallido y recuperarlo.

## Requisitos

| Herramienta | Versión probada |
|---|---|
| Docker (Rancher Desktop / Docker Desktop) | 29.x |
| kind | 0.33 |
| kubectl | 1.35 |
| Helm | **4.2** (los comandos también funcionan en Helm 3, salvo los indicados) |

## Estructura

```
.
├── app/                       # API de prueba (Go, sin dependencias)
│   ├── main.go
│   └── Dockerfile             # imagen distroless, usuario no-root
├── charts/demo-api/           # EL CHART
│   ├── Chart.yaml             # metadatos: version (chart) y appVersion (app)
│   ├── values.yaml            # valores por defecto
│   ├── values.schema.json     # validación de tipos/valores permitidos
│   └── templates/
│       ├── _helpers.tpl       # nombres y labels reutilizables
│       ├── configmap.yaml     # config no sensible -> variables de entorno
│       ├── secret.yaml        # config sensible (o existingSecret)
│       ├── deployment.yaml    # checksums para reiniciar pods al cambiar config
│       ├── service.yaml
│       ├── ingress.yaml       # opcional (ingress.enabled)
│       ├── hpa.yaml           # opcional (autoscaling.enabled)
│       ├── pdb.yaml           # opcional (podDisruptionBudget.enabled)
│       ├── serviceaccount.yaml
│       ├── migration-job.yaml # hook pre-install / pre-upgrade
│       ├── NOTES.txt          # mensaje tras instalar
│       └── tests/test-connection.yaml   # helm test
├── environments/
│   ├── values-dev.yaml        # 1 réplica, debug, NodePort -> localhost:8080
│   └── values-prod.yaml       # HPA, PDB, anti-affinity, Secret externo
├── kind/cluster.yaml          # 1 control-plane + 2 workers
└── Makefile                   # atajos (make help)
```

### La API de prueba

| Endpoint | Uso en el ejercicio |
|---|---|
| `GET /healthz` | livenessProbe |
| `GET /readyz` | readinessProbe (devuelve 503 durante `STARTUP_DELAY_SECONDS`) |
| `GET /version` | ver qué versión y qué pod responden (upgrades y rollbacks) |
| `GET /api/config` | ver la configuración efectiva que inyectó el chart |
| `GET/POST /api/items` | CRUD en memoria |
| `GET /metrics` | métricas en formato Prometheus |

---

## Fase 0: preparar el entorno

```bash
make cluster              # crea el clúster kind "helm-lab"
make load VERSION=1.0.0   # construye la imagen y la carga en los nodos (sin registry)
kubectl get nodes
```

> kind no ve las imágenes locales de Docker: hay que cargarlas con `kind load docker-image`. Por eso `pullPolicy: IfNotPresent` y un tag fijo (nunca `latest`).

## Fase 1: entender el chart (sin clúster)

```bash
helm show chart charts/demo-api
helm show values charts/demo-api
make lint
make template ENV=dev  > /tmp/dev.yaml
make template ENV=prod > /tmp/prod.yaml
diff /tmp/dev.yaml /tmp/prod.yaml
```

**Preguntas:**
- ¿Qué diferencia hay entre `version` y `appVersion` en `Chart.yaml`? ¿Cuándo se sube cada una?
- ¿Por qué `selectorLabels` va separado de `labels` en `_helpers.tpl`? (pista: el selector de un Deployment es inmutable)
- ¿Qué recursos aparecen en prod y no en dev? ¿Qué valor los activa?
- ¿Para qué sirven las anotaciones `checksum/config` y `checksum/secret` del Deployment?

**Validaciones, que deben fallar:**
```bash
helm template x charts/demo-api --set config.environment=qa          # schema (enum)
helm template x charts/demo-api --set replicaCount=-1                 # schema (minimum)
helm template x charts/demo-api --set secret.apiKey=""                # required
helm template x charts/demo-api --set autoscaling.enabled=true \
  --set autoscaling.minReplicas=9                                     # fail
```

## Fase 2: primer despliegue

```bash
make install ENV=dev VERSION=1.0.0
make status
curl localhost:8080/version
curl localhost:8080/api/config
make test                 # helm test: smoke test dentro del clúster
```

**Investigar:**
```bash
helm list -A
helm get values   demo-api -n demo-dev          # valores que USTED pasó
helm get values   demo-api -n demo-dev --all    # valores efectivos
helm get manifest demo-api -n demo-dev          # lo que realmente se aplicó
kubectl get secret -n demo-dev -l owner=helm    # ¿dónde guarda Helm el estado del release?
```

- ¿Qué hizo el Job `demo-api-migrate`? ¿Por qué ya no existe? (ver `helm.sh/hook-delete-policy`)

## Fase 3: upgrade, historial y rollback

```bash
# 3.1 Nueva versión de la app
make load VERSION=1.1.0
make install VERSION=1.1.0
curl localhost:8080/version          # 1.1.0
make history

# 3.2 Solo cambio de configuración: ¿se reinician los pods? ¿por qué?
helm upgrade demo-api charts/demo-api -n demo-dev -f environments/values-dev.yaml \
  --reuse-values --set config.greeting="Hola v2"
kubectl get pods -n demo-dev -w

# 3.3 Rollback
make rollback REV=1
curl localhost:8080/version          # 1.0.0
make history                         # el rollback crea una revisión NUEVA
```

> Durante un rollout con 1 réplica, un `curl` puede dar "connection reset". Espere unos segundos o suba `replicaCount`.

**Preguntas:**
- ¿Qué riesgo tiene `--reuse-values` frente a `-f values-<env>.yaml` explícito?
- ¿Por qué el rollback no "borra" la revisión 2?

## Fase 4: entorno prod

El Secret de prod no se versiona: se crea fuera del chart y el chart lo referencia con `secret.existingSecret`.

```bash
# Primero intente instalar SIN el secret: debe fallar. Diagnostique con kubectl describe pod.
make install ENV=prod VERSION=1.0.0

kubectl -n demo-prod create secret generic demo-api-prod-credentials --from-literal=API_KEY="$(openssl rand -hex 16)"
make install ENV=prod VERSION=1.0.0
kubectl -n demo-prod get pods -o wide   # ¿en qué nodos quedaron? (anti-affinity)
kubectl -n demo-prod get hpa,pdb
make test ENV=prod
```

- El HPA muestra `cpu: <unknown>`. ¿Por qué? (pista: metrics-server). **Reto:** instálelo con Helm.
- Intente `kubectl drain helm-lab-worker --ignore-daemonsets`. ¿Qué hace el PDB?

> **Secretos y Git:** los valores `changeme` y `dev-api-key` de este repo son de ejemplo. Si necesita valores reales, póngalos en un override local como `environments/values-dev.local.yaml` (ignorado por `.gitignore`) y páselo como un segundo `-f`.

## Fase 5: gestión de fallos

```bash
# Upgrade a una imagen que no existe, con rollback automático
helm upgrade demo-api charts/demo-api -n demo-dev -f environments/values-dev.yaml \
  --set image.tag=9.9.9 --rollback-on-failure --timeout 45s     # Helm 3: --atomic
make history     # una revisión "failed" y luego "Rollback to N"

# Lo mismo SIN rollback automático: diagnostique y recupere a mano
helm upgrade demo-api charts/demo-api -n demo-dev -f environments/values-dev.yaml \
  --set image.tag=9.9.9 --wait --timeout 30s
kubectl get pods -n demo-dev            # ImagePullBackOff / ErrImageNeverPull
helm status demo-api -n demo-dev
make rollback
```

- ¿Por qué la API siguió respondiendo durante el upgrade roto? (ver `maxUnavailable: 0` y readinessProbe)
- Simule un arranque lento: `--set config.startupDelaySeconds=60 --timeout 30s`. ¿Qué pasa con `--wait`?

## Fase 6: empaquetar y distribuir

```bash
make package                                  # dist/demo-api-0.1.0.tgz
helm install demo-pkg dist/demo-api-0.1.0.tgz -n demo-pkg --create-namespace \
  -f environments/values-dev.yaml --set service.type=ClusterIP

# Reto: publicarlo en un registry OCI local
docker run -d -p 5001:5000 --name registry registry:2
helm push dist/demo-api-0.1.0.tgz oci://localhost:5001/charts --plain-http
helm show chart oci://localhost:5001/charts/demo-api --version 0.1.0 --plain-http
```

## Limpieza

```bash
make uninstall ENV=dev
make uninstall ENV=prod
make clean        # borra el clúster
```

---

## Retos de construcción (evaluación)

Cada reto implica modificar el chart, subir `version` en `Chart.yaml` y demostrar install + upgrade + test.

| # | Reto | Conceptos |
|---|---|---|
| 1 | Añadir una `NetworkPolicy` opcional que solo permita tráfico al puerto `http` | condicionales, labels |
| 2 | Añadir un `ServiceMonitor` opcional que solo se renderice si existe la CRD (`.Capabilities.APIVersions.Has`) | capabilities |
| 3 | Permitir `extraEnv` (lista) y `extraVolumes` / `extraVolumeMounts` en el Deployment | `toYaml`, `with`, `range` |
| 4 | Añadir un hook `post-upgrade` que llame a `/version` y falle si no coincide con el tag | hooks, weights |
| 5 | Extraer `labels`/`fullname` a un *library chart* y usarlo como dependencia | `dependencies`, `helm dependency update` |
| 6 | Añadir Redis como subchart con condición (`redis.enabled`) | dependencias, `condition` |
| 7 | Escribir tests unitarios con el plugin `helm-unittest` | testing de plantillas |
| 8 | Desplegar el chart con GitOps (Flux `HelmRelease` o Argo CD `Application`) | gestión declarativa |

## Rúbrica

| Criterio | 1: Básico | 3: Competente | 5: Avanzado |
|---|---|---|---|
| **Estructura del chart** | Plantillas con valores hardcodeados | Usa helpers, labels estándar, NOTES | Recursos opcionales limpios, sin duplicación, library chart |
| **Validación** | Solo `helm lint` | `values.schema.json` + `required` | Schema completo + `fail` para reglas cruzadas + helm-unittest |
| **Configuración por entorno** | Edita `values.yaml` por entorno | Archivos `values-<env>.yaml` | Secretos fuera de Git (`existingSecret`), diferencias mínimas entre entornos |
| **Ciclo de vida** | Install / uninstall | Upgrade, history, rollback | Rollback automático, diagnóstico de fallos, sin downtime |
| **Seguridad** | Sin `securityContext` | Non-root, recursos definidos | Read-only FS, capabilities drop, SA sin token, NetworkPolicy |
| **Disponibilidad** | 1 réplica sin probes | Probes correctas | HPA + PDB + anti-affinity + rolling update sin pérdida |
| **Distribución** | Chart en carpeta | `helm package` | Publicado en registry OCI, versionado SemVer, GitOps |

## Chuleta de comandos

```bash
helm create <name>                              # scaffold inicial
helm lint <chart> [-f values]                   # validación estática
helm template <rel> <chart> [-f values] [--debug]
helm install/upgrade --install <rel> <chart> -n <ns> --create-namespace -f values.yaml
helm upgrade ... --dry-run=server               # simula contra el API server
helm list -A | helm status <rel> | helm history <rel>
helm get values|manifest|hooks|notes <rel>
helm rollback <rel> [rev]
helm test <rel> --logs
helm uninstall <rel> [--keep-history]
helm package <chart> | helm push <tgz> oci://...
```
