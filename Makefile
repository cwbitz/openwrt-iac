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
ANSIBLE_VAULT_PASSWORD := $(HOME)/.config/projects/openwrt-iac/ansible_vault_password
# Per-host vault to edit/view (each device keeps its own); pass it explicitly:
#   make ans-vault-edit VAULT_FILE=inventory/host_vars/<host>/vault.yml
VAULT_FILE ?=

# sshpass (control node) is needed ONLY for root-password logins. Installed
# automatically by check-deps (rootless into ~/.local/bin when there is no
# passwordless sudo).
SSHPASS_BIN ?= $(HOME)/.local/bin/sshpass

# Keychain 3 — pinned long-running ssh-agent manager (version + digest in
# keychain.pin). It is a fallback for when private-key permissions cannot be
# fixed (e.g. WSL /mnt/c, mode 0777) or when tools must share one agent; the
# key loading itself lives in playbooks/ssh-agent-load.yml, because that play
# can fall back to `ssh-add - < key` (stdin), which Keychain cannot.
KEYCHAIN_PIN     := $(CURDIR)/keychain.pin
KEYCHAIN_VERSION := $(shell awk '!/^#/ && NF {print $$1; exit}' $(KEYCHAIN_PIN))
KEYCHAIN_SHA256  := $(shell awk '!/^#/ && NF {print $$2; exit}' $(KEYCHAIN_PIN) | sed 's/^sha256://')
KEYCHAIN_URL     ?= https://github.com/danielrobbins/keychain/releases/download/$(KEYCHAIN_VERSION)/keychain-$(KEYCHAIN_VERSION).pyz
KEYCHAIN_BIN     ?= $(HOME)/.local/bin/keychain
KEYCHAIN_CACHE   ?= $(HOME)/.cache/openwrt-iac
KEYCHAIN_ASSET   := $(KEYCHAIN_CACHE)/keychain-$(KEYCHAIN_VERSION).pyz
# Offline override: point at a pre-downloaded zipapp to skip the fetch.
KEYCHAIN_PYZ     ?=
# Start (or reuse) the Keychain agent in the CURRENT shell; --eval prints the
# SSH_AUTH_SOCK / SSH_AGENT_PID exports on stdout (banner goes to stderr).
KEYCHAIN_AGENT   := eval "$$($(KEYCHAIN_BIN) agent start --eval --quiet 2>/dev/null)"

export ANSIBLE_HOST_KEY_CHECKING = False
# Exported so every recipe (and Ansible's localhost shell tasks) uses this
# project's config; an externally-set value wins (CI points it at
# ci/ansible-ci.cfg, which omits vault_password_file).
ANSIBLE_CONFIG ?= ansible.cfg
export ANSIBLE_CONFIG
export ANSIBLE_VAULT_PASSWORD_FILE := $(ANSIBLE_VAULT_PASSWORD)

.PHONY: help ans-vault-init ans-vault-edit ans-vault-view \
        check-deps install-sshpass-local \
        keychain-fetch verify-keychain-pin check-keychain agent-setup \
        ssh-agent-load check-ssh-agent \
        check-ansible-collections ans-deps ans-deps-tools ans-lint \
        ans-openwrt ans-syntax deploy-all clean

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}'

# -------------------------------------------------------------- Vault ----

ans-vault-init: ## One-time: generate the vault password (idempotent)
	@mkdir -p $(dir $(ANSIBLE_VAULT_PASSWORD))
	@if [ ! -s $(ANSIBLE_VAULT_PASSWORD) ]; then \
		openssl rand -base64 32 > $(ANSIBLE_VAULT_PASSWORD); \
		chmod 600 $(ANSIBLE_VAULT_PASSWORD); \
		echo "vault password generated: $(ANSIBLE_VAULT_PASSWORD) (BACK IT UP in a password manager)"; \
	else \
		echo "vault password exists: $(ANSIBLE_VAULT_PASSWORD)"; \
	fi
	@test "$$(wc -c < $(ANSIBLE_VAULT_PASSWORD))" -ge 44 || { echo "ERROR: vault password too weak"; exit 1; }

ans-vault-edit: ans-vault-init ## Edit a per-host vault; VAULT_FILE=<path> (required)
	@test -n "$(VAULT_FILE)" || { echo "ERROR: VAULT_FILE is required, e.g. VAULT_FILE=inventory/host_vars/<host>/vault.yml"; exit 1; }
	@ansible-vault edit $(VAULT_FILE)

