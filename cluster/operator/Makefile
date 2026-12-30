# The version of controller-gen is part of the CRDs, so everyone has to use the same one
CONTROLLER_GEN = go run sigs.k8s.io/controller-tools/cmd/controller-gen@v0.23.0
CHART = ../helm/homecloud-operator

.PHONY: generate
generate: ## After changing api/: write the CRDs into the chart, and the copy functions
	$(CONTROLLER_GEN) object paths=./api/...
	$(CONTROLLER_GEN) crd paths=./api/... output:crd:dir=$(CHART)/crds

.PHONY: test
test: ## Format, vet and unit tests
	test -z "$$(gofmt -l .)"
	go vet ./...
	go test ./...

.PHONY: check-generated
check-generated: generate ## Fails if generate was forgotten
	git diff --exit-code -- api $(CHART)/crds
