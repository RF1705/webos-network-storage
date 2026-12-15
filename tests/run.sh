#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT HUP INT TERM

STATE_DIR=$TMP_DIR/state
PROFILE_DIR=$STATE_DIR/profiles
CREDENTIAL_DIR=$STATE_DIR/credentials
TEST_BIN=$TMP_DIR/test-bin
mkdir -p "$PROFILE_DIR" "$CREDENTIAL_DIR" "$STATE_DIR/bin" "$TMP_DIR/mounts" "$TMP_DIR/jails" "$TEST_BIN"
REAL_STAT=$(command -v stat)
for command_name in id sed wc tr mkdir chmod ln awk touch rm mv flock grep; do ln -s "$(command -v "$command_name")" "$TEST_BIN/$command_name"; done
# Any stat of an NFS target would be unsafe; fail the test if it is attempted.
cat > "$TEST_BIN/stat" <<EOF
#!/bin/sh
if [ "\${1-}" = -c ] && [ "\${2-}" = %d ]; then
	echo "unexpected filesystem stat" >> "$TMP_DIR/unsafe-stat"
	exit 1
fi
exec "$REAL_STAT" "\$@"
EOF
chmod 0755 "$TEST_BIN/stat"
MOUNTINFO=$TMP_DIR/mountinfo
: > "$MOUNTINFO"
cat > "$TEST_BIN/mountpoint" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 0755 "$TEST_BIN/mountpoint"

HELPER=$ROOT/bin/webos-network-storage
run_helper() {
	WNS_STATE_DIR=$STATE_DIR WNS_MOUNT_ROOT=$TMP_DIR/mounts WNS_JAIL_ROOT=$TMP_DIR/jails WNS_MOUNTINFO=$MOUNTINFO WNS_TEST_MODE=true WNS_ALLOW_UNPRIVILEGED=true WNS_SKIP_PERMISSION_CHECK=true "$HELPER" "$@"
}
expect_failure() { if "$@" >"$TMP_DIR/output" 2>&1; then echo "Expected command to fail: $*" >&2; exit 1; fi; }

cat > "$PROFILE_DIR/games.conf" <<'EOF'
DISPLAY_NAME=Games
PROTOCOL=nfs
SERVER=192.0.2.10
REMOTE_PATH=/games
MOUNT_NAME=games
READ_ONLY=true
AUTO_CONNECT=false
APP_IDS=org.scummvm.scummvm com.retroarch
NFS_VERSION=4
EOF
chmod 0600 "$PROFILE_DIR/games.conf"
run_helper validate games | grep -q "is valid"
sed 's/NFS_VERSION=4/NFS_VERSION=3/;s#REMOTE_PATH=/games#REMOTE_PATH=/export/games#' "$PROFILE_DIR/games.conf" > "$PROFILE_DIR/nfs3.conf"
run_helper validate nfs3 | grep -q "is valid"
sed 's/NFS_VERSION=4/NFS_VERSION=2/' "$PROFILE_DIR/games.conf" > "$PROFILE_DIR/nfs2.conf"
expect_failure run_helper validate nfs2
grep -q "NFS_VERSION must be 3 or 4" "$TMP_DIR/output"
run_helper status games | grep -q '"mounted":false'

mkdir -p "$TMP_DIR/jails/org.scummvm.scummvm" "$TMP_DIR/jails/com.retroarch"
run_helper list-apps | grep -q '^org.scummvm.scummvm$'
run_helper list-apps | grep -q '^com.retroarch$'

cp "$PROFILE_DIR/games.conf" "$PROFILE_DIR/invalid.conf"
printf 'EVIL_COMMAND=touch /tmp/nope\n' >> "$PROFILE_DIR/invalid.conf"
chmod 0600 "$PROFILE_DIR/invalid.conf"
expect_failure run_helper validate invalid
grep -q "unknown key" "$TMP_DIR/output"