ans-vault-view: ## View a per-host vault (read-only); VAULT_FILE=<path> (required)
	@test -n "$(VAULT_FILE)" || { echo "ERROR: VAULT_FILE is required, e.g. VAULT_FILE=inventory/host_vars/<host>/vault.yml"; exit 1; }
	@ansible-vault view $(VAULT_FILE)

# -------------------------------------------------------------- Ansible ----

# The pinned control-node toolchain lives in .tool-versions (asdf format, read
# by mise, asdf and other managers). This target stays manager-agnostic: it
# installs with whichever manager is present.
ans-deps-tools: ## Install the pinned toolchain via the detected version manager (mise/asdf)
	@if command -v mise >/dev/null 2>&1; then \
		echo "installing pinned toolchain with mise..."; \
		mise install; \
	elif command -v asdf >/dev/null 2>&1; then \
		echo "installing pinned toolchain with asdf..."; \
		asdf install; \
	else \
		echo "ERROR: neither mise nor asdf found on the control node."; \
		echo "Install mise (https://mise.jdx.dev) or asdf (https://asdf-vm.com),"; \
		echo "then re-run 'make ans-deps-tools'."; \
		exit 1; \
	fi

# ansible-core (>= 2.16) is required (fatal when missing). sshpass is needed
# only for root-password logins and is installed automatically (passwordless
# sudo when available, otherwise rootless into ~/.local/bin). openssl and the
# lint tools are advisory. Keep this target version-manager-agnostic — tools are
# resolved from PATH, not assumed to be mise/asdf-specific.
check-deps: ## Ensure control-node prerequisites (auto-installs sshpass; advisories otherwise)
	@command -v ansible-playbook >/dev/null 2>&1 && \
		echo "ansible:   $$(ansible --version 2>/dev/null | head -1)" || { \
		echo "MISSING: ansible-playbook (required, >= 2.16)."; \
		echo "  Install the pinned toolchain with: make ans-deps-tools"; \
		exit 1; }
	@if command -v sshpass >/dev/null 2>&1; then \
		echo "sshpass:   present ($$(command -v sshpass))"; \
	elif [ -x "$(SSHPASS_BIN)" ]; then \
		echo "sshpass:   present ($(SSHPASS_BIN))"; \
	elif sudo -n true >/dev/null 2>&1; then \
		echo "sshpass not found — installing via sudo apt-get..."; \
		sudo -n apt-get install -y sshpass; \
	else \
		echo "sshpass not found and no passwordless sudo — installing rootless into ~/.local..."; \
		$(MAKE) --no-print-directory install-sshpass-local; \
	fi
	@if command -v openssl >/dev/null 2>&1; then \
		echo "openssl:   present (vault secret generation)"; \
	else \
		echo "WARN: openssl not found — required to auto-generate vault secrets."; \
	fi
	@if command -v ansible-lint >/dev/null 2>&1; then \
		echo "ansible-lint: present"; \
	else \
		echo "WARN: ansible-lint not found — 'make ans-lint' skips it."; \
	fi
	@if command -v yamllint >/dev/null 2>&1; then \
		echo "yamllint:  present"; \
	else \
		echo "WARN: yamllint not found — 'make ans-lint' skips it."; \
	fi

install-sshpass-local: ## (internal) install sshpass into ~/.local without root
	@set -e; \
	tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	cd "$$tmp"; \
	apt-get download sshpass >/dev/null 2>&1; \
	dpkg-deb -x sshpass_*.deb root; \
	mkdir -p "$(dir $(SSHPASS_BIN))"; \
	install -m 0755 root/usr/bin/sshpass "$(SSHPASS_BIN)"; \
	echo "sshpass installed: $(SSHPASS_BIN)"

# -------------------------------------------------------------- Keychain ----
# Keychain 3 (pinned single-file zipapp) provides a long-running ssh-agent. It
# is only needed when the private-key permissions cannot be fixed (WSL /mnt/c,
# mode 0777) or when several tools must share one agent. The key loading lives
# in playbooks/ssh-agent-load.yml so it can fall back to stdin.
keychain-fetch: ## (internal) download the pinned Keychain asset into the cache
	@set -e; \
	mkdir -p "$(KEYCHAIN_CACHE)"; \
	if [ -n "$(KEYCHAIN_PYZ)" ] || [ -f "$(KEYCHAIN_ASSET)" ]; then exit 0; fi; \
	echo "downloading keychain $(KEYCHAIN_VERSION)..."; \
	curl -fsSL -o "$(KEYCHAIN_ASSET).tmp" "$(KEYCHAIN_URL)"; \
	mv "$(KEYCHAIN_ASSET).tmp" "$(KEYCHAIN_ASSET)"

