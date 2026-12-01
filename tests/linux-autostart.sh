#!/usr/bin/env bash
set -euo pipefail

fail() { echo "linux-autostart: $*" >&2; exit 1; }
assert_eq() { [[ $1 == "$2" ]] || fail "expected <$2>, got <$1>"; }
assert_file() { [[ -f $1 ]] || fail "missing file: $1"; }
assert_absent() { [[ ! -e $1 && ! -L $1 ]] || fail "unexpected path: $1"; }

test_root=$(mktemp -d)
trap 'rm -rf -- "$test_root"' EXIT
portable="$test_root/portable % with \"quote\", \\slash and \$HOME"
portable_new="$test_root/moved portable"
fake_bin="$test_root/bin"
mkdir -p "$portable/desktop" "$portable_new/desktop" "$fake_bin"
cp desktop/linux/lanlet-service "$portable/lanlet-service"
cp desktop/linux/lanlet-service "$portable_new/lanlet-service"
printf '#!/bin/sh\nexit 0\n' > "$portable/lanlet"
printf '#!/bin/sh\nexit 0\n' > "$portable_new/lanlet"
chmod +x "$portable/lanlet-service" "$portable/lanlet" "$portable_new/lanlet-service" "$portable_new/lanlet"

cat > "$fake_bin/systemctl" <<'SYSTEMCTL'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$FAKE_SYSTEMCTL_LOG"
case $* in
  '--user show-environment') [[ ${FAKE_SYSTEMD_AVAILABLE:-1} == 1 ]] ;;
  '--user show lanlet.service -p FragmentPath --value')
    unit="$XDG_CONFIG_HOME/systemd/user/lanlet.service"
    if [[ -e $unit || -L $unit ]]; then printf '%s\n' "$unit"
    elif [[ -n ${FAKE_FRAGMENT:-} ]]; then printf '%s\n' "$FAKE_FRAGMENT"
    fi ;;
  '--user daemon-reload') [[ ${FAKE_RELOAD_FAIL:-0} == 0 ]] ;;
  '--user disable lanlet.service')
    rm -f -- "$XDG_CONFIG_HOME/systemd/user/default.target.wants/lanlet.service" ;;
  *) exit 0 ;;
esac
SYSTEMCTL
chmod +x "$fake_bin/systemctl"

home="$test_root/home"
config="$test_root/config"
log="$test_root/systemctl.log"
mkdir -p "$home"
: > "$log"
environment=(env "PATH=$fake_bin:$PATH" "HOME=$home" "XDG_CONFIG_HOME=$config" "FAKE_SYSTEMCTL_LOG=$log")
data="$test_root/profile % with \"quote\", \\slash and \$HOME"
unit="$config/systemd/user/lanlet.service"
dropin="$config/systemd/user/lanlet.service.d/90-lanlet-autostart.conf"
link="$config/systemd/user/default.target.wants/lanlet.service"

# Status is read-only for a clean profile.
answer=$("${environment[@]}" "$portable/lanlet-service" autostart status --data "$data" --port 19431 --catalog-port 19430)
assert_eq "$answer" '{"enabled":false,"available":true,"registered":false}'
assert_absent "$config"

# A portable enable creates one persistent unit and never starts a process.
answer=$("${environment[@]}" "$portable/lanlet-service" autostart enable --data "$data" --port 19431 --catalog-port 19430)
assert_eq "$answer" '{"enabled":true,"available":true,"registered":true}'
assert_file "$unit"
[[ -L $link ]] || fail 'missing default.target registration'
grep -Fq '# X-Lanlet-Autostart-Owned=v1' "$unit" || fail 'unit is not ownership marked'
grep -Fq -- '--port 19431 --catalog-port 19430' "$unit" || fail 'ports were not persisted'
grep -Fq '%%' "$unit" || fail 'systemd percent specifier was not escaped'
grep -Fq '\"quote\"' "$unit" || fail 'double quotes were not escaped'
grep -Fq 'ExecStart=:/usr/bin/env' "$unit" || fail 'systemd environment expansion was not disabled'
grep -Fq '$HOME' "$unit" || fail 'literal dollar path was not preserved'
if grep -Eq -- '(^| )(--now|start|restart)( |$)' "$log"; then fail 'enable started or restarted Lanlet'; fi
systemd-analyze verify "$unit" >/dev/null

