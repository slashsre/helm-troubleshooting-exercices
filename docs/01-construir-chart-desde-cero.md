# Guía 1: cómo construir un Helm chart desde cero

Esta guía reconstruye, paso a paso, el chart `charts/demo-api` de este repositorio. La idea no es copiarlo, sino entender **por qué** cada pieza está ahí. Al final de cada paso se renderiza y se valida: un chart se construye en incrementos pequeños, nunca escribiéndolo todo de una vez.

> Regla de oro: **después de cada cambio, `helm template` + `helm lint`.** Si no renderiza en local, no se despliega.

---

## Paso 0: conceptos mínimos

| Concepto | Qué es |
|---|---|
| **Chart** | Paquete de plantillas YAML más valores por defecto. Es la "receta". |
| **Values** | Parámetros que rellenan las plantillas (`values.yaml`, `-f archivo`, `--set`). |
| **Release** | Una instalación concreta de un chart en un namespace (`demo-api` en `demo-dev`). |
| **Revision** | Cada install, upgrade o rollback crea una revisión nueva del release. |
| **Estado** | Helm guarda cada revisión como un Secret `sh.helm.release.v1.<release>.v<N>` en el namespace del release. |

Flujo de Helm:

```
values.yaml  ─┐
-f env.yaml  ─┼─▶  motor de plantillas (Go templates + Sprig)  ─▶  YAML final  ─▶  API de Kubernetes
--set k=v    ─┘                                                       │
                                                                       └─▶ Secret con la revisión
```

Prioridad de valores (de menor a mayor): `values.yaml` del chart < `-f` (en orden) < `--set`.

---

## Paso 1: crear el esqueleto

Hay dos caminos:

**A) Scaffold oficial, y luego recortar (recomendado para empezar):**
```bash
helm create demo-api
```
Genera `Chart.yaml`, `values.yaml`, `_helpers.tpl`, deployment, service, ingress, httproute, hpa, serviceaccount, NOTES y un test. Es un buen punto de partida, pero **borre lo que no entienda o no necesite**: cada plantilla que queda en el chart es algo que hay que mantener.

**B) Desde un directorio vacío (recomendado para aprender):**
```bash
mkdir -p demo-api/templates
```
y añadir los archivos uno a uno, como se hace a continuación.

Estructura mínima válida:
```
demo-api/
├── Chart.yaml        # obligatorio
├── values.yaml       # muy recomendable
└── templates/        # las plantillas
```

---

## Paso 2: `Chart.yaml`

```yaml
apiVersion: v2              # v2 = Helm 3/4
name: demo-api              # debe coincidir con el nombre del directorio
description: API de prueba
type: application           # application | library
version: 0.1.0              # versión del CHART (SemVer)
appVersion: "1.0.0"         # versión de la APP (entre comillas: es un string)
```

**`version` vs `appVersion`:**
- `version` se sube **cada vez que cambia el chart** (una plantilla, un valor por defecto). Es lo que se publica en el registry.
- `appVersion` es la versión de la aplicación que el chart despliega por defecto. Nosotros la usamos como tag de imagen cuando `image.tag` viene vacío.

Validar:
```bash
helm lint demo-api
```

---

## Paso 3: primer manifiesto, hardcodeado

Empiece por algo que **funcione** sin plantillas. Copie un Deployment que ya sepa que funciona con `kubectl apply`:

```yaml
# templates/deployment.yaml (versión 0)
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demo-api
spec:
  replicas: 1
  selector:
    matchLabels:
      app: demo-api
  template:
    metadata:
      labels:
        app: demo-api
    spec:
      containers:
        - name: demo-api
          image: demo-api:1.0.0
          ports:
            - containerPort: 8080
```

```bash
helm template test demo-api     # debe imprimir exactamente lo mismo
```

Ya es un chart válido. Ahora se parametriza **poco a poco**.

---

## Paso 4: parametrizar con `values.yaml`

Pregunta clave para cada campo: **¿esto cambia entre entornos o instalaciones?** Si cambia, va a values; si no, se queda fijo en la plantilla.

```yaml
# values.yaml
replicaCount: 1
image:
  repository: demo-api
  tag: ""                  # vacío = usa appVersion
  pullPolicy: IfNotPresent
containerPort: 8080
```

```yaml
# templates/deployment.yaml (fragmento)
spec:
  replicas: {{ .Values.replicaCount }}
  ...
      containers:
        - name: {{ .Chart.Name }}
          image: "{{ .Values.image.repository }}:{{ .Values.image.tag | default .Chart.AppVersion }}"
          imagePullPolicy: {{ .Values.image.pullPolicy }}
          ports:
            - name: http
              containerPort: {{ .Values.containerPort }}
```