verify-keychain-pin: keychain-fetch ## Verify the pinned Keychain asset SHA256 (no install)
	@set -e; \
	src="$(if $(KEYCHAIN_PYZ),$(KEYCHAIN_PYZ),$(KEYCHAIN_ASSET))"; \
	printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$$src" | sha256sum -c -; \
	echo "keychain pin OK: v$(KEYCHAIN_VERSION)"

check-keychain: keychain-fetch ## Ensure the pinned Keychain 3 is installed in ~/.local/bin
	@set -e; \
	if [ -f "$(KEYCHAIN_BIN)" ] \
	   && printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_BIN)" | sha256sum -c - >/dev/null 2>&1; then \
		echo "keychain: v$(KEYCHAIN_VERSION) ($(KEYCHAIN_BIN))"; exit 0; \
	fi; \
	src="$(if $(KEYCHAIN_PYZ),$(KEYCHAIN_PYZ),$(KEYCHAIN_ASSET))"; \
	printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$$src" | sha256sum -c -; \
	mkdir -p "$$(dirname "$(KEYCHAIN_BIN)")"; \
	install -m 0755 "$$src" "$(KEYCHAIN_BIN)"; \
	echo "keychain installed: $(KEYCHAIN_BIN) (v$(KEYCHAIN_VERSION))"

agent-setup: check-keychain ## Append Keychain agent startup to ~/.bashrc (idempotent)
	@set -e; \
	rc="$$HOME/.bashrc"; \
	begin="# >>> openwrt-iac keychain >>>"; \
	end="# <<< openwrt-iac keychain <<<"; \
	touch "$$rc"; \
	if grep -qF "$$begin" "$$rc"; then \
		echo "agent-setup: block already present in $$rc"; exit 0; \
	fi; \
	{ \
		echo ""; \
		echo "$$begin"; \
		echo 'if command -v keychain >/dev/null 2>&1; then'; \
		echo '  eval "$$(keychain agent start --eval --quiet 2>/dev/null)"'; \
		echo 'fi'; \
		echo "$$end"; \
	} >> "$$rc"; \
	echo "agent-setup: appended Keychain block to $$rc (run: source $$rc)"

check-ssh-agent: check-keychain ## Ensure the Keychain agent has identities loaded
	@$(KEYCHAIN_AGENT); \
	if ssh-add -l >/dev/null 2>&1; then \
		echo "ssh-agent: identities loaded"; \
	else \
		echo "ERROR: the Keychain ssh-agent has no identities loaded."; \
		echo "Load them with: make ssh-agent-load"; \
		exit 1; \
	fi

ssh-agent-load: check-keychain ## Load the configured root private keys into the Keychain agent
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) playbooks/ssh-agent-load.yml

check-ansible-collections: ## Ensure required Ansible collections are installed (only if missing)
	@cols="$$(ansible-galaxy collection list 2>/dev/null)"; \
	if printf '%s\n' "$$cols" | grep -qE '^community\.general[[:space:]]' \
	   && printf '%s\n' "$$cols" | grep -qE '^ansible\.posix[[:space:]]'; then \
		echo "ansible collections: present"; \
	else \
		echo "ansible collections: missing — installing"; \
		ansible-galaxy collection install -r requirements.yml -p collections; \
	fi

ans-deps: check-deps check-ansible-collections ## Install control-node prerequisites + collections (only if missing)

ans-syntax: ## Ansible syntax check only (no connection)
	@tmp=$$(mktemp --suffix=.yml); \
	cp inventory/hosts.yml.example $$tmp; \
	trap 'rm -f $$tmp' EXIT; \
	for p in playbooks/*.yml; do \
		$(ANS_PLAY) --syntax-check -i $$tmp "$$p" || exit 1; \
	done

ans-lint: check-deps ## Syntax check + ansible-lint + yamllint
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

ans-openwrt: check-deps check-ansible-collections ans-vault-init ssh-agent-load ## Configure the OpenWrt device(s); ANS_LIMIT=<host> to target one
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) -i $(INV) playbooks/openwrt.yml $(ANS_LIMIT_ARG) $(ANS_EXTRA)

deploy-all: ans-openwrt ## Alias: full device configuration

clean: ## Remove caches and collections
	rm -rf .cache collections .ansible