# If the system removes only the enablement link, status retains enough
# startup-specific state for Settings to offer explicit cleanup.
rm -f "$link"
answer=$("${environment[@]}" "$portable/lanlet-service" autostart status --data "$data" --port 19431 --catalog-port 19430)
assert_eq "$answer" '{"enabled":false,"available":true,"registered":true}'
answer=$("${environment[@]}" "$portable/lanlet-service" autostart enable --data "$data" --port 19431 --catalog-port 19430)
assert_eq "$answer" '{"enabled":true,"available":true,"registered":true}'

# Re-enabling from a moved extraction refreshes executable, assets, profile and
# ports instead of creating a second service.
answer=$("${environment[@]}" "$portable_new/lanlet-service" autostart enable --data "$data" --port 20431 --catalog-port 20430)
assert_eq "$answer" '{"enabled":true,"available":true,"registered":true}'
grep -Fq "$portable_new/lanlet" "$unit" || fail 'moved executable path was not refreshed'
grep -Fq -- '--port 20431 --catalog-port 20430' "$unit" || fail 'updated ports were not persisted'

# Another profile cannot claim or clean the existing profile registration.
answer=$("${environment[@]}" "$portable_new/lanlet-service" autostart status --data "$test_root/other profile" --port 20431 --catalog-port 20430)
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
set +e
answer=$("${environment[@]}" "$portable_new/lanlet-service" autostart disable --data "$test_root/other profile" --port 20431 --catalog-port 20430 2>"$test_root/other-profile.err")
code=$?
set -e
[[ $code -ne 0 ]] || fail 'another profile removed the registration'
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
[[ -L $link ]] || fail 'another profile removed the login symlink'

answer=$("${environment[@]}" "$portable_new/lanlet-service" autostart disable --data "$data" --port 20431 --catalog-port 20430)
assert_eq "$answer" '{"enabled":false,"available":true,"registered":false}'
assert_absent "$unit"
assert_absent "$link"
assert_absent "$config/systemd/user/.lanlet-autostart-state"
if grep -Eq -- '(^| )(stop|--now)( |$)' "$log"; then fail 'disable stopped the running service'; fi

# A separately installed manual service is preserved byte-for-byte. Autostart
# uses and later removes only its own override and one login symlink.
mkdir -p "$(dirname -- "$unit")" "$(dirname -- "$link")" "$(dirname -- "$dropin")"
cat > "$unit" <<'MANUAL_UNIT'
[Unit]
Description=Lanlet personal Host and local desktop management
After=network.target

[Service]
ExecStart="/manual/lanlet" desktop --assets "/manual/desktop"
Restart=on-failure
RestartSec=3
UMask=0077
NoNewPrivileges=yes

[Install]
WantedBy=default.target
MANUAL_UNIT
printf '[Service]\nEnvironment=KEEP=1\n' > "$(dirname -- "$dropin")/20-manual.conf"
cat > "$(dirname -- "$dropin")/wsl-local.conf" <<'WSL_LOCAL'
[Service]
ExecStart=
ExecStart=/manual/lanlet desktop --assets /manual/desktop --port 19433 --catalog-port 19432
WSL_LOCAL
manual_data="$home/.lanlet"
answer=$("${environment[@]}" "$portable/lanlet-service" autostart status --data "$manual_data" --port 19433 --catalog-port 19432)
assert_eq "$answer" '{"enabled":false,"available":true,"registered":false}'
ln -s "$unit" "$link"
manual_hash=$(sha256sum "$unit" | cut -d ' ' -f 1)
answer=$("${environment[@]}" "$portable/lanlet-service" autostart status --data "$manual_data" --port 19433 --catalog-port 19432)
assert_eq "$answer" '{"enabled":true,"available":true,"registered":true}'
answer=$("${environment[@]}" "$portable/lanlet-service" autostart enable --data "$manual_data" --port 19433 --catalog-port 19432)
assert_eq "$answer" '{"enabled":true,"available":true,"registered":true}'
assert_eq "$(sha256sum "$unit" | cut -d ' ' -f 1)" "$manual_hash"
assert_file "$dropin"
assert_file "$(dirname -- "$dropin")/20-manual.conf"
assert_file "$(dirname -- "$dropin")/wsl-local.conf"
answer=$("${environment[@]}" "$portable/lanlet-service" autostart disable --data "$manual_data" --port 19433 --catalog-port 19432)
assert_eq "$answer" '{"enabled":false,"available":true,"registered":false}'
assert_file "$unit"
assert_file "$(dirname -- "$dropin")/20-manual.conf"
assert_file "$(dirname -- "$dropin")/wsl-local.conf"
assert_absent "$dropin"
assert_absent "$link"

