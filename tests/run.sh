#!/bin/bash
# Test suite run inside the test containers by `make test`, as user "tester".
# $1 = ubuntu | debian | arch. Uses throwaway SSH keys; never touches the real repo.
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

# --- happy path: pull, then idempotent second pull (Debian: only snmpd is supported)
if [ "$distro" != debian ]; then
  must "pull baseline+workstations (signed)" "${PULL[@]}" baseline.yaml workstations.yaml
  must "second pull" "${PULL[@]}" baseline.yaml workstations.yaml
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
else
  # The image has no package lists, and snmpd.yaml --check can't fetch them.
  must "apt-get update" sudo apt-get update
fi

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
fi

if [ "$distro" != arch ]; then
  # --- snmpd: credentials come from a YAML inventory
  inventory() { # $1 = auth password, $2 = privacy password
    cat > "$HOME/inventory.yaml" <<EOF
all:
  hosts:
    localhost:
      ansible_connection: local
      snmpd_user: monitor
      snmpd_auth_password: '$1'
      snmpd_priv_password: '$2'
EOF
  }
  SNMP=(ansible-playbook -i "$HOME/inventory.yaml" --diff "$HOME/repo/snmpd.yaml")
  get() { # $1 = auth password, $2 = privacy password
    snmpget -v3 -l authPriv -u monitor -a SHA-256 -A "$1" -x AES -X "$2" -t 2 -r 1 127.0.0.1 $sysname
  }
  sysname=.1.3.6.1.2.1.1.5.0
  refuse "snmpd without credentials" "${PUSH[@]}" "$HOME/repo/snmpd.yaml"
  inventory short 'priv pass #1'
  refuse "snmpd with a short password" "${SNMP[@]}"
  inventory 'auth pass #1' 'priv pass #1'
  must "snmpd --check before install" "${SNMP[@]}" --check
  must "snmpd" "${SNMP[@]}"
  if grep -q 'pass #1' "$out"; then bad "snmpd hides passwords"; else pass "snmpd hides passwords"; fi
  must "snmpd second run" "${SNMP[@]}"
  if grep -qE 'changed=[1-9]' "$out"; then bad "snmpd is idempotent"; else pass "snmpd is idempotent"; fi
  must "snmp v3 authPriv works" get 'auth pass #1' 'priv pass #1'
  refuse "snmp v3 with wrong password" get 'wrong password' 'priv pass #1'
  refuse "snmp v3 without encryption" snmpget -v3 -l authNoPriv -u monitor -a SHA-256 -A 'auth pass #1' -t 2 -r 1 127.0.0.1 $sysname
  refuse "snmp v2c public" snmpget -v2c -c public -t 2 -r 1 127.0.0.1 $sysname
  must "process names are readable, arguments are not" bash -c "
    walk() { snmpwalk -v3 -l authPriv -u monitor -a SHA-256 -A 'auth pass #1' -x AES -X 'priv pass #1' 127.0.0.1 .1.3.6.1.2.1.25.4.2.1.\$1; }
    walk 2 | grep -q snmpd && walk 5 | grep -q 'No Such'"
  must "snmpd.conf is root-only" test "$(sudo stat -c '%U %a' /etc/snmp/snmpd.conf)" = "root 600"
  inventory 'auth pass #2' 'priv pass #2'
  must "snmpd with new passwords" "${SNMP[@]}"
  must "snmp new passwords work" get 'auth pass #2' 'priv pass #2'
  refuse "snmp old passwords" get 'auth pass #1' 'priv pass #1'
  sudo systemctl restart snmpd
  must "snmp works after a restart" get 'auth pass #2' 'priv pass #2'
else
  must "no unattended-upgrades on arch" test ! -e /etc/apt
fi

# --- push mode
must "push --check on clean signed tree" "${PUSH[@]}" --check --limit localhost "$HOME/repo/baseline.yaml"
touch repo/junk
refuse "push with untracked file" "${PUSH[@]}" "$HOME/repo/baseline.yaml"
rm repo/junk
echo x >> repo/README.md
refuse "push with uncommitted change" "${PUSH[@]}" "$HOME/repo/baseline.yaml"
git -C repo checkout -q README.md

# --- bad commits
git -C repo -c user.signingkey="$HOME/rogue" commit -qS --allow-empty -m rogue
refuse "pull of commit signed by untrusted key" "${PULL[@]}" baseline.yaml
refuse "push of commit signed by untrusted key" "${PUSH[@]}" "$HOME/repo/baseline.yaml"
git -C repo commit -q --allow-empty -m unsigned
refuse "pull of unsigned commit" "${PULL[@]}" baseline.yaml
refuse "push of unsigned commit" "${PUSH[@]}" "$HOME/repo/workstations.yaml"
refuse "pull without --verify-commit still stopped by verify-signature.yaml" ansible-pull -i localhost, -U "$HOME/repo" -d "$HOME/pull2" baseline.yaml

echo; [ $fail = 0 ] && echo "ALL PASSED ($distro)" || echo "SOME FAILED ($distro)"
exit $fail
