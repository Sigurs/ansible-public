#!/bin/bash
# Test suite run inside the test containers by `make test`, as user "tester".
# $1 = ubuntu | arch. Uses throwaway SSH keys; never touches the real repo.
set -uo pipefail
distro=$1
fail=0
out=$HOME/out.log
pass() { echo "PASS: $*"; }
bad()  { echo "FAIL: $*"; fail=1; }
must()   { local d=$1; shift; if "$@" >"$out" 2>&1; then pass "$d"; else bad "$d"; tail -n 25 "$out"; fi; }
refuse() { local d=$1; shift; if "$@" >"$out" 2>&1; then bad "$d (was NOT refused)"; tail -n 15 "$out"; else pass "$d (refused)"; grep -m2 -iE 'fatal|failed|error' "$out" | cut -c1-200; fi; }

cd "$HOME"
ssh-keygen -q -t ed25519 -N '' -C trusted -f trusted
ssh-keygen -q -t ed25519 -N '' -C rogue -f rogue
mkdir -p .config/git
echo "tester@test namespaces=\"git\" $(cat trusted.pub)" > .config/git/allowed_signers
git config --global gpg.ssh.allowedSignersFile "$HOME/.config/git/allowed_signers"
git config --global gpg.format ssh
git config --global user.name tester
git config --global user.email tester@test
git config --global init.defaultBranch master

# Throwaway signed repo made from the project's working tree
mkdir repo && tar -C /src --exclude=.git -cf - . | tar -C repo -xf -
git -C repo init -q --object-format=sha256 && git -C repo add -A
git -C repo -c user.signingkey="$HOME/trusted" commit -qS -m signed

PULL=(ansible-pull --verify-commit -i localhost, -U "$HOME/repo" -d "$HOME/pull")
PUSH=(ansible-playbook -i localhost, -c local)
ansible --version | head -1

# Existing Claude Code settings that the workstations playbook must keep
mkdir -p .claude && echo '{"model": "opus"}' > .claude/settings.json

# --- happy path: pull, then idempotent second pull
must "pull baseline+workstations (signed)" "${PULL[@]}" baseline.yml workstations.yml
must "second pull" "${PULL[@]}" baseline.yml workstations.yml
if grep -qE 'changed=[1-9]' "$out"; then bad "second pull is idempotent"; grep -E 'changed=|changed:' "$out"; else pass "second pull is idempotent"; fi

must "opencode runs"            "$HOME/.opencode/bin/opencode" --version
must "opencode via ~/.local/bin" test "$(readlink -f "$HOME/.local/bin/opencode")" = "$HOME/.opencode/bin/opencode"
must "openspec runs"            "$HOME/.local/bin/openspec" --version
must "gh runs"                  gh --version
must "claude attribution off, other settings kept" python3 -c '
import json, os
s = json.load(open(os.path.expanduser("~/.claude/settings.json")))
assert s == {"model": "opus", "attribution": {"commit": "", "pr": "", "sessionUrl": False}}, s'
echo "  versions: opencode $("$HOME/.opencode/bin/opencode" --version 2>/dev/null) / openspec $("$HOME/.local/bin/openspec" --version 2>/dev/null)"

if [ "$distro" = ubuntu ]; then
  echo "--- apt config"; apt-config dump Unattended-Upgrade::Allowed-Origins Unattended-Upgrade::Automatic-Reboot APT::Periodic
  must "only security origins" test "$(apt-config dump Unattended-Upgrade::Allowed-Origins | grep -c -- '-security";$')" = 3
  must "no non-security origins" bash -c "! apt-config dump Unattended-Upgrade::Allowed-Origins | grep -E -- '-(updates|proposed|backports)\"|codename}\";'"
  must "automatic reboot off" bash -c "apt-config dump Unattended-Upgrade::Automatic-Reboot | grep -q '\"false\"'"
  echo "--- timers"; sudo systemctl show -p TimersCalendar -p RandomizedDelayUSec apt-daily.timer apt-daily-upgrade.timer; sudo systemctl list-timers 'apt-daily*' --no-pager
  must "apt-daily at 01:00"         bash -c "sudo systemctl show -p TimersCalendar apt-daily.timer | grep -q '01:00:00'"
  must "apt-daily-upgrade at 02:00" bash -c "sudo systemctl show -p TimersCalendar apt-daily-upgrade.timer | grep -q '02:00:00'"
  echo "--- AC power condition"; sudo systemctl cat apt-daily-upgrade.service | grep -i acpower || echo "(no ConditionACPower)"
  echo "--- unattended-upgrade dry run"; sudo unattended-upgrade --dry-run --debug 2>&1 | grep -iE 'allowed origins|reboot' | head -5
else
  must "no unattended-upgrades on arch" test ! -e /etc/apt
fi

# --- push mode
must "push --check on clean signed tree" "${PUSH[@]}" --check --limit localhost "$HOME/repo/baseline.yml"
touch repo/junk
refuse "push with untracked file" "${PUSH[@]}" "$HOME/repo/baseline.yml"
rm repo/junk
echo x >> repo/README.md
refuse "push with uncommitted change" "${PUSH[@]}" "$HOME/repo/baseline.yml"
git -C repo checkout -q README.md

# --- bad commits
git -C repo -c user.signingkey="$HOME/rogue" commit -qS --allow-empty -m rogue
refuse "pull of commit signed by untrusted key" "${PULL[@]}" baseline.yml
refuse "push of commit signed by untrusted key" "${PUSH[@]}" "$HOME/repo/baseline.yml"
git -C repo commit -q --allow-empty -m unsigned
refuse "pull of unsigned commit" "${PULL[@]}" baseline.yml
refuse "push of unsigned commit" "${PUSH[@]}" "$HOME/repo/workstations.yml"
refuse "pull without --verify-commit still stopped by verify-signature.yml" ansible-pull -i localhost, -U "$HOME/repo" -d "$HOME/pull2" baseline.yml

echo; [ $fail = 0 ] && echo "ALL PASSED ($distro)" || echo "SOME FAILED ($distro)"
exit $fail
