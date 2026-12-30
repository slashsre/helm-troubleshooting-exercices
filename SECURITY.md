# Política de seguridad

## Alcance

Este repositorio es un **laboratorio educativo**. La API `demo-api` y el chart `demo-api` están pensados para ejecutarse en un clúster local (kind) y **no** deben usarse en producción tal cual.

Los valores `changeme` y `dev-api-key` que aparecen en el código y en la documentación son **ficticios** y forman parte de los ejercicios.

## Versiones soportadas

Solo se mantiene la rama `main`.

## Cómo reportar una vulnerabilidad

**No abra un issue público.** Use el reporte privado de GitHub:

1. Pestaña **Security** → **Report a vulnerability**
   (https://github.com/slashsre/helm-troubleshooting-exercices/security/advisories/new)
2. Incluya: descripción, archivo afectado, pasos para reproducir e impacto.

Se responderá en un plazo de 7 días hábiles.

## Si encuentra un secreto real en el repositorio

Repórtelo por el canal privado anterior. Aunque se elimine del archivo, sigue en el historial de Git: el secreto debe **rotarse** y después limpiarse del historial.

## Controles activos en el repositorio

| Control | Qué protege |
|---|---|
| Secret scanning + push protection | Bloquea pushes que contienen credenciales conocidas |
| Gitleaks en CI | Busca secretos genéricos en cada push y PR |
| Dependabot (alerts + updates) | Dependencias de Go, imágenes Docker y GitHub Actions |
| CodeQL | Análisis estático del código Go y de los workflows |
| Ruleset en `main` | Impide force-push y borrado de la rama |
| Actions fijadas por SHA y `permissions: contents: read` | Reduce el riesgo de supply chain en CI |
| `.gitignore` | Evita subir `.env`, claves, kubeconfigs y overrides `*.local.yaml` |
