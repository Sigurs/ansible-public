# ansible-public

Public Ansible playbooks for my machines. Every playbook works both ways:
**pulled** onto a laptop with `ansible-pull`, or **pushed** to servers with
`ansible-playbook`. Private configuration (inventory, host/group vars,
secrets) lives in the separate `sigurs/ansible-private` repo and never here.

## Playbooks

| Playbook           | What it does                                                                                                                                       | Ubuntu | Arch |
|--------------------|----------------------------------------------------------------------------------------------------------------------------------------------------|:------:|:----:|
| `baseline.yml`     | Nightly unattended **security** upgrades, no automatic reboot                                                                                      |   ✅   | — (skipped) |
| `workstations.yml` | Installs the latest [OpenCode](https://github.com/anomalyco/opencode) and [OpenSpec](https://github.com/Fission-AI/OpenSpec) binaries if missing; installs the [GitHub CLI](https://cli.github.com) (`gh`); turns off Claude Code commit/PR attribution |   ✅   |  ✅  |

### baseline

- Installs `unattended-upgrades` and allows only the `-security` origins (plus
  Ubuntu Pro ESM security, which is ignored when Pro isn't enabled).
- `Unattended-Upgrade::Automatic-Reboot "false"`: check
  `/var/run/reboot-required` and reboot yourself.
- Moves the systemd timers to run nightly. Package lists are refreshed at
  `baseline_apt_update_time` (default `01:00`) and upgrades are installed at
  `baseline_apt_upgrade_time` (default `02:00`), each with up to 30 minutes of
  random delay. The timers are persistent, so a laptop that was off catches up
  after boot. Ubuntu skips the upgrade run while on battery.

### workstations

- Runs as **your own user** and installs into your home directory. It refuses
  to run as root. Only the GitHub CLI step uses sudo (`-K`).
- Each tool is downloaded from its latest GitHub release and checked against
  the release's `SHA256SUMS`. It is installed only if it isn't there yet.
  Ansible never upgrades it. After that, each tool updates itself:
  - **OpenCode** is installed at `~/.opencode/bin/opencode`, the path OpenCode's
    own updater recognises, and symlinked into `~/.local/bin`. Update with
    `opencode upgrade`. To have it update automatically, set
    `"update": "auto"` in `~/.config/opencode/opencode.json`. The default is
    `notify`.
  - **OpenSpec** is installed at `~/.local/bin/openspec`. Update with
    `openspec install`.
- Installs the **GitHub CLI** (`gh`) with the system package manager:
  - Ubuntu: `gh` from GitHub's apt repository (`/etc/apt/sources.list.d/github-cli.list`,
    key in `/etc/apt/keyrings/githubcli-archive-keyring.gpg`). baseline only
    installs security updates automatically, so `gh` updates with
    `sudo apt upgrade`. The key is downloaded once; if GitHub rotates it,
    delete the key file and run the playbook again.
  - Arch: `github-cli` from the official repos. It updates with `pacman -Syu`.
    The playbook doesn't sync the package database. If the install fails
    with a 404, run `sudo pacman -Syu` and try again.
- Turns off Claude Code's commit and PR attribution (the `Co-Authored-By`
  trailer, the "Generated with Claude Code" line and the session link). It
  sets `attribution` to `{"commit": "", "pr": "", "sessionUrl": false}` in
  `~/.claude/settings.json` and keeps your other settings. It doesn't use the
  shorter `"attribution": false`, because older Claude Code versions ignore
  the whole file when they see it. The file is set to mode `0600` and
  `~/.claude` to `0700`, but only when the setting needs to change.
- `~/.local/bin` must be on your `PATH`. Ubuntu's default `~/.profile` adds it
  if it exists, so log out and in once after the first run. Arch doesn't add
  it by default, so add it in your shell profile.

## Requirements on the target

- `ansible-core` ≥ 2.16 and `git` (`git` is only needed for `ansible-pull`)
  - Ubuntu (24.04+): `sudo apt install ansible-core git`
  - Arch: `sudo pacman -S ansible-core git`
- A user with sudo rights.
- No extra collections: only `ansible.builtin` is used.

## Workstation: pull baseline + workstations

