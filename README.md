# ansible-public

Public Ansible playbooks for my machines: **pulled** onto a laptop with
`ansible-pull`, or **pushed** to servers with `ansible-playbook`. Inventory,
variables and secrets live in the separate `sigurs/ansible-private` repo.

| Playbook            | What it does | Ubuntu | Debian | Arch |
|---------------------|--------------|:------:|:------:|:----:|
| `baseline.yaml`     | Nightly unattended **security** upgrades. Never reboots: check `/var/run/reboot-required` yourself | ✅ | skipped | skipped |
| `workstations.yaml` | Installs [OpenCode](https://github.com/anomalyco/opencode), [OpenSpec](https://github.com/Fission-AI/OpenSpec) and the [GitHub CLI](https://cli.github.com); turns off Claude Code commit/PR attribution | ✅ | ❌ | ✅ |
| `snmpd.yaml`        | Read-only SNMPv3 agent (encrypted, no community strings) on UDP port 161 | ✅ | ✅ | skipped |

Variables are in [roles/baseline/defaults](roles/baseline/defaults/main.yaml) and
[roles/workstations/defaults](roles/workstations/defaults/main.yaml).

## Setup

The target needs a user with sudo rights, `git` and `ansible-core` ≥ 2.16:

- Ubuntu (24.04+) or Debian (13): `sudo apt install ansible-core git`
- Arch: `sudo pacman -S ansible-core git`

The machine running Ansible must trust the commit signing key. Get the public
key through a channel you trust, not from this repo:

```sh
mkdir -p ~/.config/git
echo '<your-email> namespaces="git" ssh-ed25519 AAAA… <comment>' >> ~/.config/git/allowed_signers
git config --global gpg.ssh.allowedSignersFile ~/.config/git/allowed_signers
```

## Workstation: pull

Run as your normal user, **not** with `sudo` (`-K` asks for your sudo password):

```sh
ansible-pull --verify-commit -K -i localhost, -U https://github.com/sigurs/ansible-public.git baseline.yaml workstations.yaml
```

- Keep `-i localhost,` with its trailing comma, or every play is silently skipped.
- `~/.local/bin` must be on your `PATH`. On Ubuntu, log out and in after the
  first run; on Arch, add it in your shell profile.
- Ansible doesn't upgrade the tools. Use `opencode upgrade`, `openspec install`,
  and `apt` or `pacman` for `gh`.
- If installing `gh` on Arch fails with a 404, run `sudo pacman -Syu` and try again.

## Server: push

```sh
git clone https://github.com/sigurs/ansible-public.git
git clone git@github.com:sigurs/ansible-private.git
cd ansible-public
git verify-commit HEAD                    # check the fresh clone
git config merge.verifySignatures true    # check every later `git pull`

# Dry run; drop --check --diff to apply
ansible-playbook -i ../ansible-private/inventory.yaml -K --check --diff baseline.yaml --limit servers
```

The playbooks target `hosts: all`, so the inventory and `--limit` decide which
machines are affected.

To reuse SSH connections you already have open (`ControlMaster` in
`~/.ssh/config`), set `ANSIBLE_SSH_ARGS="-C"`. This drops Ansible's own
connection sharing, so `ssh` uses yours:

```sh
# Dry run; drop --check --diff to apply
ANSIBLE_SSH_ARGS="-C" ansible-playbook -i inventory.yaml --check --diff snmpd.yaml --limit homelab
```

### SNMP

`snmpd.yaml` needs a user and two passwords for each host or group: see
[inventory.example.yaml](inventory.example.yaml). Encrypt the passwords with
`ansible-vault encrypt_string` and add `-J` when running the playbook.

The role intentionally leaves the firewall alone. Allow UDP port 161 only from
your monitoring host yourself.

## Signed commits

Every commit on `master` must be signed by a key in `allowed_signers`:

- **On each machine**, `--verify-commit` and `merge.verifySignatures` check the
  signature before anything runs. This is the real trust boundary: it holds even
  if the GitHub account or repo is compromised.
- **In every playbook**, [verify-signature.yaml](verify-signature.yaml) refuses
  unsigned commits and uncommitted changes. It is only a safety net, since
  anyone who can push could remove it.
- **On GitHub**, a ruleset on `master` requires signed commits and blocks force
  pushes and deletions.

To sign your commits, add your key on GitHub as a **Signing key** and run:

```sh
git config --global gpg.format ssh
git config --global user.signingkey ~/.ssh/id_ed25519.pub
git config --global commit.gpgsign true
git config core.hooksPath .githooks       # per clone: block unsigned pushes
```

**Don't merge pull requests in the GitHub web UI.** GitHub signs those commits
with its own key, so every machine would refuse them. Merge locally and push.

## Testing

`make test` (or `make test-ubuntu` / `test-debian` / `test-arch`) runs the playbooks in
throwaway containers. It needs rootless `podman` and network access.