cp "$PROFILE_DIR/games.conf" "$PROFILE_DIR/traversal.conf"
sed 's#REMOTE_PATH=/games#REMOTE_PATH=/exports/../etc#' "$PROFILE_DIR/games.conf" > "$PROFILE_DIR/traversal.conf"
chmod 0600 "$PROFILE_DIR/traversal.conf"
expect_failure run_helper validate traversal
grep -q "invalid REMOTE_PATH" "$TMP_DIR/output"

sed 's#REMOTE_PATH=/games#REMOTE_PATH=$(printf injected)#' "$PROFILE_DIR/games.conf" > "$PROFILE_DIR/injection.conf"
chmod 0600 "$PROFILE_DIR/injection.conf"
expect_failure run_helper validate injection

cat > "$PROFILE_DIR/fritz.conf" <<'EOF'
DISPLAY_NAME=Games SMB
PROTOCOL=smb
SERVER=192.0.2.10
REMOTE_PATH=Games
MOUNT_NAME=fritz-games
READ_ONLY=true
AUTO_CONNECT=true
APP_IDS=org.scummvm.scummvm
EOF
cat > "$CREDENTIAL_DIR/fritz.conf" <<'EOF'
USERNAME=games
PASSWORD_OBSCURED=not-a-real-password
DOMAIN=WORKGROUP
EOF
chmod 0600 "$PROFILE_DIR/fritz.conf" "$CREDENTIAL_DIR/fritz.conf"
run_helper validate fritz | grep -q "is valid"

cat > "$TEST_BIN/fusermount" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$STATE_DIR/bin/rclone-smb" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$TMP_DIR/rclone-args"
printf '124 71 0:43 / %s ro,relatime - fuse.rclone storage rw\n' "$TMP_DIR/mounts/fritz-games" >> "$MOUNTINFO"
exit 0
EOF
cat > "$TEST_BIN/mount" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$TMP_DIR/mount-args"
if [ "\${1-}" = --bind ]; then printf '125 68 0:43 / %s ro,relatime - fuse.rclone storage rw\\n' "\$3" >> "$MOUNTINFO"; fi
exit 0
EOF
cat > "$TEST_BIN/umount" <<EOF
#!/bin/sh
printf '%s\\n' "\$*" >> "$TMP_DIR/umount-args"
target=\$1
if [ "\$1" = -l ]; then target=\$2; fi
awk -v target="\$target" '\$5 != target' "$MOUNTINFO" > "$MOUNTINFO.tmp"
mv "$MOUNTINFO.tmp" "$MOUNTINFO"
EOF
chmod 0755 "$TEST_BIN/fusermount" "$TEST_BIN/mount" "$TEST_BIN/umount" "$STATE_DIR/bin/rclone-smb"

PATH=$TEST_BIN WNS_RCLONE_BIN=$STATE_DIR/bin/rclone-smb WNS_MOUNT_BIN=$TEST_BIN/mount WNS_UMOUNT_BIN=$TEST_BIN/umount run_helper mount fritz | grep -q "is mounted"
test -L "$STATE_DIR/bin/fusermount3"
grep -q -- '--umask 000' "$TMP_DIR/rclone-args"
grep -q -- '--poll-interval 0' "$TMP_DIR/rclone-args"
test "$(stat -c '%a' "$TMP_DIR/mounts")" = 755
test "$(stat -c '%a' "$TMP_DIR/mounts/fritz-games")" = 755
JAIL_MOUNT_ROOT=$TMP_DIR/jails/org.scummvm.scummvm$TMP_DIR/mounts
test "$(stat -c '%a' "$JAIL_MOUNT_ROOT")" = 755
test "$(stat -c '%a' "$JAIL_MOUNT_ROOT/fritz-games")" = 755

