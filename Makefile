SHELL := /bin/bash
.DEFAULT_GOAL := help

# Extra Ansible vars appended to every playbook invocation, e.g.
#   make deploy ANS_EXTRA='-e wifi_country=US'
ANS_EXTRA ?=
# Restrict a run to one device (any Ansible host pattern). `localhost` is added
# automatically because the playbook's connection-probe play runs on localhost
# (otherwise `--limit <host>` skips it and no credentials are injected), e.g.
#   make deploy ANS_LIMIT=openwrt-bypass
ANS_LIMIT ?=
ANS_LIMIT_ARG := $(if $(ANS_LIMIT),--limit $(ANS_LIMIT):localhost,)

ANS_PLAY := ansible-playbook
INV      := inventory/hosts.yml

# Vault password file lives OUTSIDE the repo (same convention as proxmox-iac).
ANSIBLE_VAULT_PASSWORD := $(HOME)/.config/projects/openwrt-iac/ansible_vault_password
# Per-host vault to edit/view (each device keeps its own). The path cannot be
# inferred, so VAULT_FILE stays an explicit operator input:
#   make vault-edit VAULT_FILE=inventory/host_vars/<host>/vault.yml
VAULT_FILE ?=
# Host name (and role template) for `make host-init`.
HOST ?=
ROLE ?= main

# sshpass (control node) is needed ONLY for root-password logins. `make install`
# ensures it (internal ensure-sshpass): passwordless sudo apt-get, else a
# rootless install into ~/.local/bin; failure is fatal.
SSHPASS_BIN ?= $(HOME)/.local/bin/sshpass

# Keychain 3 — pinned long-running ssh-agent manager. It is used ONLY as a
# fallback for private keys whose permissions OpenSSH rejects (e.g. WSL /mnt/c,
# mode 0777). `make install` ensures it; the public agent actions (agent-setup,
# ssh-agent-load) start it manually, and `make deploy` starts it automatically
# only when a direct connection fails. Version + digest live in keychain.pin,
# kept in sync by Renovate.
KEYCHAIN_PIN     := $(CURDIR)/keychain.pin
KEYCHAIN_VERSION := $(shell awk '!/^#/ && NF {print $$1; exit}' $(KEYCHAIN_PIN))
KEYCHAIN_SHA256  := $(shell awk '!/^#/ && NF {print $$2; exit}' $(KEYCHAIN_PIN) | sed 's/^sha256://')
KEYCHAIN_URL     ?= https://github.com/danielrobbins/keychain/releases/download/$(KEYCHAIN_VERSION)/keychain-$(KEYCHAIN_VERSION).pyz
KEYCHAIN_BIN     ?= $(HOME)/.local/bin/keychain
KEYCHAIN_CACHE   ?= $(HOME)/.cache/openwrt-iac
KEYCHAIN_ASSET   := $(KEYCHAIN_CACHE)/keychain-$(KEYCHAIN_VERSION).pyz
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

# Public API only. Internal helpers (ensure-*, keychain-*, check-deps,
# check-ansible-collections, agent-check, install-sshpass-local) are
# intentionally NOT declared here and never shown by `help`.
.PHONY: help vault-init vault-edit vault-view host-init \
        agent-setup ssh-agent-load install lint deploy

help: ## Show targets and overridable variables
	@printf '\nUsage: make <target> [VAR=value ...]\n\n'
	@awk 'BEGIN {FS = ":.*?## "} \
		/^[a-zA-Z0-9_-]+:.*?## / { printf "  \033[36m%-25s\033[0m %s\n", $$1, $$2 }' \
		$(MAKEFILE_LIST)
	@printf '\n\033[1mVariables (override on the command line)\033[0m\n'
	@printf '  \033[36m%-25s\033[0m %s\n' \
		'ANS_LIMIT'      'restrict a run to one device (default: all openwrt hosts)' \
		'ANS_EXTRA'      "extra Ansible -e vars, e.g. ANS_EXTRA='-e wifi_country=US'" \
		'VAULT_FILE'     'per-host vault for vault-edit / vault-view' \
		'HOST'           'host name for host-init (inventory/host_vars/<HOST>/)' \
		'ROLE'           'host-init template: main | bypass | ap (default: main)' \
		'ANSIBLE_CONFIG' 'Ansible config file (default: ansible.cfg)' \
		'SSHPASS_BIN'    'rootless sshpass install path (default: ~/.local/bin/sshpass)' \
		'KEYCHAIN_BIN'   'Keychain install path (default: ~/.local/bin/keychain)' \
		'KEYCHAIN_CACHE' 'Keychain download cache (default: ~/.cache/openwrt-iac)' \
		'KEYCHAIN_URL'   'Keychain download URL override'
	@printf '\n'

