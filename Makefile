SHELL := /bin/bash
.DEFAULT_GOAL := help

ANSIBLE_ARGS ?=

ANS_PLAY := ansible-playbook
INV      := inventory/hosts.yml

export ANSIBLE_VAULT_PASSWORD_FILE := $(HOME)/.config/projects/openwrt-iac/ansible_vault_password
VAULT_FILE ?=
VAULT_PASSWORD_HINT := ERROR: Ansible Vault cannot decrypt this file - the password in $(ANSIBLE_VAULT_PASSWORD_FILE) is missing or incorrect. Restore the original password, or re-encrypt the vault file with the current one.
HOST ?=
HOST_LIMIT_ARG := $(if $(HOST),--limit $(HOST):localhost,)

HOST_IP ?=

$(foreach v,HOST HOST_IP,$(if $(filter environment,$(origin $(v))),$(warning $(v) is inherited from the environment; pass $(v)=... explicitly if unintended)))

KNOWN_HOSTS ?= $(HOME)/.ssh/known_hosts

EFFECTIVE_HOST = $(if $(HOST),$(HOST),$(shell ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c 'import json,sys; h=list(json.load(sys.stdin).get("_meta",{}).get("hostvars",{}) or {}); print(h[0] if len(h)==1 else "")'))

SSHPASS_BIN ?= $(HOME)/.local/bin/sshpass

KEYCHAIN_PIN     := $(CURDIR)/keychain.pin
KEYCHAIN_VERSION := $(shell awk '!/^#/ && NF {print $$1; exit}' $(KEYCHAIN_PIN))
KEYCHAIN_SHA256  := $(shell awk '!/^#/ && NF {print $$2; exit}' $(KEYCHAIN_PIN) | sed 's/^sha256://')
KEYCHAIN_URL     ?= https://github.com/danielrobbins/keychain/releases/download/$(KEYCHAIN_VERSION)/keychain-$(KEYCHAIN_VERSION).pyz
KEYCHAIN_BIN     ?= $(HOME)/.local/bin/keychain
KEYCHAIN_CACHE   ?= $(HOME)/.cache/openwrt-iac
KEYCHAIN_ASSET   := $(KEYCHAIN_CACHE)/keychain-$(KEYCHAIN_VERSION).pyz
KEYCHAIN_AGENT   := eval "$$($(KEYCHAIN_BIN) agent start --eval --quiet 2>/dev/null)"

ANSIBLE_CONFIG ?= ansible.cfg
export ANSIBLE_CONFIG

SSH_AGENT_ENV   ?= $(HOME)/.cache/iac/ssh-agent.env
SSH_AGENT_RUN   ?= $(CURDIR)/scripts/run-with-ssh-agent.sh
SSH_AGENT_KEY_VARS ?= root_ssh_privkey_file
export SSH_AGENT_ENV
export SSH_AGENT_KEYCHAIN_BIN  := $(KEYCHAIN_BIN)
export SSH_AGENT_ANS_PLAY      := $(ANS_PLAY)
export SSH_AGENT_INVENTORY     := $(INV)
export SSH_AGENT_LOAD_PLAYBOOK := playbooks/ssh_agent_load.yml

SSH_AGENT_PROBE := ansible-inventory -i $(INV) --list 2>/dev/null | SSH_AGENT_KEY_VARS="$(SSH_AGENT_KEY_VARS)" python3 -c "import json,os,sys; names=os.environ['SSH_AGENT_KEY_VARS'].split(); vs=json.load(sys.stdin).get('_meta',{}).get('hostvars',{}); ks={os.path.expanduser(h.get(v)) for h in vs.values() for v in names if h.get(v)}; sys.exit(0 if any(os.path.isfile(k) and (os.stat(k).st_mode & 0o077) for k in ks) else 1)"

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

.PHONY: help install \
        vault-init host-init vault-edit vault-view \
        dry-run deploy python-install python-remove print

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

ensure-ansible-collections:
	@ansible-galaxy collection install -r requirements.yml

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

