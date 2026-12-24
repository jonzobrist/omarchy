#!/bin/bash
set -euo pipefail

source "$(dirname "$0")/base-test.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp/home PATH=$tmp/bin:$ROOT/bin:$PATH
mkdir -p "$tmp/bin" "$HOME/.ssh"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/host"
key=$(cut -d' ' -f1,2 "$tmp/host.pub")
export RECORD="desk-unlock 192.0.2.5 $key"

# Drive the prompts. Let OpenSSH interpret the resulting files.
cat > "$tmp/bin/gum" <<'EOF'
#!/bin/bash
case "$*" in
  "input --char-limit "*) echo "$RECORD" ;;
  "input "*) echo "${JUMP:-}" ;;
  "confirm "*) exit "${ANSWER:-0}" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$tmp/bin/gum"
config=$HOME/.ssh/config
pins=$HOME/.ssh/known_hosts_unlock
printf 'Host *\n  User owner\n  ForwardAgent yes\n  StrictHostKeyChecking no\n' > "$tmp/dots"
ln -s "$tmp/dots" "$config"
import() {
  omarchy-security-remote-unlock --import > "$tmp/result" 2>&1
}

if ANSWER=1 import || RECORD="$RECORD ProxyCommand=false" import || JUMP=$'relay\nUser bad' import; then
  fail "reject declined enrollment and SSH directives in untrusted input"
fi
[[ ! -e $pins ]] || fail "declining must not pin a key"
JUMP=relay import || fail "import verified boot key" "$(<"$tmp/result")"
[[ -L $config ]] || fail "import keeps a stowed SSH config"
settings=$(ssh -G -F "$config" desk-unlock 2>/dev/null)
for setting in 'user root' 'hostname 192.0.2.5' 'hostkeyalias desk-unlock' 'proxyjump relay' 'stricthostkeychecking true' 'forwardagent no'; do
  grep -Fqx "$setting" <<< "$settings" || fail "unlock settings win over wildcard defaults" "$setting"
done
grep -q '^userknownhostsfile .*/known_hosts_unlock$' <<< "$settings" || fail "unlock uses separate pins"
ssh-keygen -F desk-unlock -f "$pins" | grep -Fx "desk-unlock $key" || fail "host pin matches the supplied key"
ssh -G -F "$config" desk 2>/dev/null | grep -Fx 'user owner' >/dev/null || fail "ordinary SSH still uses the previous defaults"
pass "OpenSSH distinguishes the boot identity and keeps normal logins unchanged"

cp "$config" "$tmp/before"
cp "$pins" "$tmp/pins"
if import; then fail "never duplicate a configured alias"; fi
cmp "$config" "$tmp/before"
: > "$config"
if import; then fail "never silently replace an existing pin"; fi
cmp "$pins" "$tmp/pins"
pass "reimport preserves existing trust decisions"

# Exercise the real installer in a disposable mount namespace, including its
# absolute paths. Simulate only discovery, package availability and publication.
if ! omarchy-cmd-present bwrap tinysshd-makekey || omarchy-pkg-missing mkinitcpio-netconf mkinitcpio-tinyssh mkinitcpio-utils ||
  ! bwrap --ro-bind / / --unshare-user --uid 0 --gid 0 true 2>/dev/null; then
  skip "host recovery requires user namespaces, bubblewrap and the remote unlock packages"
  exit 0
fi

mkdir -p "$tmp/net/eno1/device/driver/module" "$tmp/shims"
printf '1\n' > "$tmp/net/eno1/type"
printf '0\n' > "$tmp/net/eno1/addr_assign_type"
printf '02:00:00:00:01:02\n' > "$tmp/net/eno1/address"
printf 'cryptdevice=UUID=example:root\n' > "$tmp/cmdline"
printf '#!/bin/bash\necho crypto_LUKS\n' > "$tmp/shims/lsblk"
printf '#!/bin/bash\necho systemd-boot\n' > "$tmp/shims/omarchy-boot-backend"
printf '#!/bin/bash\nexit 0\n' > "$tmp/shims/omarchy-pkg-add"
cat > "$tmp/shims/omarchy-boot-rebuild" <<'EOF'
#!/bin/bash
if [[ -e /run/fail ]]; then
  rm /run/fail
  exit 1
fi
touch /run/rebuilt
EOF
chmod +x "$tmp/shims/"*
bwrap --ro-bind / / --unshare-user --uid 0 --gid 0 --unshare-pid --unshare-net --dev /dev --proc /proc \
  --cap-add CAP_NET_ADMIN --cap-add CAP_NET_BIND_SERVICE --cap-add CAP_SYS_ADMIN \
  --bind "$tmp/net" /sys/class/net --ro-bind "$tmp/cmdline" /proc/cmdline \
  --ro-bind "$tmp/shims" /usr/local/bin --tmpfs /run --tmpfs /var/lib \
  --tmpfs /etc --ro-bind /etc/passwd /etc/passwd --ro-bind /etc/group /etc/group \
  bash -eu -s -- "$ROOT/bin/omarchy-security-remote-unlock-host" "$key" <<'EOF'