## Vault

vault-init: ## One-time: generate the vault password (idempotent)
	@mkdir -p $(dir $(ANSIBLE_VAULT_PASSWORD))
	@if [ ! -s $(ANSIBLE_VAULT_PASSWORD) ]; then \
		openssl rand -base64 32 > $(ANSIBLE_VAULT_PASSWORD); \
		chmod 600 $(ANSIBLE_VAULT_PASSWORD); \
		echo "vault password generated: $(ANSIBLE_VAULT_PASSWORD) (BACK IT UP in a password manager)"; \
	else \
		echo "vault password exists: $(ANSIBLE_VAULT_PASSWORD)"; \
	fi
	@test "$$(wc -c < $(ANSIBLE_VAULT_PASSWORD))" -ge 44 || { echo "ERROR: vault password too weak"; exit 1; }

vault-edit: vault-init ## Edit a per-host vault; VAULT_FILE=<path> (required)
	@test -n "$(VAULT_FILE)" || { echo "ERROR: VAULT_FILE is required, e.g. VAULT_FILE=inventory/host_vars/<host>/vault.yml"; exit 1; }
	@ansible-vault edit $(VAULT_FILE)

vault-view: ## View a per-host vault (read-only); VAULT_FILE=<path> (required)
	@test -n "$(VAULT_FILE)" || { echo "ERROR: VAULT_FILE is required, e.g. VAULT_FILE=inventory/host_vars/<host>/vault.yml"; exit 1; }
	@ansible-vault view $(VAULT_FILE)

host-init: vault-init ## Scaffold host_vars/<HOST> from a role template, vault already encrypted
	@test -n "$(HOST)" || { echo "ERROR: HOST is required, e.g. HOST=openwrt-main"; exit 1; }
	@set -e; \
	case "$(ROLE)" in \
		main)   tpl=example ;; \
		bypass) tpl=example-bypass ;; \
		ap)     tpl=example-ap ;; \
		*) echo "ERROR: ROLE must be main, bypass or ap (got '$(ROLE)')"; exit 1 ;; \
	esac; \
	dir=inventory/host_vars/$(HOST); \
	mkdir -p "$$dir"; \
	if [ -e "$$dir/main.yml" ]; then \
		echo "host-init: $$dir/main.yml exists, kept"; \
	else \
		cp "inventory/host_vars/$$tpl/main.yml" "$$dir/main.yml"; \
		echo "host-init: wrote $$dir/main.yml (from $$tpl)"; \
	fi; \
	if [ -e "$$dir/vault.yml" ]; then \
		echo "host-init: $$dir/vault.yml exists, kept"; \
	else \
		cp inventory/host_vars/example/vault.yml.example "$$dir/vault.yml"; \
		ansible-vault encrypt "$$dir/vault.yml"; \
		echo "host-init: wrote encrypted $$dir/vault.yml"; \
	fi; \
	echo "host-init: edit the secrets with: make vault-edit VAULT_FILE=$$dir/vault.yml"

## Dependencies (single setup entry point)

