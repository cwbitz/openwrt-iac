SHELL := /bin/bash
.DEFAULT_GOAL := help

# Extra Ansible vars appended to every playbook invocation, e.g.
#   make deploy ANS_EXTRA='-e wifi_country=US'
ANS_EXTRA ?=
# Restrict a run to one device (any Ansible host pattern). `localhost` is added
# automatically because the playbook's connection-probe play runs on localhost
# (otherwise `--limit <host>` skips it and no credentials are injected), e.g.
#   make deploy ANS_LIMIT=openwrt-side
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

# Management address written into the inventory entry by host-init. Empty writes
# the CHANGE_ME_HOST_IP placeholder, which the deploy preflight rejects until it
# is replaced with the device's real address.
HOST_IP ?=

# Operator knobs for the scaffolding target. They are command-line inputs: a
# value inherited from the environment is called out, because make lets an
# environment variable win over the file default silently.
$(foreach v,HOST HOST_IP,$(if $(filter environment,$(origin $(v))),$(warning $(v) is inherited from the environment; pass $(v)=... explicitly if unintended)))

# Refresh SSH host keys before connecting (REFRESH=1). Useful after a device
# is rebuilt: its new host key would otherwise fail the "host key changed"
# check. hostkey-init scans every inventory host and (re)writes its key into
# the control node's known_hosts. dry-run/deploy call it when set.
REFRESH ?=
# known_hosts file to write (control node). Defaults to OpenSSH's user file.
KNOWN_HOSTS ?= $(HOME)/.ssh/known_hosts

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
# mode 0777). `make install` ensures it and wires it into the shell; `make
# deploy` starts it automatically only when a direct connection fails; the
# internal `ssh-agent-load` target loads the configured keys.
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

# ------------------------------------------------ shared ssh-agent runner ----
# scripts/run-with-ssh-agent.sh is driven entirely by the SSH_AGENT_* variables
# below. The agent is prepared proactively only when a configured key has
# permissions OpenSSH would refuse (e.g. WSL /mnt/c); the runner also retries
# once on a refused-key failure as a safety net.
SSH_AGENT_ENV   ?= $(HOME)/.cache/iac/ssh-agent.env
SSH_AGENT_RUN   ?= $(CURDIR)/scripts/run-with-ssh-agent.sh
# Per-project fork: hostvars holding the control-node private-key paths.
SSH_AGENT_KEY_VARS ?= vault_root_ssh_privkey_file
export SSH_AGENT_ENV
export SSH_AGENT_KEYCHAIN_BIN  := $(KEYCHAIN_BIN)
export SSH_AGENT_ANS_PLAY      := $(ANS_PLAY)
export SSH_AGENT_INVENTORY     := $(INV)
export SSH_AGENT_LOAD_PLAYBOOK := playbooks/ssh_agent_load.yml

# (shared) Probe: exit 0 when a configured private key has unsafe permissions
# (group/other bits set, e.g. 0777), i.e. OpenSSH would refuse it.
SSH_AGENT_PROBE := ansible-inventory -i $(INV) --list 2>/dev/null | SSH_AGENT_KEY_VARS="$(SSH_AGENT_KEY_VARS)" python3 -c "import json,os,sys; names=os.environ['SSH_AGENT_KEY_VARS'].split(); vs=json.load(sys.stdin).get('_meta',{}).get('hostvars',{}); ks={os.path.expanduser(h.get(v)) for h in vs.values() for v in names if h.get(v)}; sys.exit(0 if any(os.path.isfile(k) and (os.stat(k).st_mode & 0o077) for k in ks) else 1)"

# (shared) Canned recipe: prepare the Keychain ssh-agent. Reuse a loaded agent;
# otherwise start Keychain and load the configured keys. SSH_AGENT_FORCE=1 skips
# the permission probe. Writes SSH_AGENT_ENV for the runner to source.
define SSH_AGENT_PREPARE
	@set -e; \
	mkdir -p "$$(dirname "$(SSH_AGENT_ENV)")"; \
	rm -f "$(SSH_AGENT_ENV)"; \
	if [ -n "$${SSH_AUTH_SOCK:-}" ] && ssh-add -l >/dev/null 2>&1; then \
		echo "ssh-agent: reusing loaded agent"; \
		echo "export SSH_AUTH_SOCK='$$SSH_AUTH_SOCK'" > "$(SSH_AGENT_ENV)"; exit 0; \
	fi; \
	if [ "$(SSH_AGENT_FORCE)" != "1" ] && ! $(SSH_AGENT_PROBE); then \
		echo "ssh-agent: not needed (keys usable or password auth)"; exit 0; \
	fi; \
	echo "ssh-agent: starting Keychain and loading keys"; \
	eval "$$($(KEYCHAIN_BIN) agent start --eval --quiet 2>/dev/null)"; \
	echo "export SSH_AUTH_SOCK='$$SSH_AUTH_SOCK'" > "$(SSH_AGENT_ENV)"; \
	$(ANS_PLAY) -i $(INV) $(SSH_AGENT_LOAD_PLAYBOOK)