# The legacy disable path also removes UI-created autostart artifacts without
# deleting the installed manual unit.
answer=$("${environment[@]}" "$portable/lanlet-service" autostart enable --data "$manual_data" --port 19433 --catalog-port 19432)
assert_eq "$answer" '{"enabled":true,"available":true,"registered":true}'
"${environment[@]}" "$portable/lanlet-service" disable
assert_file "$unit"
assert_absent "$dropin"
assert_absent "$link"
if grep -Fq -- '--user disable lanlet.service' "$log"; then fail 'legacy disable used generic systemctl disable'; fi

# A foreign override that explicitly selects another data profile is never
# adopted merely because the base unit is the official legacy unit.
printf '[Service]\nEnvironment=LANLET_DATA=/other/profile\n' > "$(dirname -- "$dropin")/30-other-profile.conf"
ln -s "$unit" "$link"
answer=$("${environment[@]}" "$portable/lanlet-service" autostart status --data "$manual_data" --port 19433 --catalog-port 19432)
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
set +e
"${environment[@]}" "$portable/lanlet-service" autostart disable --data "$manual_data" --port 19433 --catalog-port 19432 >/dev/null 2>"$test_root/foreign-profile.err"
code=$?
set -e
[[ $code -ne 0 ]] || fail 'foreign profile override was adopted'
[[ -L $link ]] || fail 'foreign profile login link was removed'
rm -f "$link" "$(dirname -- "$dropin")/30-other-profile.conf"

# A drop-in not marked as Lanlet-owned is never replaced or removed.
printf '[Service]\nEnvironment=FOREIGN=1\n' > "$dropin"
set +e
answer=$("${environment[@]}" "$portable/lanlet-service" autostart enable --data "$data" --port 19431 --catalog-port 19430 2>"$test_root/conflict.err")
code=$?
set -e
[[ $code -ne 0 ]] || fail 'foreign drop-in conflict unexpectedly succeeded'
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
grep -Fq 'FOREIGN=1' "$dropin" || fail 'foreign drop-in was changed'
rm -f "$dropin" "$unit"

# Arbitrary and masked same-named services are conflicts, never Lanlet-owned
# registrations, and are preserved by both mutations.
printf '[Service]\nExecStart=/usr/bin/sleep infinity\n' > "$unit"
ln -s "$unit" "$link"
arbitrary_hash=$(sha256sum "$unit" | cut -d ' ' -f 1)
answer=$("${environment[@]}" "$portable/lanlet-service" autostart status --data "$data" --port 19431 --catalog-port 19430)
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
set +e
"${environment[@]}" "$portable/lanlet-service" autostart disable --data "$data" --port 19431 --catalog-port 19430 >/dev/null 2>"$test_root/arbitrary.err"
code=$?
set -e
[[ $code -ne 0 ]] || fail 'arbitrary unit cleanup unexpectedly succeeded'
assert_eq "$(sha256sum "$unit" | cut -d ' ' -f 1)" "$arbitrary_hash"
[[ -L $link ]] || fail 'arbitrary symlink was removed'
set +e
"${environment[@]}" "$portable/lanlet-service" disable >/dev/null 2>"$test_root/arbitrary-legacy.err"
legacy_code=$?
set -e
[[ $legacy_code -ne 0 ]] || fail 'legacy disable adopted an arbitrary unit'
assert_eq "$(sha256sum "$unit" | cut -d ' ' -f 1)" "$arbitrary_hash"
[[ -L $link ]] || fail 'legacy disable removed an arbitrary symlink'
rm -f "$link" "$unit"
ln -s /dev/null "$unit"
set +e
answer=$("${environment[@]}" "$portable/lanlet-service" autostart enable --data "$data" --port 19431 --catalog-port 19430 2>"$test_root/masked.err")
code=$?
set -e
[[ $code -ne 0 ]] || fail 'masked unit enable unexpectedly succeeded'
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
[[ -L $unit ]] || fail 'masked unit was replaced'
rm -f "$unit"

