# Guía 2: validaciones y ejercicios

Anterior: [Guía 1: construir un chart desde cero](01-construir-chart-desde-cero.md) · Soluciones: [Guía 3](03-soluciones.md)

---

## Parte A: estrategia de validación

Un chart se valida en capas. Cada capa detecta errores que la anterior no ve, y cuanto antes se detecta un error, más barato es corregirlo.

| Capa | Herramienta | Detecta | Necesita clúster |
|---|---|---|---|
| 1. Sintaxis y buenas prácticas | `helm lint --strict` | YAML roto, plantillas inválidas, campos faltantes en Chart.yaml | No |
| 2. Entradas | `values.schema.json`, `required`, `fail` | Valores con tipo o rango incorrecto, combinaciones inválidas | No |
| 3. Render | `helm template` + revisión / `grep` | Lógica de plantillas: ¿aparece el recurso cuando debe? | No |
| 4. Esquema Kubernetes | `kubeconform -strict` | Campos inexistentes o mal escritos (`replica:` en vez de `replicas:`) | No |
| 5. Tests unitarios | plugin `helm-unittest` | Regresiones en la lógica de plantillas | No |
| 6. API server | `helm install --dry-run=server` | Admission, CRDs que faltan, cuotas, versiones de API retiradas | Sí |
| 7. Runtime | `--wait`, `helm test`, probes | La app arranca, responde y está bien configurada | Sí |
| 8. Ciclo de vida | upgrade + rollback reales | Campos inmutables, upgrades sin downtime | Sí |

### Validación automatizada

`scripts/validate.sh` ejecuta las capas 1, 2, 3, 4 y 6:

```bash
make validate
```

```
== 1. Lint ==
  ✅ helm lint (valores por defecto)
  ✅ helm lint -f environments/values-dev.yaml
  ...
== 3. Casos que deben fallar ==
  ✅ schema: environment inválido
  ✅ required: apiKey vacío
  ✅ fail: minReplicas > maxReplicas
== 4. Validación contra el API server (kind-helm-lab) ==
  ✅ dry-run=server -f environments/values-dev.yaml
  ...
Resultado: 20 OK, 0 fallos
```

Fíjese en la sección 3: **probar que las validaciones fallan cuando deben** es tan importante como probar que el caso feliz funciona. Una validación que nunca falla no protege nada.

### Checklist antes de publicar una versión del chart

- [ ] `version` de `Chart.yaml` subida según SemVer
- [ ] `make validate` en verde
- [ ] Cada valor nuevo tiene un default en `values.yaml` y una entrada en `values.schema.json`
- [ ] Los recursos nuevos son opcionales (`enabled: false`) si no todos los entornos los necesitan
- [ ] Las labels del selector **no** han cambiado
- [ ] Upgrade probado **desde la versión anterior** del chart, no solo un install limpio
- [ ] Rollback probado
- [ ] `helm test` en verde tras el upgrade
- [ ] `NOTES.txt` y README actualizados

### Comandos de diagnóstico

```bash
helm get values   <rel> -n <ns> [--all]       # qué valores tiene el release
helm get manifest <rel> -n <ns>               # qué YAML aplicó Helm
helm get hooks    <rel> -n <ns>
helm history      <rel> -n <ns>               # revisiones y su estado
helm status       <rel> -n <ns> --show-resources

# Diff entre lo desplegado y lo que se va a desplegar (sin plugins)
helm get manifest demo-api -n demo-dev > /tmp/actual.yaml
helm template demo-api charts/demo-api -n demo-dev -f environments/values-dev.yaml > /tmp/nuevo.yaml
diff /tmp/actual.yaml /tmp/nuevo.yaml

kubectl describe pod -l app.kubernetes.io/instance=<rel> -n <ns>
kubectl logs -l app.kubernetes.io/instance=<rel> -n <ns> --tail=50
kubectl get events -n <ns> --sort-by=.lastTimestamp
```

---

## Parte B: ejercicios

Formato de cada ejercicio: **objetivo → tarea → cómo se verifica**. Las soluciones están en la [Guía 3](03-soluciones.md); inténtelo primero sin mirarlas.