Objetos disponibles en las plantillas:

| Objeto | Ejemplo |
|---|---|
| `.Values` | `.Values.image.repository` |
| `.Chart` | `.Chart.Name`, `.Chart.Version`, `.Chart.AppVersion` |
| `.Release` | `.Release.Name`, `.Release.Namespace`, `.Release.Revision`, `.Release.IsUpgrade` |
| `.Capabilities` | `.Capabilities.KubeVersion`, `.Capabilities.APIVersions.Has "monitoring.coreos.com/v1"` |
| `.Template` | `.Template.BasePath` (lo usamos para los checksums) |

Probar overrides:
```bash
helm template t demo-api --set replicaCount=3 --set image.tag=2.0.0 | grep -E "replicas|image:"
```

---

## Paso 5: helpers (`_helpers.tpl`), nombres y labels

Problema: si dos releases del mismo chart están en el mismo namespace, el nombre fijo `demo-api` choca. Además, las labels se repiten en todos los recursos.

Solución: definir plantillas reutilizables en `templates/_helpers.tpl`. Los archivos que empiezan por `_` no generan manifiestos.

```gotemplate
{{/* <release>-<chart>, máximo 63 caracteres (límite DNS de Kubernetes) */}}
{{- define "demo-api.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "demo-api.selectorLabels" -}}
app.kubernetes.io/name: {{ include "demo-api.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "demo-api.labels" -}}
helm.sh/chart: {{ include "demo-api.chart" . }}
{{ include "demo-api.selectorLabels" . }}
app.kubernetes.io/version: {{ include "demo-api.imageTag" . | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}
```

Uso:
```yaml
metadata:
  name: {{ include "demo-api.fullname" . }}
  labels:
    {{- include "demo-api.labels" . | nindent 4 }}
spec:
  selector:
    matchLabels:
      {{- include "demo-api.selectorLabels" . | nindent 6 }}
```

**Por qué hay DOS juegos de labels:** `spec.selector` de un Deployment es **inmutable**. Si metiéramos `app.kubernetes.io/version` en el selector, el primer upgrade de versión fallaría con `field is immutable`. Por eso el selector solo lleva labels estables (name e instance) y las labels "informativas" van aparte.

**`include` vs `template`:** use siempre `include`, porque devuelve un string que se puede encadenar con `| nindent`. `template` escribe directamente y no se puede indentar.

---

## Paso 6: el Service

```yaml
apiVersion: v1
kind: Service
metadata:
  name: {{ include "demo-api.fullname" . }}
  labels:
    {{- include "demo-api.labels" . | nindent 4 }}
spec:
  type: {{ .Values.service.type }}
  selector:
    {{- include "demo-api.selectorLabels" . | nindent 4 }}
  ports:
    - name: http
      port: {{ .Values.service.port }}
      targetPort: http                 # nombre del puerto del contenedor, no número
      {{- if and (eq .Values.service.type "NodePort") .Values.service.nodePort }}
      nodePort: {{ .Values.service.nodePort }}
      {{- end }}
```

`targetPort: http` referencia el **nombre** del puerto del contenedor: si mañana cambia `containerPort`, el Service no se rompe.

---

## Paso 7: configuración (ConfigMap y Secret)

La app lee todo de variables de entorno. Separamos:
- **No sensible** → ConfigMap (`config.*`)
- **Sensible** → Secret (`secret.*`), con la opción de usar uno **existente** creado fuera de Helm

```yaml
# templates/configmap.yaml
data:
  APP_ENV: {{ .Values.config.environment | quote }}
  LOG_LEVEL: {{ .Values.config.logLevel | quote }}
  STARTUP_DELAY_SECONDS: {{ .Values.config.startupDelaySeconds | quote }}   # quote: los valores de un ConfigMap DEBEN ser strings
```

```yaml
# templates/secret.yaml
{{- if not .Values.secret.existingSecret }}
apiVersion: v1
kind: Secret
...
data:
  API_KEY: {{ required "secret.apiKey es obligatorio si no se usa secret.existingSecret" .Values.secret.apiKey | b64enc | quote }}
{{- end }}
```

En el Deployment:
```yaml
envFrom:
  - configMapRef:
      name: {{ include "demo-api.fullname" . }}
  - secretRef:
      name: {{ include "demo-api.secretName" . }}   # fullname o existingSecret
```

### El truco del checksum

