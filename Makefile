# Itential Dev Stack
# run 'make help' to see available commands

.PHONY: help setup up down logs status certs login clean generate-key gateway5 gateway5-openbao iag5 iag5-openbao _ensure-gateway5-image

.DEFAULT_GOAL := help

# load defaults first, then .env overrides
-include defaults.env
-include .env
export

# auto-detect user/group IDs for volume ownership
UID ?= $(shell id -u)
GID ?= $(shell id -g)

# default values
PLATFORM_PORT ?= 3000
GATEWAY_MANAGER_PORT ?= 8080
GATEWAY4_PORT ?= 8083
GATEWAY5_PORT ?= 50051
MONGO_PORT ?= 27017
REDIS_PORT ?= 6379
LDAP_PORT ?= 3389
MCP_SSE_PORT ?= 8000
OPENBAO_PORT ?= 8200

# build profile list based on enabled services
STACK_PROFILE ?= full
PROFILES := --profile $(STACK_PROFILE)
ifeq ($(GATEWAY4_ENABLED),true)
  PROFILES += --profile gateway4
endif
ifeq ($(GATEWAY5_ENABLED),true)
  PROFILES += --profile gateway5
endif
ifeq ($(LDAP_ENABLED),true)
  PROFILES += --profile ldap
endif
ifeq ($(MCP_ENABLED),true)
  PROFILES += --profile mcp
endif
ifeq ($(OPENBAO_ENABLED),true)
  PROFILES += --profile openbao
endif

# standalone gateway5/openbao deploys load the full compose file, which references the
# Platform-only ITENTIAL_ENCRYPTION_KEY; supply a placeholder so loading succeeds without
# a .env (the platform service is never started under these profiles). down, logs,
# status, and clean reuse it so they also work after a standalone deploy
GATEWAY5_STANDALONE_ENV := ITENTIAL_ENCRYPTION_KEY=$${ITENTIAL_ENCRYPTION_KEY:-gateway5-standalone-unused}

help: ## Show available commands
	@echo "Itential Dev Stack"
	@echo ""
	@echo "Usage: make [target]"
	@echo ""
	@grep -E '^[a-zA-Z0-9_-]+:.*?## .*$$' Makefile | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "First time? Run: make setup"

setup: ## First-time setup (generates key, certs, starts services, configures Gateway Manager)
	@./scripts/setup.sh

up: ## Start all services
	@docker compose $(PROFILES) up -d
	@if docker ps --format '{{.Names}}' | grep -q '^gateway5$$'; then ./scripts/configure-gateway5-secrets.sh; fi
	@$(MAKE) --no-print-directory status

gateway5: _ensure-gateway5-image ## Deploy Itential Gateway 5 standalone, no Platform
	@./scripts/generate-certificates.sh --quiet
	@$(GATEWAY5_STANDALONE_ENV) docker compose --profile gateway5 up -d
	@./scripts/configure-gateway5-secrets.sh
	@$(MAKE) --no-print-directory status

gateway5-openbao: _ensure-gateway5-image ## Deploy Itential Gateway 5 + OpenBao side by side (no wiring)
	@./scripts/generate-certificates.sh --quiet
	@$(GATEWAY5_STANDALONE_ENV) docker compose --profile gateway5 --profile openbao up -d
	@./scripts/configure-openbao.sh --init-only
	@./scripts/configure-gateway5-secrets.sh
	@$(MAKE) --no-print-directory status

# deprecated aliases for the pre-rename target names (hidden from help); remove in a future release
iag5:
	@echo "NOTE: 'make iag5' is deprecated, use 'make gateway5' instead."
	@$(MAKE) --no-print-directory gateway5

iag5-openbao:
	@echo "NOTE: 'make iag5-openbao' is deprecated, use 'make gateway5-openbao' instead."
	@$(MAKE) --no-print-directory gateway5-openbao

# ensure the gateway5 image is available locally (pulling if needed) before standalone deploys
_ensure-gateway5-image:
	@docker image inspect $(GATEWAY5_IMAGE) >/dev/null 2>&1 || { \
		echo "Gateway5 image not found locally: $(GATEWAY5_IMAGE)"; \
		echo "Attempting to pull..."; \
		$(GATEWAY5_STANDALONE_ENV) docker compose --profile gateway5 pull gateway5 || { \
			echo ""; \
			echo "Could not pull the Gateway5 image."; \
			echo "If this is an AWS ECR image, run 'make login' first, then retry."; \
			exit 1; \
		}; \
	}

