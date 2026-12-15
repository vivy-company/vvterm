#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -Xcc -include -Xcc libssh2_sftp.h -import-objc-header scripts/ssh/VVSSHKeys.h -I Vendor/libssh2/include \
    -L Vendor/libssh2/macos/lib -Xlinker -dead_strip -lvvsshkeys -lssh2 -lcrypto -lz \
    VVTerm/Core/SSH/Security/SSHKeyGenerator.swift \
    VVTerm/Core/SSH/Environment/{LibSSH2Runtime,SSHKeyExchangePolicy}.swift \
    scripts/tests/ssh_keys.swift -o "$work/check"
cd "$work"
export VVTEST_PASS="$(uuidgen)"
ssh-keygen -q -t rsa -b 4096 -m PEM -N '' -f legacy
./check create
ssh-keygen -q -t ed25519 -N '' -f host
ssh-keygen -q -t mldsa44-ed25519 -Z aes256-gcm@openssh.com -N "$VVTEST_PASS" -f imported
ssh-keygen -q -t ecdsa -b 256 -m PEM -N "$VVTEST_PASS" -f ecdsa
ssh-keygen -q -t rsa -b 2048 -m PKCS8 -N "$VVTEST_PASS" -f pkcs8
for key in composite ed25519 rsa4096 repaired; do
    ssh-keygen -y -P "$VVTEST_PASS" -f "$key" | cmp - "$key.pub"
    if ssh-keygen -y -P '' -f "$key" >/dev/null 2>&1; then exit 1; fi
done
cat repaired.pub composite.pub ed25519.pub rsa4096.pub imported.pub ecdsa.pub pkcs8.pub > authorized
cat > config <<CFG
LogLevel ERROR
HostKey $work/host
AuthorizedKeysFile $work/authorized
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowTcpForwarding no
Subsystem sftp internal-sftp
CFG
python3 - <<'PY'
import os, socket, subprocess
def check(key, policy, kex, expected):
    client, server = socket.socketpair()
    with client, server, subprocess.Popen(
        ["/usr/sbin/sshd", "-i", "-e", "-f", os.path.abspath("config"), "-o", "KexAlgorithms=" + kex],
        stdin=server, stdout=server
    ) as daemon:
        server.close()
        try:
            subprocess.run(["./check", key, policy, expected, str(client.fileno())],
                           pass_fds=[client.fileno()], check=True, timeout=20)
            print("PASS", key, policy, expected)
        finally:
            client.close()
            daemon.terminate()
hybrid = "mlkem768x25519-sha256"
classic = "curve25519-sha256"
for key in ["composite", "imported", "ed25519", "rsa4096", "repaired", "ecdsa", "pkcs8"]:
    check(key, "automatic", classic + "," + hybrid, hybrid)
check("composite", "requirePostQuantum", hybrid, hybrid)
check("ed25519", "automatic", classic, classic)
check("ed25519", "requirePostQuantum", classic, "reject")
for legacy in ["diffie-hellman-group14-sha1", "diffie-hellman-group-exchange-sha1"]:
    check("ed25519", "automatic", legacy, legacy)
    check("ed25519", "automatic", legacy + "," + classic, classic)
    check("ed25519", "requirePostQuantum", legacy, "reject")
check("ed25519", "automatic", "diffie-hellman-group1-sha1", "reject")
PY