host=$1
mkdir -p /run/lock /etc/mkinitcpio.conf.d
echo 'HOOKS=(base udev block encrypt filesystems resume)' > /etc/mkinitcpio.conf
touch /etc/mkinitcpio.conf.d/00-test.conf
enable=("$host" enable eno1 192.0.2.5 "" "$2")
touch /run/fail
if "${enable[@]}"; then exit 1; fi
[[ -f /run/rebuilt && ! -e /etc/tinyssh/root_key ]]
"${enable[@]}"
"$host" verify
mv /sys/class/net/eno1 /sys/class/net/eth0
source /etc/initcpio/hooks/omarchy-unlock-network
run_hook
[[ $ip == ":::::eth0:dhcp" && -n $netconf_timeout ]]

# Build over the executable supplied by encryptssh and exercise its
# replacement with BusyBox. There is no Plymouth on a console-only boot.
bwrap --ro-bind /usr /usr --symlink usr/lib /lib64 --symlink usr/lib /lib \
  --ro-bind /etc/initcpio/install/omarchy-unlock-shell /hook --dev /dev --proc /proc \
  --chdir / /usr/bin/bash -eu <<'TEST'
mkdir /bin
ln -s /usr/lib/initcpio/busybox /bin/sh
install -m755 /usr/share/mkinitcpio-utils/utils/shells/cryptsetup_shell /bin/cryptsetup_shell
source /hook
BUILDROOT=/ build
[[ -s /bin/cryptsetup_shell && -x /bin/cryptsetup_shell ]]
echo /dev/vda2 > /.cryptdev
echo root > /.cryptname
echo --allow-discards > /.cryptargs
printf '#!/bin/sh\nexit "$RESULT"\n' > /bin/cryptsetup
ln -s /usr/bin/false /bin/killall
chmod +x /bin/cryptsetup
export PATH=/bin
status=0
RESULT=2 /bin/cryptsetup_shell || status=$?
(( status == 2 ))
[[ ! -e /.done ]]
RESULT=0 /bin/cryptsetup_shell
[[ -e /.done ]]
TEST

# The private network and PID namespaces keep both the listener and
# killall inside this test. Leave a connection open as local unlock wins.
(
  source /etc/initcpio/hooks/tinyssh
  export PATH=/run:$PATH
  ln -s /usr/lib/initcpio/busybox /run/tcpsvd
  unlock_nic=lo
  ip link set lo up
  run_hook
  [[ ! -v unlock_listener ]]
  ip addr add 192.0.2.5/24 dev lo
  run_hook
  for attempt in {1..50}; do
    if { exec 8<>/dev/tcp/192.0.2.5/22; } 2>/dev/null; then break; fi
    sleep 0.02
  done
  read -r -t 2 banner <&8
  [[ $banner == SSH-* ]]
  run_cleanuphook || exit 1
  status=0
  read -r -t 2 reply <&8 || status=$?
  (( status == 1 )) # EOF, not a timeout
  if kill -0 "$unlock_listener" 2>/dev/null; then exit 1; fi
)

before=$("$host" key)
touch /etc/tinyssh/backup
if "$host" verify; then exit 1; fi
rm /etc/tinyssh/backup
touch /run/fail
if "$host" disable; then exit 1; fi
"$host" verify
[[ $("$host" key) == "$before" ]]
mv /etc/tinyssh/sshkeydir /etc/retired
if bash -c 'source /etc/mkinitcpio.conf; source /etc/mkinitcpio.conf.d/zz-omarchy-remote-unlock.conf'; then exit 1; fi
mv /etc/retired /etc/tinyssh/sshkeydir
"$host" disable
"$host" check

# Older installations have no claim on hooks they did not install.
mv /sys/class/net/eth0 /sys/class/net/eno1
"${enable[@]}"
sed -i '\|  /etc/initcpio/hooks/tinyssh$|d; \|  /etc/initcpio/install/omarchy-unlock-shell$|d' /var/lib/omarchy/remote-unlock/inputs
echo local > /etc/initcpio/hooks/tinyssh
echo local > /etc/initcpio/install/omarchy-unlock-shell
if "$host" verify; then exit 1; fi
"$host" disable
[[ $(</etc/initcpio/hooks/tinyssh) == "local" ]]
[[ $(</etc/initcpio/install/omarchy-unlock-shell) == "local" ]]
EOF
pass "remote unlock follows the boot NIC, closes active sessions and restores managed files safely"
