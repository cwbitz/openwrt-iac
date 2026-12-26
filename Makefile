SHELL := /bin/bash

SUPPORTED_MAKE_VARS := ANSIBLE_CONFIG ANSIBLE_VAULT_PASSWORD_FILE ANS_PLAY CURDIR DEPLOY_ARG DEPLOY_GROUP DEPLOY_HOSTS EFFECTIVE_HOST FORCE HELP_TARGETS HOME HOST HOST_LIST HOST_LITERAL_BAD HOST_SINGLE_GUARD INV INVENTORY_HOST_COUNT IP KEYCHAIN_AGENT KEYCHAIN_ASSET KEYCHAIN_BIN KEYCHAIN_CACHE KEYCHAIN_PIN KEYCHAIN_SHA256 KEYCHAIN_URL KEYCHAIN_VERSION MAKE MAKECMDGOALS MAKEFILE_LIST ROTATE_APPLY ROTATE_POSITIONAL ROTATE_SECRETS SECRET SHELL SSHPASS_BIN SSH_AGENT_ENV SSH_AGENT_FORCE SSH_AGENT_LOAD_PLAYBOOK SSH_AGENT_PREPARE SSH_AGENT_PROBE SSH_AGENT_RUN TAGS TAGS_ARG VAULT_PASSWORD_HINT comma mktemp secret v
UNKNOWN_MAKE_VARS := $(filter-out $(SUPPORTED_MAKE_VARS),$(foreach v,$(.VARIABLES),$(if $(filter command line,$(origin $(v))),$(v))))
ifneq ($(UNKNOWN_MAKE_VARS),)
$(error unsupported variable(s): $(UNKNOWN_MAKE_VARS))
endif

.DEFAULT_GOAL := help

TAGS ?=
TAGS_ARG = $(if $(TAGS),--tags $(TAGS),)

ANS_PLAY := ansible-playbook
INV      := inventory/hosts.yml

export ANSIBLE_VAULT_PASSWORD_FILE := $(HOME)/.config/projects/openwrt-iac/ansible_vault_password
VAULT_PASSWORD_HINT := ERROR: Ansible Vault cannot decrypt this file - the password in $(ANSIBLE_VAULT_PASSWORD_FILE) is missing or incorrect. Restore the original password, or re-encrypt the vault file with the current one.
HOST ?=
FORCE ?=

comma := ,
HOST_LITERAL_BAD = $(strip $(findstring *,$(HOST))$(findstring ?,$(HOST))$(findstring [,$(HOST))$(findstring ],$(HOST))$(findstring !,$(HOST))$(findstring :,$(HOST)))
$(if $(HOST_LITERAL_BAD),$(error HOST must be comma-separated literal host names (no Ansible pattern syntax); got '$(HOST)'))
$(if $(word 2,$(HOST)),$(error HOST must be comma-separated literal host names (no spaces); got '$(HOST)'))
HOST_LIST = $(strip $(subst $(comma), ,$(HOST)))
HOST_SINGLE_GUARD = test "$$(printf '%s' '$(HOST_LIST)' | wc -w)" -le 1 || { echo "ERROR: this target needs exactly one HOST; got '$(HOST)'." >&2; exit 2; }
DEPLOY_GROUP := openwrt
DEPLOY_HOSTS  = $(if $(HOST),$(HOST),$(shell python3 $(CURDIR)/scripts/deploy_hosts.py $(INV) $(DEPLOY_GROUP) 2>/dev/null))
DEPLOY_ARG    = $(if $(DEPLOY_HOSTS),--limit '$(DEPLOY_HOSTS)$(comma)localhost',)

IP ?=

$(foreach v,HOST IP,$(if $(filter environment,$(origin $(v))),$(warning $(v) is inherited from the environment; pass $(v)=... explicitly if unintended)))


EFFECTIVE_HOST = $(if $(HOST),$(HOST),$(shell ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c 'import json,sys; h=list(json.load(sys.stdin).get("_meta",{}).get("hostvars",{}) or {}); print(h[0] if len(h)==1 else "")'))
INVENTORY_HOST_COUNT = $(or $(shell ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c 'import json,sys; print(len(json.load(sys.stdin).get("_meta",{}).get("hostvars",{}) or {}))' 2>/dev/null),0)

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
export SSH_AGENT_ENV
export SSH_AGENT_KEYCHAIN_BIN  := $(KEYCHAIN_BIN)
export SSH_AGENT_ANS_PLAY      := $(ANS_PLAY)
export SSH_AGENT_INVENTORY     := $(INV)
export SSH_AGENT_LOAD_PLAYBOOK := playbooks/ssh_agent_load.yml

