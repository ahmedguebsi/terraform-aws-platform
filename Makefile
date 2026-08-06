# Terraform AWS Platform -- development and deployment entry points.
#
# Most targets take ENV=dev|staging|prod. There is no default: a Makefile that
# silently assumes an environment is how someone applies to production while
# believing they are in dev.

.DEFAULT_GOAL := help
SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

ENV ?=
ENV_DIR := environments/$(ENV)

# A shared plugin cache. Without it, every module and environment downloads its
# own ~700MB copy of the AWS provider -- eleven times for a full run of this
# repository.
export TF_PLUGIN_CACHE_DIR ?= $(HOME)/.terraform.d/plugin-cache

# Non-interactive everywhere. A prompt in CI hangs until the job times out.
TF_FLAGS := -input=false

.PHONY: help
help: ## Show this help
	@echo "Terraform AWS Platform"
	@echo ""
	@echo "  Most targets need ENV=dev|staging|prod"
	@echo ""
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| sort \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "  Examples:"
	@echo "    make plan ENV=dev"
	@echo "    make apply ENV=prod"
	@echo "    make test"
	@echo ""

# Fails loudly rather than defaulting, for the reason above.
.PHONY: require-env
require-env:
	@if [ -z "$(ENV)" ]; then \
		echo "ERROR: ENV is required. Use ENV=dev, ENV=staging or ENV=prod."; \
		exit 1; \
	fi
	@if [ ! -d "$(ENV_DIR)" ]; then \
		echo "ERROR: no such environment: $(ENV_DIR)"; \
		exit 1; \
	fi

# ---------------------------------------------------------------------------
# Quality gates -- all offline, no credentials needed
# ---------------------------------------------------------------------------
.PHONY: fmt
fmt: ## Format all Terraform files
	terraform fmt -recursive

.PHONY: fmt-check
fmt-check: ## Verify formatting without modifying files
	terraform fmt -check -recursive

.PHONY: validate
validate: ## Validate every module and environment
	@./scripts/test-all.sh validate

.PHONY: test
test: ## Run the full offline test suite (fmt, validate, terraform test)
	@./scripts/test-all.sh

.PHONY: lint
lint: ## Lint with tflint
	@command -v tflint >/dev/null 2>&1 || { echo "tflint not installed: https://github.com/terraform-linters/tflint"; exit 1; }
	tflint --init
	tflint --recursive --config="$(CURDIR)/.tflint.hcl"

.PHONY: security
security: ## Scan for misconfiguration with trivy
	@command -v trivy >/dev/null 2>&1 || { echo "trivy not installed: https://trivy.dev"; exit 1; }
	trivy config --severity HIGH,CRITICAL --exit-code 1 .

.PHONY: check
check: fmt-check test ## Everything CI runs that needs no credentials

# ---------------------------------------------------------------------------
# Bootstrap -- once per AWS account
# ---------------------------------------------------------------------------
.PHONY: bootstrap
bootstrap: ## Create the state backend and CI roles (run once per account)
	cd bootstrap && terraform init $(TF_FLAGS) && terraform apply $(TF_FLAGS)
	@echo ""
	@echo "Now write each environment's backend config:"
	@echo "  make backend-config ENV=dev"

.PHONY: backend-config
backend-config: require-env ## Generate backend.hcl for ENV from the bootstrap outputs
	@bucket=$$(cd bootstrap && terraform output -raw state_bucket); \
	region=$$(cd bootstrap && terraform output -raw aws_region); \
	printf 'bucket = "%s"\nregion = "%s"\n' "$$bucket" "$$region" > $(ENV_DIR)/backend.hcl; \
	echo "wrote $(ENV_DIR)/backend.hcl"; \
	cat $(ENV_DIR)/backend.hcl

# ---------------------------------------------------------------------------
# Environment lifecycle
# ---------------------------------------------------------------------------
.PHONY: init
init: require-env ## Initialise ENV against the remote backend
	@if [ ! -f "$(ENV_DIR)/backend.hcl" ]; then \
		echo "ERROR: $(ENV_DIR)/backend.hcl is missing. Run: make backend-config ENV=$(ENV)"; \
		exit 1; \
	fi
	cd $(ENV_DIR) && terraform init $(TF_FLAGS) -backend-config=backend.hcl

.PHONY: plan
plan: require-env ## Plan ENV and save the plan to tfplan
	cd $(ENV_DIR) && terraform plan $(TF_FLAGS) -out=tfplan

.PHONY: apply
apply: require-env ## Apply the SAVED plan for ENV
	@if [ ! -f "$(ENV_DIR)/tfplan" ]; then \
		echo "ERROR: no saved plan. Run: make plan ENV=$(ENV)"; \
		exit 1; \
	fi
	@# Applying a saved plan, never `apply -auto-approve`. The saved plan is
	@# exactly what was reviewed; a fresh apply re-plans against whatever the
	@# world looks like now, which may differ from what anyone approved.
	cd $(ENV_DIR) && terraform apply $(TF_FLAGS) tfplan
	@rm -f $(ENV_DIR)/tfplan

.PHONY: output
output: require-env ## Show ENV outputs
	cd $(ENV_DIR) && terraform output

.PHONY: destroy
destroy: require-env ## Destroy ENV (refuses on prod)
	@if [ "$(ENV)" = "prod" ]; then \
		echo "ERROR: refusing to destroy prod from a Makefile target."; \
		echo "Production has deletion protection on the load balancer and database;"; \
		echo "removing it requires a reviewed commit. That friction is deliberate."; \
		exit 1; \
	fi
	cd $(ENV_DIR) && terraform destroy $(TF_FLAGS)

.PHONY: refresh
refresh: require-env ## Detect drift without changing anything
	cd $(ENV_DIR) && terraform plan $(TF_FLAGS) -refresh-only

.PHONY: unlock
unlock: require-env ## Force-unlock ENV state (LOCK_ID=...)
	@if [ -z "$(LOCK_ID)" ]; then echo "ERROR: LOCK_ID is required"; exit 1; fi
	@# Only ever run this when you are certain no other apply is in flight.
	@# Unlocking a live apply lets two writers corrupt state.
	cd $(ENV_DIR) && terraform force-unlock $(LOCK_ID)

# ---------------------------------------------------------------------------
# Utilities
# ---------------------------------------------------------------------------
.PHONY: graph
graph: require-env ## Render the dependency graph for ENV (needs graphviz)
	cd $(ENV_DIR) && terraform graph | dot -Tsvg > ../../graph-$(ENV).svg
	@echo "wrote graph-$(ENV).svg"

.PHONY: cost
cost: require-env ## Estimate monthly cost for ENV (needs infracost)
	@command -v infracost >/dev/null 2>&1 || { echo "infracost not installed: https://infracost.io"; exit 1; }
	infracost breakdown --path $(ENV_DIR)

.PHONY: docs
docs: ## Regenerate module READMEs (needs terraform-docs)
	@command -v terraform-docs >/dev/null 2>&1 || { echo "terraform-docs not installed"; exit 1; }
	@for d in modules/*/; do \
		terraform-docs markdown table --output-file README.md --output-mode inject "$$d"; \
	done
	@echo "module READMEs regenerated"

.PHONY: clean
clean: ## Remove local Terraform working directories and plans
	find . -type d -name '.terraform' -prune -exec rm -rf {} + 2>/dev/null || true
	find . -type f -name 'tfplan' -delete 2>/dev/null || true
	find . -type f -name '*.tfplan' -delete 2>/dev/null || true
	@echo "cleaned"