awk '$5 !~ /jails/' "$MOUNTINFO" > "$MOUNTINFO.tmp"
mv "$MOUNTINFO.tmp" "$MOUNTINFO"
PATH=$TEST_BIN WNS_RCLONE_BIN=$STATE_DIR/bin/rclone-smb WNS_MOUNT_BIN=$TEST_BIN/mount WNS_UMOUNT_BIN=$TEST_BIN/umount run_helper mount fritz | grep -q "is mounted"
test "$(wc -l < "$TMP_DIR/rclone-args" | tr -d ' ')" = 1
test "$(grep -c '^--bind ' "$TMP_DIR/mount-args")" = 2

# Missing RetroArch jail, stale unconfigured jail, read-only NFS, and idempotence.
ROOT_MOUNT=$TMP_DIR/mounts/games
SCUMM_MOUNT=$TMP_DIR/jails/org.scummvm.scummvm$ROOT_MOUNT
OLD_MOUNT=$TMP_DIR/jails/old.app$ROOT_MOUNT
printf '200 71 0:44 / %s ro - nfs4 server:/games rw\n' "$ROOT_MOUNT" >> "$MOUNTINFO"
printf '201 68 0:44 / %s ro - nfs4 server:/games rw\n' "$SCUMM_MOUNT" >> "$MOUNTINFO"
printf '202 68 0:44 / %s ro - nfs4 server:/games rw\n' "$OLD_MOUNT" >> "$MOUNTINFO"
# A jail-only mount is still a connected profile from the UI's perspective.
awk -v target="$ROOT_MOUNT" '$5 != target' "$MOUNTINFO" > "$MOUNTINFO.tmp"
mv "$MOUNTINFO.tmp" "$MOUNTINFO"
run_helper status games | grep -q '"mounted":true'
printf '200 71 0:44 / %s ro - nfs4 server:/games rw\n' "$ROOT_MOUNT" >> "$MOUNTINFO"
PATH=$TEST_BIN WNS_UMOUNT_BIN=$TEST_BIN/umount WNS_BOOT_ID=test-boot run_helper unmount games | grep -q 'is unmounted'
test "$(sed -n '1p' "$TMP_DIR/umount-args")" = "-l $SCUMM_MOUNT"
test "$(sed -n '2p' "$TMP_DIR/umount-args")" = "-l $OLD_MOUNT"
test "$(sed -n '3p' "$TMP_DIR/umount-args")" = "-l $ROOT_MOUNT"
PATH=$TEST_BIN WNS_UMOUNT_BIN=$TEST_BIN/umount WNS_BOOT_ID=test-boot run_helper unmount games | grep -q 'is unmounted'
test "$(wc -l < "$TMP_DIR/umount-args" | tr -d ' ')" = 3
WNS_BOOT_ID=test-boot run_helper status games | grep -q '"autoConnectPaused":true'
run_helper status games | grep -q '"mounted":false'
WNS_BOOT_ID=next-boot run_helper status games | grep -q '"autoConnectPaused":false'

# Manually disconnect an auto-connect profile, then ensure the supervisor
# respects the pause until a manual mount or a new boot.
PATH=$TEST_BIN WNS_UMOUNT_BIN=$TEST_BIN/umount WNS_BOOT_ID=test-boot run_helper unmount fritz
PATH=$TEST_BIN WNS_RCLONE_BIN=$STATE_DIR/bin/rclone-smb WNS_MOUNT_BIN=$TEST_BIN/mount WNS_BOOT_ID=test-boot run_helper autostart
test "$(wc -l < "$TMP_DIR/rclone-args" | tr -d ' ')" = 1
PATH=$TEST_BIN WNS_RCLONE_BIN=$STATE_DIR/bin/rclone-smb WNS_MOUNT_BIN=$TEST_BIN/mount WNS_BOOT_ID=test-boot run_helper mount fritz
test "$(wc -l < "$TMP_DIR/rclone-args" | tr -d ' ')" = 2
WNS_BOOT_ID=test-boot run_helper status fritz | grep -q '"autoConnectPaused":false'
PATH=$TEST_BIN WNS_UMOUNT_BIN=$TEST_BIN/umount WNS_BOOT_ID=test-boot run_helper unmount fritz
PATH=$TEST_BIN WNS_RCLONE_BIN=$STATE_DIR/bin/rclone-smb WNS_MOUNT_BIN=$TEST_BIN/mount WNS_BOOT_ID=next-boot run_helper autostart
test "$(wc -l < "$TMP_DIR/rclone-args" | tr -d ' ')" = 3
test ! -e "$TMP_DIR/unsafe-stat"