endef

# Public API only, listed by `make help`. Internal helpers (ensure-*,
# keychain-*, ssh-agent-load, agent-setup) are not part of the public interface.
.PHONY: help install \
        vault-init host-init vault-edit vault-view \
        dry-run deploy print

# Internal helpers (not listed in `make help`; not part of the public interface).
.PHONY: ensure-sshpass ensure-keychain keychain-fetch verify-keychain-pin \
        ensure-ansible-collections agent-needed agent-fallback agent-ensure \
        agent-check ssh-agent-load agent-setup lint

help: ## Show this help
	@printf '\nUsage: make <target> [VAR=value ...]\n\n'
	@awk 'BEGIN {FS = ":.*?## "} \
		/^[a-zA-Z0-9_-]+:.*?## / { if ($$1 == "help") { hd = $$2; next } \
			printf "  \033[36m%-25s\033[0m %s\n", $$1, $$2 } \
		END { printf "  \033[36m%-25s\033[0m %s\n", "help", hd }' \
		$(MAKEFILE_LIST)
	@printf '\n'

## Setup

# The pinned control-node toolchain lives in .tool-versions (asdf format, read
# by mise, asdf and other managers); this target installs it with whichever
# manager is present, then ensures every prerequisite and the Ansible
# collections. Any failure is fatal.
install: ## Install the pinned toolchain, collections, and control-node dependencies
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
	@$(MAKE) --no-print-directory agent-setup
	@$(MAKE) --no-print-directory ensure-ansible-collections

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

# Internal. Install/refresh the pinned Ansible collections into the
# project-local `collections/` dir (selected by ansible.cfg's `collections_path`,
# which REPLACES the global `~/.ansible/collections`). ansible-galaxy is
# idempotent and version-aware: it no-ops when the pinned versions are present,
# and installs/upgrades to the exact requirements.yml pins otherwise. Always
# project-local, never the global path, so each project pins its own versions.
ensure-ansible-collections:
	@ansible-galaxy collection install -r requirements.yml

# Internal. Append the Keychain agent startup block to ~/.bashrc (idempotent).
# Reached only via `make install`, which wires the agent into the shell.
agent-setup: ensure-keychain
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

host-init: vault-init ## Scaffold host_vars/<HOST> + the inventory entry (HOST default openwrt-main, HOST_IP default CHANGE_ME_HOST_IP)
	@host="$(HOST)"; host="$${host:-openwrt-main}"; ip="$(HOST_IP)"; ip="$${ip:-CHANGE_ME_HOST_IP}"; \
	set -e; \
	[ -e "$(INV)" ] || { python3 $(CURDIR)/scripts/render_clean_template.py inventory/hosts.yml.example "$(INV)"; echo "host-init: created $(INV) from example (comments stripped)"; }; \
	dir="inventory/host_vars/$$host"; \
	mkdir -p "$$dir"; \
	if [ -e "$$dir/main.yml" ]; then \
		echo "host-init: $$dir/main.yml exists, kept"; \
	else \
		python3 $(CURDIR)/scripts/render_clean_template.py inventory/host_vars/example/main.yml "$$dir/main.yml"; \
		echo "host-init: wrote $$dir/main.yml (from example, comment-free)"; \
	fi; \
	if [ -e "$$dir/vault.yml" ]; then \
		echo "host-init: $$dir/vault.yml exists, kept"; \
	else \
		python3 $(CURDIR)/scripts/render_clean_template.py inventory/host_vars/example/vault.yml.example "$$dir/vault.yml"; \
		ansible-vault encrypt "$$dir/vault.yml"; \
		echo "host-init: wrote encrypted $$dir/vault.yml"; \
	fi; \
	python3 $(CURDIR)/scripts/ensure_inventory_host.py "$(INV)" "$$host" --ansible-host "$$ip"; \
	echo "host-init: scaffolded $$dir (ansible_host: $$ip in $(INV))"; \
	echo "host-init: next: make vault-edit VAULT_FILE=$$dir/vault.yml   verify: make print HOST=$$host"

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

