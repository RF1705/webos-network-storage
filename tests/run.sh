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
for command_name in id sed wc tr mkdir chmod ln awk touch rm; do ln -s "$(command -v "$command_name")" "$TEST_BIN/$command_name"; done
MOUNTINFO=$TMP_DIR/mountinfo
HELPER=$ROOT/bin/webos-network-storage
run_helper() {
	: > "$MOUNTINFO"
	if [ -f "$TMP_DIR/root-mounted" ]; then printf '10 1 0:40 / %s rw - fuse.rclone storage rw\n' "$TMP_DIR/mounts/fritz-games" >> "$MOUNTINFO"; fi
	if [ -f "$TMP_DIR/jail-mounted" ] && [ ! -f "$TMP_DIR/jail-recreated" ]; then printf '11 1 0:40 / %s rw - fuse.rclone storage rw\n' "$TMP_DIR/jails/org.scummvm.scummvm$TMP_DIR/mounts/fritz-games" >> "$MOUNTINFO"; fi
	WNS_MOUNTINFO=$MOUNTINFO WNS_STATE_DIR=$STATE_DIR WNS_MOUNT_ROOT=$TMP_DIR/mounts WNS_JAIL_ROOT=$TMP_DIR/jails WNS_TEST_MODE=true WNS_ALLOW_UNPRIVILEGED=true WNS_SKIP_PERMISSION_CHECK=true "$HELPER" "$@"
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
run_helper status games | grep -q '"mounted":false'
sed 's/NFS_VERSION=4/NFS_VERSION=3/;s#REMOTE_PATH=/games#REMOTE_PATH=/export/games#' "$PROFILE_DIR/games.conf" > "$PROFILE_DIR/nfs3.conf"
run_helper validate nfs3 | grep -q "is valid"
sed 's/NFS_VERSION=4/NFS_VERSION=2/' "$PROFILE_DIR/games.conf" > "$PROFILE_DIR/nfs2.conf"
expect_failure run_helper validate nfs2
grep -q "NFS_VERSION must be 3 or 4" "$TMP_DIR/output"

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
touch "$TMP_DIR/root-mounted"
exit 0
EOF
cat > "$TEST_BIN/mount" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$TMP_DIR/mount-args"
if [ "\${1-}" = --bind ]; then touch "$TMP_DIR/jail-mounted"; rm -f "$TMP_DIR/jail-recreated"; fi
exit 0
EOF
cat > "$TEST_BIN/umount" <<'EOF'
#!/bin/sh
exit 0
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

touch "$TMP_DIR/jail-recreated"
PATH=$TEST_BIN WNS_RCLONE_BIN=$STATE_DIR/bin/rclone-smb WNS_MOUNT_BIN=$TEST_BIN/mount WNS_UMOUNT_BIN=$TEST_BIN/umount run_helper mount fritz | grep -q "is mounted"
test "$(wc -l < "$TMP_DIR/rclone-args" | tr -d ' ')" = 1
test "$(grep -c '^--bind ' "$TMP_DIR/mount-args")" = 2

cat > "$STATE_DIR/bin/nfs-mount" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$TMP_DIR/nfs-args"
EOF
chmod 0755 "$STATE_DIR/bin/nfs-mount"
# Connection tests forward the selected version without changing existing defaults.
WNS_NFS_BIN=$STATE_DIR/bin/nfs-mount WNS_UMOUNT_BIN=$TEST_BIN/umount run_helper test nfs3
WNS_NFS_BIN=$STATE_DIR/bin/nfs-mount WNS_UMOUNT_BIN=$TEST_BIN/umount run_helper test games
sed '/^NFS_VERSION=/d' "$PROFILE_DIR/games.conf" > "$PROFILE_DIR/legacy.conf"
WNS_NFS_BIN=$STATE_DIR/bin/nfs-mount WNS_UMOUNT_BIN=$TEST_BIN/umount run_helper test legacy
grep -q '^192[.]0[.]2[.]10 /export/games .* ro 3$' "$TMP_DIR/nfs-args"
test "$(grep -c '^192[.]0[.]2[.]10 /games .* ro 4$' "$TMP_DIR/nfs-args")" = 2
echo "All helper tests passed."
