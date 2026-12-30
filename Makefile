CLUSTER   ?= helm-lab
CHART     := charts/demo-api
IMAGE     ?= demo-api
VERSION   ?= 1.0.0
RELEASE   ?= demo-api
ENV       ?= dev
NAMESPACE ?= demo-$(ENV)
# Contexto fijo: evita desplegar por error en otro clúster
CONTEXT   ?= kind-$(CLUSTER)
HELM      := helm --kube-context $(CONTEXT)
KUBECTL   := kubectl --context $(CONTEXT)

.PHONY: help cluster image load validate lint template install upgrade status history rollback test package uninstall clean

help: ## Muestra esta ayuda
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-10s\033[0m %s\n",$$1,$$2}'

cluster: ## Crea el clúster kind (1 control-plane + 2 workers)
	kind get clusters | grep -qx $(CLUSTER) || kind create cluster --config kind/cluster.yaml
	$(KUBECTL) cluster-info

image: ## Construye la imagen (VERSION=x.y.z)
	docker build -t $(IMAGE):$(VERSION) app/

load: image ## Construye y carga la imagen en kind (sin registry)
	kind load docker-image $(IMAGE):$(VERSION) --name $(CLUSTER)

validate: ## Validación completa del chart (scripts/validate.sh)
	KUBE_CONTEXT=$(CONTEXT) scripts/validate.sh $(CHART)

lint: ## helm lint con los valores de todos los entornos
	$(HELM) lint $(CHART)
	$(HELM) lint $(CHART) -f environments/values-dev.yaml
	$(HELM) lint $(CHART) -f environments/values-prod.yaml

template: ## Renderiza los manifiestos sin desplegar (ENV=dev|prod)
	$(HELM) template $(RELEASE) $(CHART) -n $(NAMESPACE) -f environments/values-$(ENV).yaml

install: ## Instala o actualiza el release (ENV, VERSION)
	$(HELM) upgrade --install $(RELEASE) $(CHART) -n $(NAMESPACE) --create-namespace \
	  -f environments/values-$(ENV).yaml --set image.tag=$(VERSION) \
	  --wait --timeout 3m

upgrade: install ## Alias de install

status: ## Estado del release y sus recursos
	$(HELM) status $(RELEASE) -n $(NAMESPACE)
	$(KUBECTL) get all -n $(NAMESPACE) -l app.kubernetes.io/instance=$(RELEASE)

history: ## Historial de revisiones
	$(HELM) history $(RELEASE) -n $(NAMESPACE)

rollback: ## Vuelve a una revisión (REV=n, por defecto la anterior)
	$(HELM) rollback $(RELEASE) $(REV) -n $(NAMESPACE) --wait

test: ## Ejecuta los tests del chart (helm test)
	$(HELM) test $(RELEASE) -n $(NAMESPACE) --logs

package: lint ## Empaqueta el chart en dist/
	$(HELM) package $(CHART) -d dist/

uninstall: ## Desinstala el release
	$(HELM) uninstall $(RELEASE) -n $(NAMESPACE)

clean: ## Borra el clúster kind
	kind delete cluster --name $(CLUSTER)
	rm -rf dist/