vault-edit: vault-init ## Edit a per-host vault (plaintext auto-encrypted first, keys re-sorted alphabetically; VAULT_FILE=<path> or HOST=)
	@host="$(EFFECTIVE_HOST)"; \
	if [ -n "$(VAULT_FILE)" ]; then f="$(VAULT_FILE)"; \
	else \
		test -n "$$host" || { echo "ERROR: cannot determine HOST (inventory has no single host); pass VAULT_FILE=<path> or HOST=<hostname>." >&2; exit 1; }; \
		f="inventory/host_vars/$$host/vault.yml"; \
	fi; \
	if [ ! -f "$$f" ]; then echo "No such vault file: $$f" >&2; exit 1; fi; \
	if grep -q 'ANSIBLE_VAULT' "$$f"; then :; else \
		echo "Encrypting plaintext $$f before editing..."; \
		ansible-vault encrypt "$$f" >/dev/null; \
	fi; \
	edit_rc=0; ansible-vault edit "$$f" || edit_rc=$$?; \
	if [ $$edit_rc -eq 0 ]; then \
		b=$$(mktemp); a=$$(mktemp); rc=0; \
		ansible-vault view "$$f" > "$$b" || rc=1; \
		if [ $$rc -eq 0 ]; then cp "$$b" "$$a" || rc=1; fi; \
		if [ $$rc -eq 0 ]; then keys=$$(python3 $(CURDIR)/scripts/sort_vault_keys.py "$$a") || rc=1; fi; \
		if [ $$rc -ne 0 ]; then \
			echo "ERROR: could not normalise the key order of $$f; it is unchanged (as edited)" >&2; \
		elif ! cmp -s "$$b" "$$a"; then \
			ansible-vault encrypt --output "$$f" "$$a" >/dev/null || rc=1; \
		fi; \
		rm -f "$$b" "$$a"; \
		if [ $$rc -ne 0 ]; then exit $$rc; fi; \
		echo "Encryption successful! (Total keys: $$keys)"; \
	fi; \
	exit $$edit_rc

vault-view: vault-init ## View a per-host vault (read-only; VAULT_FILE=<path> or HOST=)
	@host="$(EFFECTIVE_HOST)"; \
	if [ -n "$(VAULT_FILE)" ]; then f="$(VAULT_FILE)"; \
	else \
		test -n "$$host" || { echo "ERROR: cannot determine HOST (inventory has no single host); pass VAULT_FILE=<path> or HOST=<hostname>." >&2; exit 1; }; \
		f="inventory/host_vars/$$host/vault.yml"; \
	fi; \
	printf '\n\033[1m== %s ==\033[0m\n' "$$f"; \
	if [ ! -f "$$f" ]; then echo "No such vault file: $$f" >&2; exit 1; fi; \
	if grep -q 'ANSIBLE_VAULT' "$$f"; then \
		ansible-vault view "$$f" 2>/dev/null \
			|| { printf '%s\n' "$(VAULT_PASSWORD_HINT)" >&2; exit 1; }; \
	else cat "$$f"; fi

## Keychain (SSH agent fallback)

# Keychain 3 (pinned single-file zipapp) is the fallback long-running ssh-agent
# for private keys whose permissions OpenSSH rejects (WSL /mnt/c, mode 0777).
# The fetch, pin verification, install and key-load targets are internal;
# `install` -> ensure-keychain is the entry point and `agent-setup` (also run by
# `install`) wires the agent into the shell. A download failure is fatal: fetch
# the asset manually and re-run.

# Internal. Download the pinned asset into the cache (self-heals a bad cache).
keychain-fetch:
	@set -e; \
	mkdir -p "$(KEYCHAIN_CACHE)"; \
	if [ -f "$(KEYCHAIN_ASSET)" ] \
	   && printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_ASSET)" | sha256sum -c - >/dev/null 2>&1; then \
		exit 0; \
	fi; \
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
ensure-keychain: verify-keychain-pin
	@set -e; \
	if [ -f "$(KEYCHAIN_BIN)" ] \
	   && printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_BIN)" | sha256sum -c - >/dev/null 2>&1; then \
		echo "keychain:  present (v$(KEYCHAIN_VERSION), $(KEYCHAIN_BIN))"; exit 0; \
	fi; \
	mkdir -p "$$(dirname "$(KEYCHAIN_BIN)")"; \
	install -m 0755 "$(KEYCHAIN_ASSET)" "$(KEYCHAIN_BIN)"; \
	echo "keychain installed: $(KEYCHAIN_BIN) (v$(KEYCHAIN_VERSION))"

# (internal) Diagnostic probe: exit 0 when a configured private key would be
# refused by OpenSSH.
agent-needed: vault-init
	@$(SSH_AGENT_PROBE)

# (internal) Prepare the Keychain ssh-agent, probe-gated (Ansible targets).
agent-fallback: ensure-keychain
	$(SSH_AGENT_PREPARE)

# (internal) Prepare the Keychain ssh-agent unconditionally (SSH_AGENT_FORCE=1).
agent-ensure: ensure-keychain
	$(SSH_AGENT_PREPARE)
agent-ensure: SSH_AGENT_FORCE := 1

