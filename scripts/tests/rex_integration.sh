#!/bin/sh
# Run the app's integration tests without accessing a personal Rex server.
set -eu
cd "$(dirname "$0")/../.."
binary=$(command -v "${REX_BIN:-rex}") || { echo 'Set REX_BIN to the Rex executable.' >&2; exit 1; }
destination=${REX_TEST_DESTINATION:-platform=macOS,arch=arm64}
case "$destination" in
    *macOS*) base="$HOME/Library/Containers/app.vivy.VivyTerm/Data/tmp" ;;
    *) base=/tmp ;;
esac
root=$(mktemp -d "$base/rex.XXXXXXXX")
pid=
ssh_pid=
cleanup() {
    if [ -n "$ssh_pid" ]; then
        kill "$ssh_pid" 2>/dev/null || :
        wait "$ssh_pid" 2>/dev/null || :
    fi
    if [ -n "$pid" ]; then
        kill "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
    fi
    rm -r "$root"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
socket="$root/server.sock"
: > "$root/config.lua"
env -i HOME="$root" TMPDIR="$root" PATH=/usr/bin:/bin SHELL=/bin/sh \
    "$binary" server run --listen "$socket" --config "$root/config.lua" \
    --state-dir "$root/state" --restore=false >"$root/server.log" 2>&1 &
pid=$!
attempt=0
until [ -S "$socket" ]; do
    if ! kill -0 "$pid" 2>/dev/null || [ "$attempt" -ge 100 ]; then
        echo 'Could not start the isolated Rex server.' >&2
        exit 1
    fi
    attempt=$((attempt+1))
    sleep 0.1
done
if [ "${REX_TEST_SSH:-0}" = 1 ]; then
    # Exercise the same exec bridge as a Mac with socket forwarding disabled.
    ssh-keygen -q -N '' -t ed25519 -C test -f "$root/host"
    ssh-keygen -q -N '' -t ed25519 -C test -f "$root/test"
    port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
    cat > "$root/sshd_config" <<EOF
ListenAddress 127.0.0.1
Port $port
HostKey "$root/host"
AuthorizedKeysFile "$root/test.pub"
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
AllowUsers $(id -un)
PermitTTY no
PidFile "$root/sshd.pid"
EOF
    /usr/sbin/sshd -D -e -f "$root/sshd_config" >"$root/sshd.log" 2>&1 &
    ssh_pid=$!
    export TEST_RUNNER_VVTERM_REX_SSH_PORT="$port"
    export TEST_RUNNER_VVTERM_REX_SSH_USERNAME="$(id -un)"
    export TEST_RUNNER_VVTERM_REX_SSH_KEY_PATH="$root/test"
    export TEST_RUNNER_VVTERM_REX_SSH_FINGERPRINT="$(ssh-keygen -lf "$root/host.pub" | awk '{print $2}')"
fi
TEST_RUNNER_SWIFT_REX_TEST_SOCKET="$socket" xcodebuild -project VVTerm.xcodeproj \
    -scheme VVTermUnitTests -skipPackageUpdates -destination "$destination" \
    -parallel-testing-enabled NO -only-testing:VVTermTests/RexEndpointTests \
    -only-testing:VVTermTests/RexFlowIntegrationTests "$@" test