Requisito previo: completar las fases 0 a 2 del [README](../README.md) (clúster arriba y release `demo-api` en `demo-dev`).

### Nivel 1: leer y operar

#### E1. Anatomía del release
**Tarea:** sin mirar el código del chart, responda usando solo comandos de Helm:
1. ¿Qué valores se pasaron explícitamente al release de dev?
2. ¿Cuántos recursos creó y de qué tipo?
3. ¿Dónde guarda Helm el historial y cuántas revisiones hay?

**Verificación:** sus respuestas deben salir de `helm get values`, `helm get manifest`, `helm history` y `kubectl get secret -l owner=helm`.

#### E2. Precedencia de valores
**Tarea:** prediga **antes de ejecutar** qué `greeting` saldrá, y después compruébelo:
```bash
helm template t charts/demo-api -f environments/values-dev.yaml \
  --set config.greeting="desde set" | grep APP_GREETING
helm template t charts/demo-api --set config.greeting="desde set" \
  -f environments/values-dev.yaml | grep APP_GREETING
```
**Verificación:** explique por qué el resultado es el mismo en ambos casos aunque cambie el orden.

#### E3. Upgrade y rollback
**Tarea:** despliegue 1.1.0, compruebe con `curl` que responde 1.1.0, vuelva a 1.0.0 y explique por qué `helm history` muestra una revisión **nueva** en lugar de "volver atrás".

**Verificación:** `curl localhost:8080/version` devuelve `1.0.0` y `helm history` termina en `Rollback to N`.

#### E4. Cambio de config sin cambio de imagen
**Tarea:** cambie solo `config.greeting` con un upgrade. Observe con `kubectl get pods -w` si los pods se reinician.
Después, **comente** la línea `checksum/config` del Deployment, repita el proceso y compare.

**Verificación:** con checksum hay rolling update y `/api/config` muestra el valor nuevo; sin checksum los pods no se reinician y la app sigue mostrando el valor viejo.

---

### Nivel 2: diagnosticar fallos

Para cada caso: provoque el fallo, **diagnostíquelo con comandos** (no mirando el comando que lo provocó) y recupere el release.

#### E5. Imagen inexistente
```bash
helm upgrade demo-api charts/demo-api -n demo-dev -f environments/values-dev.yaml \
  --set image.tag=9.9.9 --wait --timeout 30s
```
**Preguntas:** ¿en qué estado queda el release? ¿La API sigue respondiendo? ¿Por qué?
**Verificación:** release recuperado en `deployed` y `make test` en verde.

#### E6. Arranque lento vs. timeout
```bash
helm upgrade demo-api charts/demo-api -n demo-dev -f environments/values-dev.yaml \
  --set config.startupDelaySeconds=60 --wait --timeout 20s
```
**Preguntas:** ¿qué probe hace fallar el `--wait`? ¿Qué pasaría si el timeout fuera de 2 minutos?
Repita con `--rollback-on-failure` (en Helm 3, `--atomic`) y compare `helm history`.

#### E7. Secret externo inexistente
**Tarea:** instale el perfil prod en un namespace nuevo **sin** crear antes el Secret.
**Verificación:** encuentre el error exacto en `kubectl describe pod` (`CreateContainerConfigError`), cree el Secret y recupere el release sin desinstalar.

#### E8. Release bloqueado
**Tarea:** lance un upgrade con `--wait --timeout 5m` y canceléelo con `Ctrl+C` a los pocos segundos. Intente otro upgrade.
**Pregunta:** ¿qué error aparece y cómo se desbloquea el release?

#### E9. Campo inmutable
**Tarea:** añada `tier: backend` a `demo-api.selectorLabels` en `_helpers.tpl` y haga upgrade.
**Verificación:** explique el error `field is immutable`, revierta el cambio y explique por qué esto obligaría a subir la versión **major** del chart si fuera intencional.

---

### Nivel 3: construir

Para cada reto: modifique el chart, suba `version` en `Chart.yaml`, añada sus casos a `scripts/validate.sh` y demuestre `install` + `upgrade` + `helm test`.