# Internal. Start/reuse the Keychain agent and load each host's configured root
# private key; normally reached via `make deploy`'s automatic fallback.
ssh-agent-load: ensure-keychain
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) -i $(INV) $(SSH_AGENT_LOAD_PLAYBOOK)

# (internal) Ensure the Keychain agent has identities loaded
agent-check: ensure-keychain
	@$(KEYCHAIN_AGENT); \
	if ssh-add -l >/dev/null 2>&1; then \
		echo "ssh-agent: identities loaded"; \
	else \
		echo "ERROR: the Keychain ssh-agent has no identities loaded."; \
		echo "Load the connection keys with: make ssh-agent-load"; \
		exit 1; \
	fi

## Ansible

# Syntax check first, then ansible-lint + yamllint. The syntax check uses a
# temporary copy of the example inventory so it works before hosts.yml exists.
lint: vault-init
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
	# The example main.yml is the template host-init copies: it must carry every
	# operator knob with its project default (stdlib-only script).
	python3 scripts/audit_example_knobs.py

# Refresh every managed host's SSH host key in the control node's known_hosts
# (removing any stale entry first). Also run automatically when REFRESH=1 is set
# on dry-run / deploy.
.PHONY: hostkey-init
hostkey-init: vault-init ## Refresh every managed host's SSH host key in known_hosts
	@set -e; \
	nh="$(KNOWN_HOSTS)"; mkdir -p "$$(dirname "$$nh")"; tmp=$$(mktemp); \
	$(ANS_PLAY) -i $(INV) playbooks/host_keys.yml -e host_keys_out="$$tmp" >/dev/null; \
	mapfile -t lines < <(python3 -c "import json; [print(f\"{t['name']}\t{t['host']}\t{t['port']}\") for t in json.load(open('$$tmp'))]"); \
	rm -f "$$tmp"; \
	if [ "$${#lines[@]}" -eq 0 ]; then echo "ERROR: no hosts resolved from the inventory."; exit 1; fi; \
	for line in "$${lines[@]}"; do \
		name=$$(printf '%s' "$$line" | cut -f1); host=$$(printf '%s' "$$line" | cut -f2); port=$$(printf '%s' "$$line" | cut -f3); \
		echo "host key: $$name ($$host:$$port)"; \
		ssh-keygen -R "$$host" -f "$$nh" >/dev/null 2>&1 || true; \
		if [ "$$port" != "22" ]; then ssh-keygen -R "[$$host]:$$port" -f "$$nh" >/dev/null 2>&1 || true; fi; \
		ssh-keyscan -T 5 -p "$$port" -t rsa,ecdsa,ed25519 "$$host" >> "$$nh" 2>/dev/null || { echo "ERROR: ssh-keyscan failed for $$host:$$port"; exit 1; }; \
	done; \
	echo "host keys refreshed in $$nh"

# --check only previews tasks that support check mode. This role is
# raw/script-based (no Python on the target), so those tasks are reported as
# skipped and the preview is coarse — use it for a sanity check, not a diff.
dry-run: vault-init agent-fallback ## Dry-run (--check --diff; raw/script tasks are skipped; ANS_EXTRA=<extra -e vars>; REFRESH=1 refreshes host keys first)
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@if [ -n "$(REFRESH)" ]; then $(MAKE) --no-print-directory hostkey-init; fi
	@echo "WARNING: raw/script tasks do not support check mode and are reported as skipped;" >&2
	@echo "         this is a coarse preview, not a true diff." >&2
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) playbooks/openwrt.yml $(ANS_LIMIT_ARG) $(ANS_EXTRA) --check --diff

# Keychain is a fallback: the shared agent-fallback starts the agent only when a
# configured private key has permissions OpenSSH would refuse (root password auth
# needs no agent), and the runner retries once on a refused-key failure.
deploy: install vault-init agent-fallback ## Configure the OpenWrt device(s); ANS_LIMIT=<host> to target one; ANS_EXTRA=<extra -e vars>; REFRESH=1 refreshes host keys first
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@if [ -n "$(REFRESH)" ]; then $(MAKE) --no-print-directory hostkey-init; fi
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) playbooks/openwrt.yml $(ANS_LIMIT_ARG) $(ANS_EXTRA)

## Operations

# Print the fully resolved host vars (group_vars + host_vars, vault decrypted)
# for one host. HOST= is optional when the inventory holds exactly one device.
print: vault-init ## Print resolved host vars (incl. decrypted vault)
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@host="$(EFFECTIVE_HOST)"; \
	test -n "$$host" || { echo "ERROR: HOST is required (inventory has no single host), e.g. HOST=openwrt-main"; exit 1; }; \
	echo "Resolved host: $$host"; \
	ansible-inventory -i $(INV) --host "$$host" --yaml
