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

# Ansible Vault password file (outside the repo), exported under Ansible's own
# env-var name so every ansible-* invocation picks it up.
export ANSIBLE_VAULT_PASSWORD_FILE := $(HOME)/.config/projects/openwrt-iac/ansible_vault_password
# Per-host vault to edit/view (each device keeps its own). Optional: when unset,
# vault-edit / vault-view derive inventory/host_vars/<HOST>/vault.yml from HOST.
# Pass it explicitly to target an arbitrary path:
#   make vault-edit VAULT_FILE=inventory/host_vars/<host>/vault.yml
VAULT_FILE ?=
# Unified operator hint, printed only when a vault command cannot decrypt a
# file (the vault password is missing or does not match).
VAULT_PASSWORD_HINT := ERROR: Ansible Vault cannot decrypt this file - the password in $(ANSIBLE_VAULT_PASSWORD_FILE) is missing or incorrect. Restore the original password, or re-encrypt the vault file with the current one.
# Host name for print / vault-edit / vault-view (and the per-host name for
# host-init). Optional for the vault targets when the inventory holds exactly
# one device.
HOST ?=
ROLE ?= main

# Effective host for the per-host targets: HOST if set, otherwise the single
# inventory host. Resolved at recipe time (after vault-init) so the vault
# password file already exists.
EFFECTIVE_HOST = $(if $(HOST),$(HOST),$(shell ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c 'import json,sys; h=list(json.load(sys.stdin).get("_meta",{}).get("hostvars",{}) or {}); print(h[0] if len(h)==1 else "")'))

# sshpass (control node) is needed ONLY for root-password logins. `make install`
# ensures it (internal ensure-sshpass): passwordless sudo apt-get, else a
# rootless install into ~/.local/bin; failure is fatal.
SSHPASS_BIN ?= $(HOME)/.local/bin/sshpass

# Keychain 3 — pinned long-running ssh-agent manager. It is used ONLY as a
# fallback for private keys whose permissions OpenSSH rejects (e.g. WSL /mnt/c,
# mode 0777). `make install` ensures it; `make agent-setup` wires it into the
# shell; `make deploy` starts it automatically only when a direct connection
# fails; the internal `ssh-agent-load` target loads the configured keys.
# Version + digest live in keychain.pin, kept in sync by Renovate.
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

# Public API only, listed by `make help`. Internal helpers (ensure-*,
# install-sshpass-local, keychain-*, check-deps, check-ansible-collections,
# ssh-agent-load) are intentionally NOT declared here and never shown by `help`.
.PHONY: help install agent-setup \
        vault-init host-init vault-edit vault-view \
        lint dry-run deploy print

help: ## Show targets and overridable variables
	@printf '\nUsage: make <target> [VAR=value ...]\n\n'
	@awk 'BEGIN {FS = ":.*?## "} \
		/^[a-zA-Z0-9_-]+:.*?## / { printf "  \033[36m%-25s\033[0m %s\n", $$1, $$2 }' \
		$(MAKEFILE_LIST)
	@printf '\n\033[1mVariables (override on the command line)\033[0m\n'
	@printf '  \033[36m%-25s\033[0m %s\n' \
		'ANS_LIMIT'      'restrict a run to one device (default: all openwrt hosts)' \
		'ANS_EXTRA'      "extra Ansible -e vars, e.g. ANS_EXTRA='-e wifi_country=US'" \
		'VAULT_FILE'     'per-host vault path for vault-edit / vault-view (optional)' \
		'HOST'           'host for print / vault-*; also host-init (auto if one host)' \
		'ROLE'           'host-init template: main | bypass | ap (default: main)'
	@printf '\n'

## Setup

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

## Vault

vault-init: ## One-time: generate the vault password (idempotent)
	@mkdir -p $(dir $(ANSIBLE_VAULT_PASSWORD_FILE))
	@if [ ! -s $(ANSIBLE_VAULT_PASSWORD_FILE) ]; then \
		openssl rand -base64 32 > $(ANSIBLE_VAULT_PASSWORD_FILE); \
		chmod 600 $(ANSIBLE_VAULT_PASSWORD_FILE); \
		echo "vault password generated: $(ANSIBLE_VAULT_PASSWORD_FILE) (BACK IT UP in a password manager)"; \
	fi
	@test "$$(wc -c < $(ANSIBLE_VAULT_PASSWORD_FILE))" -ge 44 || { echo "ERROR: vault password too weak"; exit 1; }
	@f=""; \
	for c in $$(find inventory -type f -name 'vault*.yml' 2>/dev/null); do \
		if head -c 16 "$$c" | grep -q 'ANSIBLE_VAULT'; then f="$$c"; break; fi; \
	done; \
	if [ -n "$$f" ] && command -v ansible-vault >/dev/null 2>&1; then \
		ansible-vault view "$$f" >/dev/null 2>&1 \
			|| { printf '%s\n' "$(VAULT_PASSWORD_HINT)" >&2; exit 1; }; \
	fi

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