host-init: vault-init ## Scaffold host_vars/<HOST> + the inventory entry (HOST default openwrt-main, HOST_IP default CHANGE_ME_HOST_IP), FORCE=1 replaces an existing entry
	@host="$(HOST)"; host="$${host:-openwrt-main}"; ip="$(HOST_IP)"; ip="$${ip:-CHANGE_ME_HOST_IP}"; \
	set -e; \
	[ -e "$(INV)" ] || { python3 $(CURDIR)/scripts/render_clean_template.py inventory/hosts.yml.example "$(INV)"; echo "host-init: created $(INV) from example (comments stripped)"; }; \
	dir="inventory/host_vars/$$host"; \
	mkdir -p "$$dir"; \
	if [ -e "$$dir/main.yml" ]; then \
		echo "host-init: $$dir/main.yml exists, kept"; \
	else \
		python3 $(CURDIR)/scripts/render_clean_template.py --strip-blank-lines inventory/host_vars/example/main.yml "$$dir/main.yml"; \
		echo "host-init: wrote $$dir/main.yml (from example, comment-free)"; \
	fi; \
	if [ -e "$$dir/vault.yml" ]; then \
		echo "host-init: $$dir/vault.yml exists, kept"; \
	else \
		python3 $(CURDIR)/scripts/render_clean_template.py --strip-blank-lines inventory/host_vars/example/vault.yml.example "$$dir/vault.yml"; \
		python3 $(CURDIR)/scripts/sort_vault_keys.py "$$dir/vault.yml" >/dev/null; \
		ansible-vault encrypt "$$dir/vault.yml"; \
		echo "host-init: wrote encrypted $$dir/vault.yml"; \
	fi; \
	mkdir -p "$$dir/.config"; \
	for item in inventory/host_vars/example/.config/*; do \
		[ -e "$$item" ] || continue; \
		dest="$$dir/.config/$$(basename "$$item")"; \
		if [ -e "$$dest" ]; then \
			echo "host-init: $$dest exists, kept"; \
		else \
			cp -R "$$item" "$$dest"; \
			echo "host-init: wrote $$dest"; \
		fi; \
	done; \
	python3 $(CURDIR)/scripts/ensure_inventory_host.py "$(INV)" "$$host" --ansible-host "$$ip" $(if $(FORCE),--force); \
	echo "host-init: scaffolded $$dir (ansible_host: $$ip in $(INV))"; \
	echo "host-init: next: make vault-edit VAULT_FILE=$$dir/vault.yml   verify: make print HOST=$$host"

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

verify-keychain-pin: keychain-fetch
	@set -e; \
	printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_ASSET)" | sha256sum -c -; \
	echo "keychain pin OK: v$(KEYCHAIN_VERSION)"

ensure-keychain: verify-keychain-pin
	@set -e; \
	if [ -f "$(KEYCHAIN_BIN)" ] \
	   && printf '%s  %s\n' "$(KEYCHAIN_SHA256)" "$(KEYCHAIN_BIN)" | sha256sum -c - >/dev/null 2>&1; then \
		echo "keychain:  present (v$(KEYCHAIN_VERSION), $(KEYCHAIN_BIN))"; exit 0; \
	fi; \
	mkdir -p "$$(dirname "$(KEYCHAIN_BIN)")"; \
	install -m 0755 "$(KEYCHAIN_ASSET)" "$(KEYCHAIN_BIN)"; \
	echo "keychain installed: $(KEYCHAIN_BIN) (v$(KEYCHAIN_VERSION))"

agent-needed: vault-init
	@$(SSH_AGENT_PROBE)

agent-fallback: ensure-keychain
	$(SSH_AGENT_PREPARE)

agent-ensure: ensure-keychain
	$(SSH_AGENT_PREPARE)
agent-ensure: SSH_AGENT_FORCE := 1

ssh-agent-load: ensure-keychain
	@$(KEYCHAIN_AGENT); \
	$(ANS_PLAY) -i $(INV) $(SSH_AGENT_LOAD_PLAYBOOK)

agent-check: ensure-keychain
	@$(KEYCHAIN_AGENT); \
	if ssh-add -l >/dev/null 2>&1; then \
		echo "ssh-agent: identities loaded"; \
	else \
		echo "ERROR: the Keychain ssh-agent has no identities loaded."; \
		echo "Load the connection keys with: make ssh-agent-load"; \
		exit 1; \
	fi

.PHONY: test
test: ## Run the unit tests for the control-node helpers
	pytest -q tests

lint: vault-init validate-knobs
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
	python3 scripts/audit_example_knobs.py
	python3 scripts/check_host_keys.py
	python3 scripts/check_honk_pairing.py
	python3 scripts/check_repo_privacy.py
	python3 scripts/check_script_modes.py
	@tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	PYTHONPYCACHEPREFIX="$$tmp" python3 -m py_compile library/*.py roles/*/files/*.py
	gitleaks dir . --config .gitleaks.toml --no-banner --redact

.PHONY: hostkey-init
hostkey-init: vault-init ## Trust/refresh every inventory host's SSH host key in known_hosts (FORCE=1 replaces a changed key)
	@set -e; \
	test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first." >&2; exit 1; }; \
	nh="$(KNOWN_HOSTS)"; mkdir -p "$$(dirname "$$nh")"; targets=$$(mktemp); tmp=$$(mktemp); pub=$$(mktemp); failures=0; \
	trap 'rm -f "$$targets" "$$tmp" "$$pub"' EXIT; \
	if [ -f "$$nh" ]; then cp "$$nh" "$$tmp"; else : > "$$tmp"; fi; \
	ansible-inventory -i $(INV) --list 2>/dev/null \
		| python3 -c 'import json,sys; hv=json.load(sys.stdin).get("_meta", {}).get("hostvars", {}); [print("\t".join((n, str(v.get("ansible_host") or n), str(v.get("ansible_port") or 22)))) for n, v in sorted(hv.items())]' > "$$targets"; \
	test -s "$$targets" || { echo "ERROR: no hosts resolved from $(INV)." >&2; exit 1; }; \
	while IFS=$$'\t' read -r name host port; do \
		[ -n "$$name" ] || continue; \
		echo "host key: $$name ($$host:$$port)"; \
		if ! keys="$$(ssh-keyscan -T 5 -p "$$port" "$$host" 2>/dev/null)" || [ -z "$$keys" ]; then \
			echo "ERROR: ssh-keyscan returned no host key for $$host:$$port; entry left unchanged" >&2; failures=1; continue; \
		fi; \
		if [ "$$port" = "22" ]; then key="$$host"; else key="[$$host]:$$port"; fi; \
		old=$$(ssh-keygen -F "$$key" -f "$$tmp" 2>/dev/null | awk '!/^#/ && NF {print $$2" "$$3}' | sort); \
		new=$$(printf '%s\n' "$$keys" | awk '{print $$2" "$$3}' | sort); \
	printf '%s\n' "$$keys" | awk '{print $$2" "$$3}' > "$$pub"; \
	ssh-keygen -lf "$$pub" 2>/dev/null | sed 's/^/  fingerprint: /' >&2 || true; \
		if [ -n "$$old" ] && [ -n "$$(comm -23 <(printf '%s\n' "$$old") <(printf '%s\n' "$$new"))" ] && [ "$(FORCE)" != "1" ]; then \
			echo "ERROR: host key changed for $$key; verify the fingerprint, then re-run with FORCE=1" >&2; failures=1; continue; \
		fi; \
		ssh-keygen -R "$$key" -f "$$tmp" >/dev/null 2>&1 || true; \
		printf '%s\n' "$$keys" >> "$$tmp"; \
	done < "$$targets"; \
	chmod 600 "$$tmp"; \
	mv "$$tmp" "$$nh"; \
	rm -f "$$targets"; \
	[ "$$failures" -eq 0 ] || { echo "some host keys were not refreshed; known_hosts updated for the rest" >&2; exit 1; }; \
	echo "host keys refreshed in $$nh"

dry-run: vault-init hostkey-init validate-knobs agent-fallback ## Dry-run (--check --diff; bootstrap and Python service helpers are skipped; ANSIBLE_ARGS=<extra ansible args>)
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@echo "WARNING: bootstrap (raw) and the state-changing Python helpers are skipped in check mode;" >&2
	@echo "         templates and UCI modules preview normally; install the Python runtime first." >&2
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) playbooks/openwrt.yml $(HOST_LIMIT_ARG) $(ANSIBLE_ARGS) --check --diff

deploy: install vault-init hostkey-init validate-knobs agent-fallback ## Configure the OpenWrt device(s); HOST=<host> to target one; ANSIBLE_ARGS=<extra ansible args>
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) playbooks/openwrt.yml $(HOST_LIMIT_ARG) $(ANSIBLE_ARGS)

python-install: vault-init hostkey-init agent-fallback ## Provision only the Python runtime used by the target-side modules; HOST=<host> to target one
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) playbooks/python_bootstrap.yml $(HOST_LIMIT_ARG) $(ANSIBLE_ARGS)

python-remove: vault-init hostkey-init agent-fallback ## Roll back the Python runtime installed by this project; HOST=<host> to target one
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@echo "WARNING: removing the Python runtime makes the target-side Ansible modules unusable until 'make deploy' reinstalls it." >&2
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) playbooks/python_remove.yml $(HOST_LIMIT_ARG) $(ANSIBLE_ARGS)

print: vault-init ## Print resolved host vars (incl. decrypted vault)
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@host="$(EFFECTIVE_HOST)"; \
	test -n "$$host" || { echo "ERROR: HOST is required (inventory has no single host), e.g. HOST=openwrt-main"; exit 1; }; \
	echo "Resolved host: $$host"; \
	ansible-inventory -i $(INV) --host "$$host" --yaml

.PHONY: validate-knobs
validate-knobs: vault-init
	@if [ -f $(INV) ]; then $(ANS_PLAY) -i $(INV) playbooks/validate_knobs.yml; else echo "validate-knobs: $(INV) missing, skipped"; fi