#### E10. Variables de entorno extra
Añada `extraEnv` (lista de `{name, value}`) que se agregue al contenedor.
**Verificación:**
```bash
helm template t charts/demo-api --set 'extraEnv[0].name=FOO' --set 'extraEnv[0].value=bar' | grep -A1 "name: FOO"
```
(Las comillas son necesarias en zsh: sin ellas `[0]` se interpreta como un glob.)
Y con `extraEnv: []` no debe aparecer nada nuevo.

#### E11. NetworkPolicy opcional
Con `networkPolicy.enabled: true`, cree una NetworkPolicy que solo permita ingress al puerto `http` desde pods del mismo namespace.
**Verificación:** renderiza solo cuando está activada; `helm test` sigue en verde porque el pod de test está en el mismo namespace.
*Nota: kind usa kindnet, que no aplica NetworkPolicies. Para verlas actuar haría falta Calico o Cilium.*

#### E12. Hook post-upgrade de verificación
Cree un Job `post-install,post-upgrade` que haga `wget` a `/version` y falle si no devuelve el tag desplegado.
**Verificación:** con una imagen correcta el upgrade termina bien; con un tag mal etiquetado (cargue la imagen 1.0.0 con el tag 1.2.0 usando `docker tag`) el hook falla.

#### E13. ServiceMonitor condicionado a la CRD
Renderice un `ServiceMonitor` (`monitoring.coreos.com/v1`) solo si `metrics.serviceMonitor.enabled` **y** la API existe en el clúster.
**Verificación:**
```bash
helm template t charts/demo-api --set metrics.serviceMonitor.enabled=true | grep ServiceMonitor        # vacío
helm template t charts/demo-api --set metrics.serviceMonitor.enabled=true \
  --api-versions monitoring.coreos.com/v1 | grep ServiceMonitor                                         # aparece
```

#### E14. Tests unitarios con helm-unittest
```bash
helm plugin install https://github.com/helm-unittest/helm-unittest
```
Escriba en `charts/demo-api/tests/` al menos: (a) el HPA solo existe con `autoscaling.enabled`, (b) con HPA no hay `spec.replicas`, (c) `existingSecret` evita crear el Secret.
**Verificación:** `helm unittest charts/demo-api` en verde.

#### E15. Library chart
Extraiga `fullname`, `labels` y `selectorLabels` a un chart `type: library` (`charts/common`) y declárelo como dependencia de `demo-api`.
**Verificación:** `helm dependency update charts/demo-api` + `make validate` en verde y `helm get manifest` **sin cambios** respecto a la versión anterior (diff vacío).

#### E16. GitOps
Despliegue el chart con Flux (`HelmRelease`) o Argo CD (`Application`) apuntando a este repo o al registry OCI de la fase 6 del README.
**Verificación:** un cambio en `values-dev.yaml` llega al clúster sin ejecutar `helm` a mano.

---

## Parte C: evaluación

### Preguntas teóricas (respuesta corta)

1. ¿Qué diferencia hay entre `helm template` y `helm install --dry-run=server`?
2. ¿Por qué un chart no debería contener secretos reales en `values.yaml`? ¿Qué alternativas hay?
3. ¿Qué pasa con los recursos de tipo hook cuando se hace `helm uninstall`?
4. ¿Cuándo usaría `lookup` y por qué no funciona en `helm template`?
5. ¿Qué diferencia hay entre `--reuse-values` y `--reset-then-reuse-values`?
6. ¿Por qué no se debe fijar `replicas` en el Deployment cuando hay HPA?
7. ¿Qué ventaja tiene publicar charts en un registry OCI frente a un repositorio HTTP con `index.yaml`?
8. ¿Qué hace `helm uninstall --keep-history`?

### Rúbrica

Véase la rúbrica completa en el [README](../README.md#rúbrica). Distribución sugerida:

| Bloque | Peso |
|---|---|
| Nivel 1 (E1–E4) | 20 % |
| Nivel 2 (E5–E9): diagnóstico explicado, no solo recuperado | 30 % |
| Nivel 3: al menos 3 retos de E10–E16 | 40 % |
| Preguntas teóricas | 10 % |