One-time setup: [trust the signing key](#trust-the-signing-key-once-per-machine).

Then run as your normal user, **not** with `sudo`. `-K` asks for your sudo
password, which baseline and the `gh` install need:

```sh
ansible-pull --verify-commit -K -i localhost, -U https://github.com/sigurs/ansible-public.git baseline.yml workstations.yml
```

`ansible-pull` clones the repo to `~/.ansible/pull/<hostname>`, checks that
the checked-out commit is signed by a trusted key (`--verify-commit`), and
only then runs the listed playbooks against the local machine. Keep the
`-i localhost,` (an inline host list; the trailing comma matters). Without it
`ansible-pull` uses the usually missing `/etc/ansible/hosts`, so every play
is silently skipped. Run the same
command again to apply changes. Add `-C <branch>` to test a branch.

## Server: push from a control machine

Use the inventory from `ansible-private`. The playbooks target `hosts: all`,
so the inventory and `--limit` decide which machines are affected:

One-time setup: [trust the signing key](#trust-the-signing-key-once-per-machine), then:

```sh
git clone https://github.com/sigurs/ansible-public.git
git clone git@github.com:sigurs/ansible-private.git
cd ansible-public
git verify-commit HEAD                          # check the fresh clone
git config merge.verifySignatures true          # make every later `git pull` check the signature

# Dry run first
ansible-playbook -i ../ansible-private/inventory.ini -K --check --diff baseline.yml --limit servers

# Apply
ansible-playbook -i ../ansible-private/inventory.ini -K baseline.yml --limit servers
```

`-K` prompts for the remote sudo password. Leave it out if the remote user
has passwordless sudo. `workstations.yml` can be pushed the same way, and it
installs into the home directory of the SSH user.

`ansible-playbook` reads `host_vars/` and `group_vars/` from next to the
inventory file, so the variable overrides below belong in `ansible-private`.

## Signed commits

Every commit on `master` must be signed with an SSH key listed in the
`allowed_signers` file of the machine running Ansible. Ansible refuses to
run anything else. Three layers enforce this:

| Layer | What it does | Blocks |
|---|---|---|
| GitHub ruleset on `master` | *Require signed commits*, block force pushes and deletions | Unsigned pushes to GitHub |
| `ansible-pull --verify-commit` / `merge.verifySignatures` | Checks the commit against the machine's own `allowed_signers` before running or merging | A compromised GitHub account or repo |
| [`verify-signature.yml`](verify-signature.yml), imported first by every playbook | Aborts unless `HEAD` passes `git verify-commit` **and** the working tree has no changes or untracked files | Running local edits, or forgetting the flag |

The second layer is the real trust boundary, because its trust anchor lives
on the machine, outside the repo. Someone who can push to the repo could also
delete `verify-signature.yml`, so that playbook is only a safety net.
Checking the top commit is enough: its signature covers the whole tree, so
every file that runs is vouched for.

### Trust the signing key (once per machine)

Do this as the user that runs `ansible-pull` or `ansible-playbook`. Get the
public key through a channel you trust, not from this repo:

```sh
mkdir -p ~/.config/git
echo '<your-email> namespaces="git" ssh-ed25519 AAAA… <comment>' >> ~/.config/git/allowed_signers
git config --global gpg.ssh.allowedSignersFile ~/.config/git/allowed_signers
```

Requires git ≥ 2.34 and `ssh-keygen` (from openssh).

### Signing your commits

```sh
git config --global gpg.format ssh
git config --global user.signingkey ~/.ssh/id_ed25519.pub   # your signing key
git config --global commit.gpgsign true
git config --global tag.gpgsign true
```

Add the same public key on GitHub under *Settings → SSH and GPG keys* as a
**Signing key**, so GitHub shows the commits as *Verified* and the ruleset
accepts them.

In each clone, enable the [pre-push hook](.githooks/pre-push). It runs
`git verify-commit` on every commit you are about to push and blocks the
push if any of them isn't signed by a key in your `allowed_signers`:

```sh
git config core.hooksPath .githooks
```

The hook only catches mistakes early: it must be enabled per clone and
`git push --no-verify` skips it. The GitHub ruleset and the checks on each
machine are what enforce signing.

### GitHub settings

*Settings → Rules → Rulesets → New branch ruleset*, target the default branch:

- Require signed commits
- Block force pushes
- Restrict deletions

**Don't merge pull requests in the GitHub web UI.** GitHub signs those merge
commits with its own key, which isn't in `allowed_signers`, so every machine
would refuse to run them. Merge locally with a signed commit (or a
fast-forward of signed commits) and push.

## Testing

```sh
make test          # or: make test-ubuntu / make test-arch
```

Needs rootless `podman`. Builds throwaway Ubuntu 24.04 and Arch images
([tests/](tests/)) and mounts the project read-only. Inside each one,
[tests/run.sh](tests/run.sh) commits the working tree into a scratch repo
signed with throwaway SSH keys, then checks:

- `ansible-pull` runs both playbooks, and a second run changes nothing
- OpenCode and OpenSpec install and run
- Claude Code attribution is turned off and existing settings are kept
- on Ubuntu: unattended-upgrades config and nightly timers (systemd runs in
  the container)
- unsigned commits, commits signed by untrusted keys, and dirty trees are
  refused in both pull and push mode

It downloads the real latest OpenCode and OpenSpec releases, so it needs
network access. Base images are pinned by digest in the Containerfiles.

## Variables

| Variable                       | Default                 | Role         |
|--------------------------------|-------------------------|--------------|
| `baseline_apt_update_time`     | `"01:00"`               | baseline     |
| `baseline_apt_upgrade_time`    | `"02:00"`               | baseline     |
| `workstations_github_binaries` | opencode, openspec      | workstations |