Kubernetes **no reinicia** los pods cuando cambia un ConfigMap. Si solo cambia `config.greeting`, el Deployment no cambia y los pods siguen con el valor viejo. Solución: poner un hash del ConfigMap en las anotaciones del pod:

```yaml
template:
  metadata:
    annotations:
      checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
      checksum/secret: {{ include (print $.Template.BasePath "/secret.yaml") . | sha256sum }}
```

Si cambia la config, cambia el hash, cambia el pod template y se dispara un rolling update.

---

## Paso 8: hacerlo "production-ready"

Todo esto va en `values.yaml` con valores por defecto sensatos y se vuelca con `toYaml`:

```yaml
securityContext:
  {{- toYaml .Values.securityContext | nindent 12 }}
livenessProbe:
  {{- toYaml .Values.livenessProbe | nindent 12 }}
readinessProbe:
  {{- toYaml .Values.readinessProbe | nindent 12 }}
resources:
  {{- toYaml .Values.resources | nindent 12 }}
```

| Bloque | Por qué |
|---|---|
| `readinessProbe` (`/readyz`) | El Service no envía tráfico al pod hasta que está listo. `helm --wait` también la usa. |
| `livenessProbe` (`/healthz`) | Reinicia el contenedor si se cuelga. |
| `resources` | Sin `requests` el scheduler no puede planificar y el HPA no funciona. |
| `podSecurityContext` / `securityContext` | No-root, FS de solo lectura, sin capabilities: lo mínimo exigible. |
| `strategy.rollingUpdate.maxUnavailable: 0` | Nunca baja capacidad durante un upgrade: si la nueva versión no arranca, la vieja sigue sirviendo. |
| `automountServiceAccountToken: false` | La app no habla con la API de Kubernetes y no necesita el token. |

**Para elegir el número de `nindent`, cuente la columna:** es la cantidad de espacios donde debe empezar el bloque. Si se equivoca, `helm template` le avisará con un error de YAML o, peor, generará YAML válido pero con otra estructura. Revise siempre la salida.

---

## Paso 9: recursos opcionales con `if` y `with`

```yaml
{{- if .Values.autoscaling.enabled }}
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
...
{{- end }}
```

Y en el Deployment, si hay HPA, **no** se fija `replicas` (si no, cada upgrade pisaría lo que decidió el HPA):
```yaml
{{- if not .Values.autoscaling.enabled }}
replicas: {{ .Values.replicaCount }}
{{- end }}
```

`with` sirve para bloques opcionales que solo se pintan si tienen contenido:
```yaml
{{- with .Values.nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 8 }}
{{- end }}
```
**Ojo:** dentro de `with` o `range`, el punto `.` cambia de significado. Para acceder a la raíz se usa `$`, por ejemplo `{{ include "demo-api.fullname" $ }}` (véase `ingress.yaml`).

En este chart son opcionales: Ingress, HPA, PDB, ServiceAccount, Secret y el hook de migración.

---

## Paso 10: validación de entradas

Tres niveles, del más declarativo al más flexible:

**1. `values.schema.json`** (tipos, rangos, enums). Helm lo aplica en `lint`, `template`, `install` y `upgrade`:
```json
"config": {
  "properties": {
    "environment": { "enum": ["local", "dev", "staging", "prod"] },
    "logLevel":    { "enum": ["debug", "info", "warn", "error"] }
  }
}
```

**2. `required`** para valores obligatorios:
```gotemplate
{{ required "secret.apiKey es obligatorio..." .Values.secret.apiKey }}
```

**3. `fail`** para reglas entre varios valores:
```gotemplate
{{- if gt (int .Values.autoscaling.minReplicas) (int .Values.autoscaling.maxReplicas) }}
{{- fail "autoscaling.minReplicas no puede ser mayor que autoscaling.maxReplicas" }}
{{- end }}
```

Así los errores aparecen **antes** de tocar el clúster, con un mensaje claro, en lugar de un pod roto.

---

## Paso 11: hooks

Un hook es un recurso que Helm ejecuta en un momento concreto del ciclo de vida, **fuera** del release normal:

```yaml
metadata:
  annotations:
    "helm.sh/hook": pre-install,pre-upgrade      # cuándo
    "helm.sh/hook-weight": "0"                   # orden entre hooks (menor primero)
    "helm.sh/hook-delete-policy": before-hook-creation,hook-succeeded
```

| Hook | Uso típico |
|---|---|
| `pre-install` / `pre-upgrade` | Migraciones de BD, validaciones previas |
| `post-install` / `post-upgrade` | Warm-up, notificaciones, smoke tests |
| `pre-delete` | Backups |
| `test` | `helm test` |