cat > "$STATE_DIR/bin/nfs-mount" <<EOF
#!/bin/sh
printf '%s\\n' "\$*" >> "$TMP_DIR/nfs-args"
EOF
chmod 0755 "$STATE_DIR/bin/nfs-mount"
WNS_NFS_BIN=$STATE_DIR/bin/nfs-mount WNS_UMOUNT_BIN=$TEST_BIN/umount run_helper test nfs3
WNS_NFS_BIN=$STATE_DIR/bin/nfs-mount WNS_UMOUNT_BIN=$TEST_BIN/umount run_helper test games
sed '/^NFS_VERSION=/d' "$PROFILE_DIR/games.conf" > "$PROFILE_DIR/legacy.conf"
WNS_NFS_BIN=$STATE_DIR/bin/nfs-mount WNS_UMOUNT_BIN=$TEST_BIN/umount run_helper test legacy
grep -q '^192[.]0[.]2[.]10 /export/games .* ro 3$' "$TMP_DIR/nfs-args"
test "$(grep -c '^192[.]0[.]2[.]10 /games .* ro 4$' "$TMP_DIR/nfs-args")" = 2

# Writable NFSv3 must use a regular unmount, including its jail binds.
sed -i 's/READ_ONLY=true/READ_ONLY=false/' "$PROFILE_DIR/nfs3.conf"
printf '300 71 0:45 / %s rw - nfs server:/export/games rw\n' "$ROOT_MOUNT" >> "$MOUNTINFO"
printf '301 68 0:45 / %s rw - nfs server:/export/games rw\n' "$SCUMM_MOUNT" >> "$MOUNTINFO"
: > "$TMP_DIR/umount-args"
PATH=$TEST_BIN WNS_UMOUNT_BIN=$TEST_BIN/umount WNS_BOOT_ID=test-boot run_helper unmount nfs3
test "$(sed -n '1p' "$TMP_DIR/umount-args")" = "$SCUMM_MOUNT"
test "$(sed -n '2p' "$TMP_DIR/umount-args")" = "$ROOT_MOUNT"
run_helper status nfs3 | grep -q '"mounted":false'

# A failed regular unmount must report the affected jail and keep its mount.
printf '302 71 0:45 / %s rw - nfs server:/export/games rw\n' "$ROOT_MOUNT" >> "$MOUNTINFO"
printf '303 68 0:45 / %s rw - nfs server:/export/games rw\n' "$SCUMM_MOUNT" >> "$MOUNTINFO"
cat > "$TEST_BIN/busy-umount" <<'EOF'
#!/bin/sh
echo "Device or resource busy" >&2
exit 1
EOF
chmod 0755 "$TEST_BIN/busy-umount"
expect_failure env WNS_UMOUNT_BIN="$TEST_BIN/busy-umount" WNS_BOOT_ID=test-boot WNS_STATE_DIR="$STATE_DIR" WNS_MOUNT_ROOT="$TMP_DIR/mounts" WNS_JAIL_ROOT="$TMP_DIR/jails" WNS_MOUNTINFO="$MOUNTINFO" WNS_TEST_MODE=true WNS_ALLOW_UNPRIVILEGED=true WNS_SKIP_PERMISSION_CHECK=true "$HELPER" unmount nfs3
grep -q 'Device or resource busy' "$TMP_DIR/output"
grep -Fq "Could not unmount jail path: $SCUMM_MOUNT" "$TMP_DIR/output"
run_helper status nfs3 | grep -q '"mounted":true'

echo "All helper tests passed."