# Unsupported status is deterministic. Enable fails without writing config;
# disable can still remove an owned local registration while offline.
offline_config="$test_root/offline-config"
offline_log="$test_root/offline.log"
: > "$offline_log"
offline=(env "PATH=$fake_bin:$PATH" "HOME=$home" "XDG_CONFIG_HOME=$offline_config" "FAKE_SYSTEMCTL_LOG=$offline_log" 'FAKE_SYSTEMD_AVAILABLE=0')
answer=$("${offline[@]}" "$portable/lanlet-service" autostart status --data "$data" --port 19431 --catalog-port 19430)
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
set +e
answer=$("${offline[@]}" "$portable/lanlet-service" autostart enable --data "$data" --port 19431 --catalog-port 19430 2>"$test_root/offline.err")
code=$?
set -e
[[ $code -ne 0 ]] || fail 'offline enable unexpectedly succeeded'
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
assert_absent "$offline_config"

online_offline=(env "PATH=$fake_bin:$PATH" "HOME=$home" "XDG_CONFIG_HOME=$offline_config" "FAKE_SYSTEMCTL_LOG=$offline_log")
"${online_offline[@]}" "$portable/lanlet-service" autostart enable --data "$data" --port 19431 --catalog-port 19430 >/dev/null
answer=$("${offline[@]}" "$portable/lanlet-service" autostart disable --data "$data" --port 19431 --catalog-port 19430)
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
assert_absent "$offline_config/systemd/user/lanlet.service"
assert_absent "$offline_config/systemd/user/default.target.wants/lanlet.service"

# Legacy CLI disable recognizes state-owned custom profiles without requiring
# systemctl's broad disable operation.
legacy_owned_config="$test_root/legacy-owned-config"
legacy_owned_log="$test_root/legacy-owned.log"
: > "$legacy_owned_log"
legacy_owned=(env "PATH=$fake_bin:$PATH" "HOME=$home" "XDG_CONFIG_HOME=$legacy_owned_config" "FAKE_SYSTEMCTL_LOG=$legacy_owned_log")
"${legacy_owned[@]}" "$portable/lanlet-service" autostart enable --data "$test_root/custom-owned-profile" --port 20441 --catalog-port 20440 >/dev/null
"${legacy_owned[@]}" "$portable/lanlet-service" disable
assert_absent "$legacy_owned_config/systemd/user/lanlet.service"
assert_absent "$legacy_owned_config/systemd/user/default.target.wants/lanlet.service"
assert_absent "$legacy_owned_config/systemd/user/.lanlet-autostart-state"
if grep -Eq -- '(^| )(--now|stop|disable)( |$)' "$legacy_owned_log"; then fail 'legacy cleanup stopped or broadly disabled a service'; fi

# A failed manager reload rolls the newly staged owned unit back completely.
rollback_config="$test_root/rollback-config"
rollback_log="$test_root/rollback.log"
: > "$rollback_log"
rollback_env=(env "PATH=$fake_bin:$PATH" "HOME=$home" "XDG_CONFIG_HOME=$rollback_config" "FAKE_SYSTEMCTL_LOG=$rollback_log" 'FAKE_RELOAD_FAIL=1')
set +e
answer=$("${rollback_env[@]}" "$portable/lanlet-service" autostart enable --data "$data" --port 19431 --catalog-port 19430 2>"$test_root/rollback.err")
code=$?
set -e
[[ $code -ne 0 ]] || fail 'failed reload unexpectedly enabled autostart'
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
assert_absent "$rollback_config/systemd/user/lanlet.service"
assert_absent "$rollback_config/systemd/user/default.target.wants/lanlet.service"
if find "$rollback_config" -name '.lanlet-autostart-lock' -o -name '.lanlet-autostart-rollback.*' | grep -q .; then
  fail 'failed enable left lock or rollback artifacts'
fi

# Exact state and link ownership allow cancellation after the portable target
# vanished; a swapped link target is still preserved.
stale_config="$test_root/stale-config"
stale_log="$test_root/stale.log"
: > "$stale_log"
stale=(env "PATH=$fake_bin:$PATH" "HOME=$home" "XDG_CONFIG_HOME=$stale_config" "FAKE_SYSTEMCTL_LOG=$stale_log")
"${stale[@]}" "$portable/lanlet-service" autostart enable --data "$data" --port 19431 --catalog-port 19430 >/dev/null
rm -f "$stale_config/systemd/user/lanlet.service"
answer=$("${stale[@]}" "$portable/lanlet-service" autostart status --data "$data" --port 19431 --catalog-port 19430)
assert_eq "$answer" '{"enabled":false,"available":true,"registered":true}'
answer=$("${stale[@]}" "$portable/lanlet-service" autostart disable --data "$data" --port 19431 --catalog-port 19430)
assert_eq "$answer" '{"enabled":false,"available":true,"registered":false}'
assert_absent "$stale_config/systemd/user/default.target.wants/lanlet.service"

