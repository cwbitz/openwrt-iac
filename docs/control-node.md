# Control node: toolchain & SSH agent

## Toolchain & version managers (Mandatory)

The pinned control-node toolchain is declared once in **`.tool-versions`** (asdf
format; read by mise, asdf and compatible managers).

- **Single source of truth**: never repeat tool versions. `mise.toml` holds only
  mise tasks and MUST NOT have a `[tools]` section.
- **Manager-agnostic code**: resolve tools from `PATH` (`command -v`) so mise,
  asdf, pipx and a system install all work. `make install` is the single setup
  entry point and installs the pins with whichever manager is present
  (`mise install` / `asdf install`).
- **Prerequisites**: `check-deps` (internal, called only by `install`) treats
  `ansible-core` as fatal and `openssl` / `ansible-lint` / `yamllint` as
  advisory; `ensure-sshpass` installs `sshpass` (passwordless `sudo apt-get`,
  else a rootless install into `~/.local/bin`) and `ensure-keychain`
  SHA256-verifies the pinned Keychain against `keychain.pin` and installs it into
  `~/.local/bin`. Keep these helpers internal (not in `make help`, not in the
  public `.PHONY`).
- **CI**: `.github/workflows/ci.yml` installs the same `.tool-versions` with
  `jdx/mise-action` and runs `sh -n`, the Python helper syntax check, the
  internal `make lint` and `make verify-keychain-pin` against the vault-free
  `ci/` inventory, so local == CI tool versions. Never point CI at a real device
  or vault.

## SSH agent & Keychain (Mandatory)

The connection probe tries the host's configured `users.root.ssh.private_key`
first (`ssh -i` with `IdentitiesOnly`), then a `root` key held by an SSH agent
or a default identity, then the `root` password. The selected credential
reaches Ansible as `ansible_ssh_private_key_file`, the agent, or
`ansible_password`; a password connection still prefers `publickey`.

- **Default (plain key file)**: no agent manager is needed. The probe uses the
  configured path directly.
- **Passphrase-protected key, or permissions NOT fixable (e.g. WSL `/mnt/c` mode
  0777)**: the pinned **Keychain 3** (`keychain.pin`) is the long-running agent.
  `make install` wires it into `~/.bashrc`; the internal `make ssh-agent-load`
  loads each host's explicitly configured `users.root.ssh.private_key` (the
  private-key path is never derived from `users.root.ssh.public_key`).
- Every SSH-consuming target runs through the shared
  `scripts/run-with-ssh-agent.sh`: it prepares the agent only when a configured
  key has permissions OpenSSH would refuse (`agent-needed` probe; `agent-ensure`
  forces it) and retries once on a refused-key failure. The agent is started in
  the same shell as the playbook so `SSH_AUTH_SOCK` reaches Ansible and its
  localhost `shell` tasks.
- Keys whose mode OpenSSH rejects are loaded via stdin (`ssh-add - < key`) by
  `playbooks/ssh_agent_load.yml`, only as an explicit escape hatch:
  `AGENT_ALLOW_INSECURE=1` must be set, otherwise the load fails with a
  `chmod 600` instruction; with it the key is loaded and the warning names an
  unencrypted key. Keychain itself cannot bypass that check. Loaded identities
  expire after `agent_key_lifetime` (default `8h`).
- `keychain.pin` is bumped only by Renovate (version + digest together);
  `make verify-keychain-pin` (also run in CI) confirms the digest.

## SSH host-key verification

`ansible.cfg` sets `host_key_checking = True` and the SSH arguments include
`-o StrictHostKeyChecking=accept-new`. The first connection to a device trusts
and records its key in `~/.ssh/known_hosts`; a key that changes afterwards is
rejected.

After a firmware reflash or a deliberate host-key change, refresh the entry
before deploying:

```sh
make hostkeys
```

The target reads every host and its `ansible_port` from
`ansible-inventory -i inventory/hosts.yml --list`, removes the stale entry
(`host` on port 22, `[host]:port` otherwise) and appends a fresh
`ssh-keyscan -T 5` result after printing its fingerprints. A key that differs
from the trusted one is refused until `FORCE=1` is passed; verify the
fingerprint before overriding it. The scan is retried for a short window before
failing, covering a device still coming up after a reinstall. It fails loudly
when the inventory is empty or no scan returns a key, and `make deploy`/`make
dry-run` run it before connecting. Keep host-key checking enabled for the
managed connection.
