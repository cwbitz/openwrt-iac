SHELL := /bin/bash
.DEFAULT_GOAL := help

# Extra Ansible vars appended to every playbook invocation, e.g.
#   make ans-openwrt ANS_EXTRA='-e wifi_country=US'
ANS_EXTRA ?=
# Restrict a run to one device (any Ansible host pattern). `localhost` is added
# automatically because the playbook's connection-probe play runs on localhost
# (otherwise `--limit <host>` skips it and no credentials are injected), e.g.
#   make ans-openwrt ANS_LIMIT=openwrt-bypass
ANS_LIMIT ?=
ANS_LIMIT_ARG := $(if $(ANS_LIMIT),--limit $(ANS_LIMIT):localhost,)

ANS_PLAY := ansible-playbook
INV      := inventory/hosts.yml

# Vault password file lives OUTSIDE the repo (same convention as proxmox-iac).
VAULT_PASS := $(HOME)/.config/projects/openwrt-iac/vault_pass
VAULT_FILE ?= inventory/group_vars/openwrt/vault.yml

export ANSIBLE_HOST_KEY_CHECKING = False
export ANSIBLE_CONFIG := ansible.cfg
export ANSIBLE_VAULT_PASSWORD_FILE := $(VAULT_PASS)

.PHONY: help ans-vault-init ans-vault-edit ans-vault-view \
        check-ansible-collections ans-deps ans-lint ans-openwrt ans-syntax \
        deploy-all clean

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}'

# -------------------------------------------------------------- Vault ----

ans-vault-init: ## One-time: generate the vault password (idempotent)
	@mkdir -p $(dir $(VAULT_PASS))
	@if [ ! -s $(VAULT_PASS) ]; then \
		openssl rand -base64 32 > $(VAULT_PASS); \
		chmod 600 $(VAULT_PASS); \
		echo "vault password generated: $(VAULT_PASS) (BACK IT UP in a password manager)"; \
	else \
		echo "vault password exists: $(VAULT_PASS)"; \
	fi
	@test "$$(wc -c < $(VAULT_PASS))" -ge 44 || { echo "ERROR: vault password too weak"; exit 1; }

ans-vault-edit: ans-vault-init ## Edit a vault file; VAULT_FILE=<path> (default: group vault)
	@ansible-vault edit $(VAULT_FILE)

ans-vault-view: ## View a vault file (read-only); VAULT_FILE=<path>
	@ansible-vault view $(VAULT_FILE)

# -------------------------------------------------------------- Ansible ----

check-ansible-collections: ## Ensure required Ansible collections are installed (only if missing)
	@cols="$$(ansible-galaxy collection list 2>/dev/null)"; \
	if printf '%s\n' "$$cols" | grep -qE '^community\.general[[:space:]]' \
	   && printf '%s\n' "$$cols" | grep -qE '^ansible\.posix[[:space:]]'; then \
		echo "ansible collections: present"; \
	else \
		echo "ansible collections: missing — installing"; \
		ansible-galaxy collection install -r requirements.yml -p collections; \
	fi

ans-deps: check-ansible-collections ## Install control-node prerequisites (collections)

ans-syntax: ## Ansible syntax check only (no connection)
	@tmp=$$(mktemp --suffix=.yml); \
	cp inventory/hosts.yml.example $$tmp; \
	trap 'rm -f $$tmp' EXIT; \
	for p in playbooks/*.yml; do \
		$(ANS_PLAY) --syntax-check -i $$tmp "$$p" || exit 1; \
	done

ans-lint: ## Syntax check + ansible-lint + yamllint
	@$(MAKE) ans-syntax
	@if command -v ansible-lint >/dev/null 2>&1; then \
		ANSIBLE_LINT_NODEPS=1 ansible-lint -c .ansible-lint .; \
	else \
		echo "WARN: ansible-lint not installed, skipped"; \
	fi
	@if command -v yamllint >/dev/null 2>&1; then \
		yamllint -c .yamllint .; \
	else \
		echo "WARN: yamllint not installed, skipped"; \
	fi

ans-openwrt: check-ansible-collections ans-vault-init ## Configure the OpenWrt device(s); ANS_LIMIT=<host> to target one
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	$(ANS_PLAY) -i $(INV) playbooks/openwrt.yml $(ANS_LIMIT_ARG) $(ANS_EXTRA)

deploy-all: ans-openwrt ## Alias: full device configuration

clean: ## Remove caches and collections
	rm -rf .cache collections .ansible