"${stale[@]}" "$portable/lanlet-service" autostart enable --data "$data" --port 19431 --catalog-port 19430 >/dev/null
rm -f "$stale_config/systemd/user/lanlet.service" "$stale_config/systemd/user/default.target.wants/lanlet.service"
ln -s /tmp/swapped.service "$stale_config/systemd/user/default.target.wants/lanlet.service"
set +e
answer=$("${stale[@]}" "$portable/lanlet-service" autostart disable --data "$data" --port 19431 --catalog-port 19430 2>"$test_root/swapped.err")
code=$?
set -e
[[ $code -ne 0 ]] || fail 'swapped login link cleanup unexpectedly succeeded'
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
[[ -L $stale_config/systemd/user/default.target.wants/lanlet.service ]] || fail 'swapped link was removed'

# An offline symlink to an unknown unit is reported but left untouched.
unsafe_config="$test_root/unsafe-config"
mkdir -p "$unsafe_config/systemd/user/default.target.wants"
ln -s /tmp/not-lanlet.service "$unsafe_config/systemd/user/default.target.wants/lanlet.service"
unsafe=(env "PATH=$fake_bin:$PATH" "HOME=$home" "XDG_CONFIG_HOME=$unsafe_config" "FAKE_SYSTEMCTL_LOG=$offline_log" 'FAKE_SYSTEMD_AVAILABLE=0')
set +e
answer=$("${unsafe[@]}" "$portable/lanlet-service" autostart disable --data "$data" --port 19431 --catalog-port 19430 2>"$test_root/unsafe.err")
code=$?
set -e
[[ $code -ne 0 ]] || fail 'unsafe offline cleanup unexpectedly succeeded'
assert_eq "$answer" '{"enabled":false,"available":false,"registered":false}'
[[ -L $unsafe_config/systemd/user/default.target.wants/lanlet.service ]] || fail 'unknown symlink was removed'

# Identical concurrent requests serialize and leave a complete registration.
concurrent_config="$test_root/concurrent-config"
concurrent_log="$test_root/concurrent.log"
: > "$concurrent_log"
concurrent=(env "PATH=$fake_bin:$PATH" "HOME=$home" "XDG_CONFIG_HOME=$concurrent_config" "FAKE_SYSTEMCTL_LOG=$concurrent_log")
pids=()
for index in 1 2 3 4 5 6; do
  "${concurrent[@]}" "$portable/lanlet-service" autostart enable --data "$data" --port 19431 --catalog-port 19430 >"$test_root/concurrent-$index.out" &
  pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid"; done
for index in 1 2 3 4 5 6; do assert_eq "$(<"$test_root/concurrent-$index.out")" '{"enabled":true,"available":true,"registered":true}'; done
answer=$("${concurrent[@]}" "$portable/lanlet-service" autostart status --data "$data" --port 19431 --catalog-port 19430)
assert_eq "$answer" '{"enabled":true,"available":true,"registered":true}'
systemd-analyze verify "$concurrent_config/systemd/user/lanlet.service" >/dev/null

# Competing profiles cannot overwrite whichever profile wins the directory
# lock; exactly one registration is accepted.
race_config="$test_root/race-config"
race_log="$test_root/race.log"
: > "$race_log"
race=(env "PATH=$fake_bin:$PATH" "HOME=$home" "XDG_CONFIG_HOME=$race_config" "FAKE_SYSTEMCTL_LOG=$race_log")
set +e
("${race[@]}" "$portable/lanlet-service" autostart enable --data "$test_root/race-a" --port 19431 --catalog-port 19430 >"$test_root/race-a.out" 2>/dev/null; echo $? >"$test_root/race-a.code") &
race_a=$!
("${race[@]}" "$portable/lanlet-service" autostart enable --data "$test_root/race-b" --port 19431 --catalog-port 19430 >"$test_root/race-b.out" 2>/dev/null; echo $? >"$test_root/race-b.code") &
race_b=$!
wait "$race_a"; wait "$race_b"
set -e
codes=$(sort "$test_root/race-a.code" "$test_root/race-b.code" | tr '\n' ' ')
assert_eq "$codes" '0 1 '
[[ $(grep -l '"enabled":true' "$test_root/race-a.out" "$test_root/race-b.out" | wc -l) == 1 ]] || fail 'competing profiles both claimed enabled'

echo 'linux-autostart: PASS'