# The pinned control-node toolchain lives in .tool-versions (asdf format, read
# by mise, asdf and other managers); this target installs it with whichever
# manager is present, then ensures every prerequisite and the Ansible
# collections. Any failure is fatal.
install: ## Install the pinned toolchain, prerequisites and collections (idempotent)
	@if command -v mise >/dev/null 2>&1; then \
		echo "installing pinned toolchain with mise..."; \
		mise install; \
	elif command -v asdf >/dev/null 2>&1; then \
		echo "installing pinned toolchain with asdf..."; \
		asdf install; \
	else \
		echo "ERROR: neither mise nor asdf found on the control node."; \
		echo "Install mise (https://mise.jdx.dev) or asdf (https://asdf-vm.com),"; \
		echo "then re-run 'make install'."; \
		exit 1; \
	fi
	@$(MAKE) --no-print-directory check-deps
	@$(MAKE) --no-print-directory ensure-sshpass
	@$(MAKE) --no-print-directory ensure-keychain
	@$(MAKE) --no-print-directory check-ansible-collections

# Internal. ansible-core (>= 2.16) is fatal; openssl and the lint tools are
# advisory. Keep version-manager-agnostic — tools are resolved from PATH.
check-deps:
	@command -v ansible-playbook >/dev/null 2>&1 && \
		echo "ansible:   $$(ansible --version 2>/dev/null | head -1)" || { \
		echo "MISSING: ansible-playbook (required, >= 2.16)."; \
		echo "  Install the pinned toolchain with: make install"; \
		exit 1; }
	@if command -v openssl >/dev/null 2>&1; then \
		echo "openssl:   present (vault secret generation)"; \
	else \
		echo "WARN: openssl not found — required to auto-generate vault secrets."; \
	fi
	@if command -v ansible-lint >/dev/null 2>&1; then \
		echo "ansible-lint: present"; \
	else \
		echo "WARN: ansible-lint not found — 'make lint' skips it."; \
	fi
	@if command -v yamllint >/dev/null 2>&1; then \
		echo "yamllint:  present"; \
	else \
		echo "WARN: yamllint not found — 'make lint' skips it."; \
	fi

# Internal. sshpass is needed only for root-password logins.
ensure-sshpass:
	@set -e; \
	if command -v sshpass >/dev/null 2>&1; then \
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

# Internal. Rootless sshpass fallback used by ensure-sshpass; fatal when the
# control node lacks apt-get/dpkg-deb.
install-sshpass-local:
	@set -e; \
	if ! command -v apt-get >/dev/null 2>&1 || ! command -v dpkg-deb >/dev/null 2>&1; then \
		echo "Cannot auto-install sshpass (apt-get/dpkg-deb not found on the control node)." >&2; \
		echo "Install sshpass manually, or use a root SSH-agent key." >&2; \
		exit 1; \
	fi; \
	tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	cd "$$tmp"; \
	apt-get download sshpass >/dev/null 2>&1; \
	dpkg-deb -x sshpass_*.deb root; \
	mkdir -p "$(dir $(SSHPASS_BIN))"; \
	install -m 0755 root/usr/bin/sshpass "$(SSHPASS_BIN)"; \
	echo "sshpass installed: $(SSHPASS_BIN)"

# Internal. Install the required Ansible collections only when missing.
check-ansible-collections:
	@cols="$$(ansible-galaxy collection list 2>/dev/null)"; \
	if printf '%s\n' "$$cols" | grep -qE '^community\.general[[:space:]]' \
	   && printf '%s\n' "$$cols" | grep -qE '^ansible\.posix[[:space:]]'; then \
		echo "ansible collections: present"; \
	else \
		echo "ansible collections: missing — installing"; \
		ansible-galaxy collection install -r requirements.yml -p collections; \
	fi

## Keychain (SSH agent fallback)

# Keychain 3 (pinned single-file zipapp) is the fallback long-running ssh-agent
# for private keys whose permissions OpenSSH rejects (WSL /mnt/c, mode 0777).
# The fetch, pin verification and install targets are internal; `install` ->
# ensure-keychain is the entry point. A download failure is fatal: fetch the
# asset manually and re-run.