Si un `pre-upgrade` falla, **el upgrade no se aplica**. Esa es la protección que da: la migración debe terminar bien antes de cambiar la app.

---

## Paso 12: `helm test`

Un Pod con `"helm.sh/hook": test` que debe terminar con exit 0:

```yaml
command: ["sh", "-c"]
args:
  - |
    set -e
    URL=http://{{ include "demo-api.fullname" . }}:{{ .Values.service.port }}
    wget -qO- $URL/healthz
    wget -qO- $URL/version | grep -q '"version":"{{ include "demo-api.imageTag" . }}"'
```

Comprueba desde **dentro** del clúster que el Service resuelve, que la app responde y que la versión desplegada es la esperada.

---

## Paso 13: `NOTES.txt`

Se muestra después de `install`/`upgrade` (y con `helm get notes`). Es la documentación operativa mínima: cómo acceder y cómo probar. También es una plantilla, así que puede usar `if` según el tipo de Service.

---

## Paso 14: valores por entorno

**No** se crea un chart por entorno, ni un `values.yaml` editado a mano por entorno. Se mantiene **un chart** y archivos que contienen **solo las diferencias**:

```
environments/values-dev.yaml    # NodePort, debug, 1 réplica
environments/values-prod.yaml   # HPA, PDB, anti-affinity, existingSecret
```

```bash
helm upgrade --install demo-api charts/demo-api -n demo-prod -f environments/values-prod.yaml
```

Si un archivo de entorno crece mucho, probablemente falta un buen valor por defecto en el chart.

---

## Paso 15: empaquetar y versionar

```bash
# 1. Subir version en Chart.yaml (0.1.0 -> 0.2.0)
helm lint charts/demo-api
helm package charts/demo-api -d dist/
helm push dist/demo-api-0.2.0.tgz oci://<registry>/charts
```

SemVer del chart:
- **patch**: corrección sin cambio de interfaz
- **minor**: valor nuevo opcional, recurso opcional nuevo
- **major**: renombrar o eliminar valores, o cambiar labels del selector (rompe upgrades)

---

## Anexo A: chuleta del lenguaje de plantillas

| Sintaxis | Qué hace |
|---|---|
| `{{- ... }}` / `{{ ... -}}` | Quita espacios y saltos de línea a la izquierda / derecha |
| `\| quote` | Envuelve en comillas: imprescindible para strings como `"true"`, `"1.0"`, `"0123"` |
| `\| default "x"` | Valor por defecto si viene vacío |
| `\| nindent N` | Salto de línea + indentación de N espacios (preferible a `indent`) |
| `toYaml .Values.x` | Vuelca un objeto como YAML |
| `required "msg" .Values.x` | Falla si está vacío |
| `fail "msg"` | Falla siempre (dentro de un `if`) |
| `b64enc` | Base64 para los `data` de un Secret |
| `sha256sum` | Hash, para checksums |
| `if / else if / else / end` | Condicional (vacío, `0`, `false`, `""`, `nil` son falsos) |
| `with` | Condicional que además cambia el contexto `.` |
| `range` | Bucle sobre listas o mapas |
| `$` | Contexto raíz, útil dentro de `with` y `range` |
| `eq`, `ne`, `gt`, `and`, `or`, `not` | Comparaciones (forma prefija: `eq .a "x"`) |
| `lookup "v1" "Secret" ns name` | Lee del clúster (devuelve vacío en `helm template`) |

## Anexo B: errores frecuentes

| Síntoma | Causa típica |
|---|---|
| `error converting YAML to JSON: yaml: line N` | `nindent` mal contado o falta un `-` en `{{-` |
| `spec.selector: field is immutable` | Cambió las labels del selector entre versiones |
| Pods no se reinician al cambiar config | Falta el `checksum/config` |
| `cannot unmarshal number into ... string` | Falta `quote` en un ConfigMap o en una variable de entorno |
| `rendered manifests contain a resource that already exists` | El recurso fue creado fuera de Helm o pertenece a otro release |
| `another operation (install/upgrade/rollback) is in progress` | Un upgrade anterior se interrumpió. Mire `helm history` y haga `helm rollback` a la última revisión `deployed`. |
| Funciona con `helm template` pero falla al instalar | Validación del API server: use `helm install --dry-run=server` |
| `ErrImageNeverPull` / `ImagePullBackOff` en kind | Imagen no cargada: `kind load docker-image` |

---

Siguiente: [Guía 2: validaciones y ejercicios](02-validaciones-y-ejercicios.md)