down: ## Stop all services
	@$(GATEWAY5_STANDALONE_ENV) docker compose --profile full --profile ldap --profile mcp --profile openbao down

logs: ## Follow logs (all services, or: make logs LOG=platform)
	@$(GATEWAY5_STANDALONE_ENV) docker compose logs -f $(LOG)

status: ## Show service status and URLs
	@echo ""
	@$(GATEWAY5_STANDALONE_ENV) docker compose --profile full --profile ldap --profile mcp --profile openbao ps --format "table {{.Name}}\t{{.Status}}\t{{.Ports}}"
	@echo ""
	@echo "URLs:"
	@echo "  Platform:  http://localhost:$(PLATFORM_PORT)  (admin/admin)"
	@if docker ps --format '{{.Names}}' | grep -q '^platform$$'; then \
		echo "  Gateway Manager: http://localhost:$(GATEWAY_MANAGER_PORT)"; \
	fi
	@if docker ps --format '{{.Names}}' | grep -q '^gateway4$$'; then \
		echo "  Gateway4:  http://localhost:$(GATEWAY4_PORT)  (admin@itential/admin)"; \
	fi
	@if docker ps --format '{{.Names}}' | grep -q '^gateway5$$'; then \
		echo "  Gateway5:  localhost:$(GATEWAY5_PORT)  (gRPC)"; \
	fi
	@if docker ps --format '{{.Names}}' | grep -q '^openldap$$'; then \
		echo "  OpenLDAP:  localhost:$(LDAP_PORT)  (cn=admin,dc=itential,dc=io/admin)"; \
	fi
	@if docker ps --format '{{.Names}}' | grep -q '^mcp$$'; then \
		echo "  MCP:       http://localhost:$(MCP_SSE_PORT)  (SSE transport)"; \
	fi
	@if docker ps --format '{{.Names}}' | grep -q '^openbao$$'; then \
		TOKEN=$$(cat volumes/openbao/init-keys.json 2>/dev/null | jq -r '.root_token // "see init-keys.json"'); \
		echo "  OpenBao:   http://localhost:$(OPENBAO_PORT)  (token: $$TOKEN)"; \
	fi
	@echo ""

certs: ## Generate SSL certificates
	@./scripts/generate-certificates.sh

login: ## Login to AWS ECR
	@ECR_REGISTRY=$$(echo "$(PLATFORM_IMAGE)" | cut -d'/' -f1); \
		aws ecr get-login-password --region us-east-2 | \
		docker login --username AWS --password-stdin "$$ECR_REGISTRY" && \
		echo "ECR login successful for $$ECR_REGISTRY"

clean: ## Stop services and remove data (destructive)
	@echo "WARNING: This will delete all container data."
	@echo "Press Ctrl+C within 3 seconds to cancel..."
	@sleep 3
	@$(GATEWAY5_STANDALONE_ENV) docker compose --profile full --profile ldap --profile mcp --profile openbao down -v
	@docker rm -f $$(docker ps -aq --filter "ancestor=ghcr.io/itential/itential-mcp") 2>/dev/null || true
	@docker volume rm itential-dev-stack_gateway5-data 2>/dev/null || true
	@docker volume rm itential-dev-stack_openbao-data 2>/dev/null || true
	@docker volume rm itential-dev-stack_platform-logs 2>/dev/null || true
	@rm -f volumes/openbao/init-keys.json 2>/dev/null || true
	@sed -i '/^# OpenBao Platform Integration/d' .env 2>/dev/null || true
	@sed -i '/^ITENTIAL_VAULT_/d' .env 2>/dev/null || true
	@docker run --rm -u root -v $(PWD)/dependencies/mongodb-data:/data alpine sh -c 'rm -rf /data/* /data/.*' 2>/dev/null || true
	@rm -rf volumes/gateway4/data/*.db 2>/dev/null || true
	@echo "Cleanup complete"

generate-key: ## Generate a new 64-character encryption key
	@openssl rand -hex 32