SSH_AGENT_PROBE := ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c "import json,os,sys; vs=json.load(sys.stdin).get('_meta',{}).get('hostvars',{}); ps={((((h.get('users') or {}).get('root') or {}).get('ssh') or {}).get('private_key') or '') for h in vs.values()}; ks={os.path.expanduser(p) for p in ps if p}; sys.exit(0 if any(os.path.isfile(k) and (os.stat(k).st_mode & 0o077) for k in ks) else 1)"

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
        vault-init prep edit view rotate set \
        dry-run deploy python-install python-remove print

.PHONY: ensure-sshpass ensure-keychain keychain-fetch verify-keychain-pin \
        ensure-ansible-collections install-sshpass-local check-deps \
        agent-needed agent-fallback agent-ensure \
        agent-check ssh-agent-load agent-setup lint

HELP_TARGETS := install prep edit view rotate set \
                deploy dry-run print \
                help

help: ## Show this help
	@printf '\nUsage: make <target> [VAR=value ...]\n\n'
	@awk -v order="$(HELP_TARGETS)" 'BEGIN { FS = ":.*?## "; n=split(order, a, " "); for (i=1;i<=n;i++) rank[a[i]]=i } \
		/^[a-zA-Z0-9_-]+:.*?## / { if ($$1 in rank) desc[$$1]=$$2 } \
		END { for (i=1;i<=n;i++) { t=a[i]; if (t in desc) printf "  \033[36m%-25s\033[0m %s\n", t, desc[t] } }' \
		$(MAKEFILE_LIST)
	@printf '\n'
install: ## Install the pinned toolchain, Ansible collections and control-node dependencies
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