# Internal. Download the pinned asset into the cache (no checksum, no install).
keychain-fetch:
	@set -e; \
	mkdir -p "$(KEYCHAIN_CACHE)"; \
	if [ -f "$(KEYCHAIN_ASSET)" ]; then exit 0; fi; \
	echo "downloading keychain v$(KEYCHAIN_VERSION)..."; \
	if ! curl -fsSL -o "$(KEYCHAIN_ASSET).tmp" "$(KEYCHAIN_URL)"; then \
		echo "ERROR: failed to download Keychain v$(KEYCHAIN_VERSION)." >&2; \
		echo "  URL: $(KEYCHAIN_URL)" >&2; \
		echo "  Download it manually to: $(KEYCHAIN_ASSET)" >&2; \
		echo "  then re-run 'make install'." >&2; \
		rm -f "$(KEYCHAIN_ASSET).tmp"; \
		exit 1; \
	fi; \
	mv "$(KEYCHAIN_ASSET).tmp" "$(KEYCHAIN_ASSET)"

# Internal. Verify the cached asset against keychain.pin (used by CI).
verify-keychain-pin: keychain-fetch
	@set -e; \
	printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_ASSET)" | sha256sum -c -; \
	echo "keychain pin OK: v$(KEYCHAIN_VERSION)"

# Internal. Ensure the pinned asset is installed (and unmodified) in ~/.local/bin.
ensure-keychain: keychain-fetch
	@set -e; \
	if [ -f "$(KEYCHAIN_BIN)" ] \
	   && printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_BIN)" | sha256sum -c - >/dev/null 2>&1; then \
		echo "keychain:  present (v$(KEYCHAIN_VERSION), $(KEYCHAIN_BIN))"; exit 0; \
	fi; \
	printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_ASSET)" | sha256sum -c -; \
	mkdir -p "$$(dirname "$(KEYCHAIN_BIN)")"; \
	install -m 0755 "$(KEYCHAIN_ASSET)" "$(KEYCHAIN_BIN)"; \
	echo "keychain installed: $(KEYCHAIN_BIN) (v$(KEYCHAIN_VERSION))"

# Internal. Ensure the Keychain agent is installed and has identities loaded
# (merges the former check-keychain + check-ssh-agent).
agent-check: ensure-keychain
	@$(KEYCHAIN_AGENT); \
	if ssh-add -l >/dev/null 2>&1; then \
		echo "ssh-agent: identities loaded"; \
	else \
		echo "ERROR: the Keychain ssh-agent has no identities loaded."; \
		echo "Load them with: make ssh-agent-load"; \
		exit 1; \
	fi

agent-setup: ensure-keychain ## Append Keychain agent startup to ~/.bashrc (idempotent)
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

ssh-agent-load: ensure-keychain ## Load the configured root private keys into the Keychain agent
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) playbooks/ssh-agent-load.yml

## Ansible

# Syntax check first, then ansible-lint + yamllint. The syntax check uses a
# temporary copy of the example inventory so it works before hosts.yml exists.
lint: ## Syntax check + ansible-lint + yamllint
	@tmp=$$(mktemp --suffix=.yml); \
	cp inventory/hosts.yml.example $$tmp; \
	trap 'rm -f $$tmp' EXIT; \
	for p in playbooks/*.yml; do \
		$(ANS_PLAY) --syntax-check -i $$tmp "$$p" || exit 1; \
	done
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

# Keychain is a fallback: deploy first probes with the current credentials
# (root password or an already-loaded agent key) via the standalone probe
# playbook. Only when that probe finds no usable credential does it
# install/start the Keychain agent, load the configured private keys and retry;
# the agent is started in this shell so SSH_AUTH_SOCK reaches the playbook.
deploy: install vault-init ## Configure the OpenWrt device(s); ANS_LIMIT=<host> to target one
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@set -e; \
	if ! $(ANS_PLAY) -i $(INV) playbooks/connectivity-probe.yml $(ANS_EXTRA) >/dev/null 2>&1; then \
		echo "Direct connection failed — starting the Keychain agent fallback and loading the root keys..."; \
		$(KEYCHAIN_AGENT); \
		$(ANS_PLAY) playbooks/ssh-agent-load.yml; \
	fi; \
	$(ANS_PLAY) -i $(INV) playbooks/openwrt.yml $(ANS_LIMIT_ARG) $(ANS_EXTRA)