vault-edit: vault-init ## Edit a per-host vault; VAULT_FILE=<path> or HOST= (auto if one host)
	@host="$(EFFECTIVE_HOST)"; \
	if [ -n "$(VAULT_FILE)" ]; then f="$(VAULT_FILE)"; \
	else \
		test -n "$$host" || { echo "ERROR: cannot determine HOST (inventory has no single host); pass VAULT_FILE=<path> or HOST=<hostname>." >&2; exit 1; }; \
		f="inventory/host_vars/$$host/vault.yml"; \
	fi; \
	if [ ! -f "$$f" ]; then echo "No such vault file: $$f" >&2; exit 1; fi; \
	if grep -q 'ANSIBLE_VAULT' "$$f"; then :; else \
		echo "Encrypting plaintext $$f before editing..."; \
		ansible-vault encrypt "$$f"; \
	fi; \
	ansible-vault edit "$$f"

vault-view: vault-init ## View a per-host vault (read-only); VAULT_FILE=<path> or HOST= (auto if one host)
	@host="$(EFFECTIVE_HOST)"; \
	if [ -n "$(VAULT_FILE)" ]; then f="$(VAULT_FILE)"; \
	else \
		test -n "$$host" || { echo "ERROR: cannot determine HOST (inventory has no single host); pass VAULT_FILE=<path> or HOST=<hostname>." >&2; exit 1; }; \
		f="inventory/host_vars/$$host/vault.yml"; \
	fi; \
	if [ ! -f "$$f" ]; then echo "No such vault file: $$f" >&2; exit 1; fi; \
	if grep -q 'ANSIBLE_VAULT' "$$f"; then \
		ansible-vault view "$$f" 2>/dev/null \
			|| { printf '%s\n' "$(VAULT_PASSWORD_HINT)" >&2; exit 1; }; \
	else cat "$$f"; fi

## Keychain (SSH agent fallback)

# Keychain 3 (pinned single-file zipapp) is the fallback long-running ssh-agent
# for private keys whose permissions OpenSSH rejects (WSL /mnt/c, mode 0777).
# The fetch, pin verification, install and key-load targets are internal;
# `install` -> ensure-keychain is the entry point and `agent-setup` is the only
# public agent convenience. A download failure is fatal: fetch the asset
# manually and re-run.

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

# Internal. Start/reuse the Keychain agent and load each host's configured root
# private key; normally reached via `make deploy`'s automatic fallback.
ssh-agent-load: ensure-keychain
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) playbooks/ssh-agent-load.yml

## Ansible

# Syntax check first, then ansible-lint + yamllint. The syntax check uses a
# temporary copy of the example inventory so it works before hosts.yml exists.
lint: vault-init ## Syntax check + ansible-lint + yamllint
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

# --check only previews tasks that support check mode. This role is
# raw/script-based (no Python on the target), so those tasks are reported as
# skipped and the preview is coarse — use it for a sanity check, not a diff.
dry-run: vault-init ## Dry-run (--check --diff); raw/script tasks are skipped
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@echo "WARNING: raw/script tasks do not support check mode and are reported as skipped;" >&2
	@echo "         this is a coarse preview, not a true diff." >&2
	$(ANS_PLAY) -i $(INV) playbooks/openwrt.yml $(ANS_LIMIT_ARG) $(ANS_EXTRA) --check --diff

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

## Operations

# Print the fully resolved host vars (group_vars + host_vars, vault decrypted)
# for one host. HOST= is optional when the inventory holds exactly one device.
print: vault-init ## Print resolved host vars (incl. decrypted vault); HOST= optional if one host
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@host="$(EFFECTIVE_HOST)"; \
	test -n "$$host" || { echo "ERROR: HOST is required (inventory has no single host), e.g. HOST=openwrt-main"; exit 1; }; \
	echo "Resolved host: $$host"; \
	ansible-inventory -i $(INV) --host "$$host" --yaml