prep: vault-init ## Scaffold a device: inventory entry and host_vars pair; HOST=<host>, IP=<address>, FORCE=1 overwrites
	@$(HOST_SINGLE_GUARD); host="$(EFFECTIVE_HOST)"; \
	if [ -z "$$host" ] && [ "$(INVENTORY_HOST_COUNT)" -gt 1 ]; then \
		echo "ERROR: $(INV) holds $(INVENTORY_HOST_COUNT) hosts; pass HOST=<hostname>." >&2; exit 1; \
	fi; \
	[ -n "$$host" ] || host="openwrt-main"; ip="$(IP)"; ip="$${ip:-CHANGE_ME_HOST_IP}"; \
	set -e; \
	[ -e "$(INV)" ] || { python3 $(CURDIR)/scripts/render_clean_template.py inventory/hosts.yml.example "$(INV)"; echo "prep: created $(INV) from example (comments stripped)"; }; \
	dir="inventory/host_vars/$$host"; \
	mkdir -p "$$dir"; \
	if [ -e "$$dir/main.yml" ]; then \
		echo "prep: $$dir/main.yml exists, kept"; \
	else \
		python3 $(CURDIR)/scripts/render_clean_template.py --strip-blank-lines inventory/host_vars/example/main.yml "$$dir/main.yml"; \
		echo "prep: wrote $$dir/main.yml (from example, comment-free)"; \
	fi; \
	if [ -e "$$dir/vault.yml" ]; then \
		echo "prep: $$dir/vault.yml exists, kept"; \
	else \
		python3 $(CURDIR)/scripts/render_clean_template.py --strip-blank-lines inventory/host_vars/example/vault.yml.example "$$dir/vault.yml"; \
		python3 $(CURDIR)/scripts/sort_vault_keys.py "$$dir/vault.yml" >/dev/null; \
		ansible-vault encrypt "$$dir/vault.yml"; \
		echo "prep: wrote encrypted $$dir/vault.yml"; \
	fi; \
	mkdir -p "$$dir/.config"; \
	for item in inventory/host_vars/example/.config/*; do \
		[ -e "$$item" ] || continue; \
		dest="$$dir/.config/$$(basename "$$item")"; \
		if [ -e "$$dest" ]; then \
			echo "prep: $$dest exists, kept"; \
		else \
			cp -R "$$item" "$$dest"; \
			echo "prep: wrote $$dest"; \
		fi; \
	done; \
	python3 $(CURDIR)/scripts/ensure_inventory_host.py "$(INV)" "$$host" --ansible-host "$$ip" $(if $(FORCE),--force); \
	echo "prep: scaffolded $$dir (ansible_host: $$ip in $(INV))"; \
	echo "prep: next: make edit HOST=$$host   verify: make print HOST=$$host"

vault-init:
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

edit: vault-init ## Edit a device's vault, plaintext encrypted first; HOST=<host>
	@$(HOST_SINGLE_GUARD); host="$(EFFECTIVE_HOST)"; \
	test -n "$$host" || { echo "ERROR: cannot determine HOST (inventory has no single host); pass HOST=<hostname>." >&2; exit 1; }; \
	f="inventory/host_vars/$$host/vault.yml"; \
	if [ ! -f "$$f" ]; then echo "No such vault file: $$f" >&2; exit 1; fi; \
	if grep -q 'ANSIBLE_VAULT' "$$f"; then :; else \
		echo "Encrypting plaintext $$f before editing..."; \
		ansible-vault encrypt "$$f" >/dev/null; \
	fi; \
	python3 $(CURDIR)/scripts/edit_vault.py "$$f"

view: vault-init ## Print device vault(s); HOST=<host> (all inventory hosts when omitted)
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first." >&2; exit 1; }
	@set -e; \
	if [ -n "$(HOST_LIST)" ]; then \
		hosts="$(HOST_LIST)"; \
	else \
		hosts=$$(ansible-inventory -i $(INV) --list 2>/dev/null | python3 -c 'import json,sys; hv=json.load(sys.stdin).get("_meta", {}).get("hostvars", {}) or {}; print(" ".join(hv))'); \
	fi; \
	test -n "$$hosts" || { echo "ERROR: no hosts resolved from $(INV)." >&2; exit 1; }; \
	for host in $$hosts; do \
		f="inventory/host_vars/$$host/vault.yml"; \
		printf '\n\033[1m== %s ==\033[0m\n' "$$f"; \
		if [ ! -f "$$f" ]; then echo "No such vault file: $$f" >&2; exit 1; fi; \
		if grep -q 'ANSIBLE_VAULT' "$$f"; then \
			ansible-vault view "$$f" 2>/dev/null \
				|| { printf '%s\n' "$(VAULT_PASSWORD_HINT)" >&2; exit 1; }; \
		else cat "$$f"; fi; \
	done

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
test:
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
	python3 scripts/rotate_vault.py --check-policy rotate_policy.yml
	python3 scripts/check_host_keys.py
	python3 scripts/check_honk_pairing.py
	python3 scripts/check_repo_privacy.py
	python3 scripts/check_script_modes.py
	@tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	PYTHONPYCACHEPREFIX="$$tmp" python3 -m py_compile library/*.py roles/*/files/*.py
	gitleaks dir . --config .gitleaks.toml --no-banner --redact

.PHONY: rebuild-reset
rebuild-reset:
	@if [ -n "$(FORCE)" ]; then \
		echo "FORCE=1: a changed host key will be accepted, cached facts and generated state are dropped"; \
		echo "           delete host-returned secrets from vault.yml (tokens, setup keys) before the first run"; \
		rm -rf .cache/facts; \
	fi

.PHONY: hostkeys
hostkeys: vault-init
	@set -e; \
	test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first." >&2; exit 1; }; \
	nh="$(HOME)/.ssh/known_hosts"; mkdir -p "$$(dirname "$$nh")"; targets=$$(mktemp); tmp=$$(mktemp); pub=$$(mktemp); keep=$$(mktemp); failures=0; \
	trap 'rm -f "$$targets" "$$tmp" "$$pub" "$$keep"' EXIT; \
	if [ -f "$$nh" ]; then cp "$$nh" "$$tmp"; else : > "$$tmp"; fi; \
	if [ -n "$(HOST)" ]; then \
		ansible -i $(INV) --list-hosts '$(HOST)' 2>/dev/null \
			| tail -n +2 | awk '$$1=$$1' | sed '/^$$/d' > "$$keep"; \
		want="$$(printf '%s' '$(HOST_LIST)' | wc -w)"; \
		got="$$(wc -l < "$$keep")"; \
		[ "$$got" -eq "$$want" ] || { echo "ERROR: HOST '$(HOST)' contains a host that is not in $(INV)." >&2; exit 1; }; \
	fi; \
	ansible-inventory -i $(INV) --list 2>/dev/null \
		| python3 -c 'import json,sys; hv=json.load(sys.stdin).get("_meta", {}).get("hostvars", {}); keep=set(open(sys.argv[1]).read().split()) if len(sys.argv) > 1 else set(); [print("\t".join((n, str(v.get("ansible_host") or n), str(v.get("ansible_port") or 22)))) for n, v in sorted(hv.items()) if (n in keep or (not keep and not (v.get("is_test_host") or False)))]' "$$keep" > "$$targets"; \
	test -s "$$targets" || { echo "ERROR: no hosts resolved from $(INV)." >&2; exit 1; }; \
	while IFS=$$'\t' read -r name host port; do \
		[ -n "$$name" ] || continue; \
		echo "host key: $$name ($$host:$$port)"; \
		keys=""; \
		for attempt in 1 2 3 4 5; do \
			keys="$$(ssh-keyscan -T 5 -p "$$port" "$$host" 2>/dev/null | awk '$$2 ~ /^(ssh|ecdsa)-/')" || true; \
			[ -n "$$keys" ] && break; \
			[ "$$attempt" -eq 5 ] || sleep 2; \
		done; \
		if [ -z "$$keys" ]; then \
			echo "ERROR: ssh-keyscan returned no host key for $$host:$$port; entry left unchanged" >&2; failures=1; continue; \
		fi; \
		if [ "$$port" = "22" ]; then key="$$host"; else key="[$$host]:$$port"; fi; \
		old=$$(ssh-keygen -F "$$key" -f "$$tmp" 2>/dev/null | awk '!/^#/ && NF {print $$2" "$$3}' | sort); \
		new=$$(printf '%s\n' "$$keys" | awk '{print $$2" "$$3}' | sort); \
	printf '%s\n' "$$keys" | awk '{print $$2" "$$3}' > "$$pub"; \
	ssh-keygen -lf "$$pub" 2>/dev/null | sed 's/^/  fingerprint: /' >&2 || true; \
		if [ -n "$$old" ] && [ -n "$$(comm -23 <(printf '%s\n' "$$old") <(printf '%s\n' "$$new"))" ]; then \
			if [ "$(FORCE)" != "1" ]; then \
				echo "ERROR: host key changed for $$key; verify the fingerprint, then re-run with FORCE=1" >&2; failures=1; continue; \
			fi; \
			echo "  changed: replacing the recorded key" >&2; \
		fi; \
		ssh-keygen -R "$$key" -f "$$tmp" >/dev/null 2>&1 || true; \
		printf '%s\n' "$$keys" >> "$$tmp"; \
	done < "$$targets"; \
	chmod 600 "$$tmp"; \
	mv "$$tmp" "$$nh"; \
	rm -f "$$targets"; \
	[ "$$failures" -eq 0 ] || { echo "some host keys were not refreshed; known_hosts updated for the rest" >&2; exit 1; }; \
	echo "host keys refreshed in $$nh"

dry-run: vault-init rebuild-reset hostkeys validate-knobs agent-fallback ## Preview the deploy with --check --diff; HOST=<hosts>, TAGS=<tags>
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@test -n "$(DEPLOY_HOSTS)" || { echo "ERROR: every device is is_test_host: true; pass HOST=<name> to target a test device deliberately." >&2; exit 1; }
	@echo "WARNING: bootstrap (raw), package installs and the state-changing Python helpers are skipped in check mode;" >&2
	@echo "         templates and UCI modules preview normally; install the Python runtime first." >&2
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) playbooks/openwrt.yml $(DEPLOY_ARG) $(TAGS_ARG) --check --diff

deploy: install vault-init rebuild-reset hostkeys validate-knobs agent-fallback ## Configure the OpenWrt devices; HOST=<hosts>, TAGS=<tags>; skips is_test_host: true devices unless HOST is given
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@test -n "$(DEPLOY_HOSTS)" || { echo "ERROR: every device is is_test_host: true; pass HOST=<name> to target a test device deliberately." >&2; exit 1; }
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) playbooks/openwrt.yml $(DEPLOY_ARG) $(TAGS_ARG)

python-install: vault-init hostkeys agent-fallback
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) playbooks/python_bootstrap.yml $(DEPLOY_ARG)

python-remove: vault-init hostkeys agent-fallback
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@echo "WARNING: removing the Python runtime makes the target-side Ansible modules unusable until 'make deploy' reinstalls it." >&2
	$(SSH_AGENT_RUN) $(ANS_PLAY) -i $(INV) playbooks/python_remove.yml $(DEPLOY_ARG)

print: vault-init ## Print a device's resolved variables, including decrypted vault values; HOST=<host>
	@test -f $(INV) || { echo "ERROR: $(INV) missing — copy inventory/hosts.yml.example to inventory/hosts.yml first."; exit 1; }
	@host="$(EFFECTIVE_HOST)"; \
	test -n "$$host" || { echo "ERROR: HOST is required (inventory has no single host), e.g. HOST=openwrt-main"; exit 1; }; \
	echo "Resolved host: $$host"; \
	ansible-inventory -i $(INV) --host "$$host" --yaml

.PHONY: validate-knobs
validate-knobs: vault-init
	@if [ -f $(INV) ]; then $(ANS_PLAY) -i $(INV) playbooks/validate_knobs.yml; else echo "validate-knobs: $(INV) missing, skipped"; fi

SECRET ?=
ROTATE_POSITIONAL := $(filter-out rotate,$(MAKECMDGOALS))
ROTATE_SECRETS := $(strip $(subst $(comma), ,$(SECRET)) $(ROTATE_POSITIONAL))
ifneq ($(filter rotate,$(MAKECMDGOALS)),)
$(foreach secret,$(ROTATE_POSITIONAL),$(eval $(secret):; @:))
endif
ROTATE_APPLY := deploy
POLICY := rotate_policy.yml

.PHONY: rotate
rotate: vault-init ## Rotate eligible vault secrets per rotate_policy.yml; make rotate <SECRET>... HOST=<host> (default: all eligible)
	@set -e; hosts="$(strip $(subst $(comma), ,$(DEPLOY_HOSTS)))"; set -- $$hosts; if [ "$$#" -ne 1 ]; then echo "ERROR: rotate needs exactly one HOST; pass HOST=<host>." >&2; exit 2; fi; host="$$1"; \
	python3 $(CURDIR)/scripts/rotate_vault.py "inventory/host_vars/$$host/vault.yml" \
		--policy "$(POLICY)" \
		--backup-dir "backup/vaults/$$host" \
		--host "$$host" \
		--inventory "$(INV)" \
		$(if $(ROTATE_SECRETS),--keys "$(ROTATE_SECRETS)") \
		--apply "$(MAKE) --no-print-directory $(ROTATE_APPLY) HOST=$$host"

SET_APPLY := deploy
SET_POSITIONAL := $(if $(filter set,$(MAKECMDGOALS)),$(filter-out set,$(MAKECMDGOALS)),)
SET_SECRETS := $(strip $(subst $(comma), ,$(SECRET)) $(SET_POSITIONAL))
ifneq ($(filter set,$(MAKECMDGOALS)),)
$(foreach secret,$(SET_POSITIONAL),$(eval $(secret):; @:))
endif

.PHONY: set
set: vault-init ## Set vault secrets from hidden input, then apply; make set <VAULT>... HOST=<host>
	@set -e; hosts="$(strip $(subst $(comma), ,$(DEPLOY_HOSTS)))"; set -- $$hosts; if [ "$$#" -ne 1 ]; then echo "ERROR: set needs exactly one HOST; pass HOST=<host>." >&2; exit 2; fi; host="$$1"; \
	python3 $(CURDIR)/scripts/set_vault_secret.py "inventory/host_vars/$$host/vault.yml" \
		--policy "$(POLICY)" \
		--backup-dir "backup/vaults/$$host" \
		--host "$$host" \
		--inventory "$(INV)" \
		--keys "$(SET_SECRETS)" \
		--apply "$(MAKE) --no-print-directory $(SET_APPLY) HOST=$$host"
