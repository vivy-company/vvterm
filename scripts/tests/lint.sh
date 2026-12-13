#!/bin/bash
# Exercise Git's actual index and hooks without touching the caller's checkout.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/vvterm-hook-tests.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
cd "$tmp"
git init -q
git config user.name Test
git config user.email test@example.invalid
git config commit.gpgSign false
git config core.hooksPath .githooks
cp -R "$root/.githooks" .
mkdir -p scripts "VVTerm/Features/Test/Domain" VVTerm/Features/Test/UI VVTerm.xcodeproj
cp "$root"/scripts/{lint,check-architecture,check-project}.sh scripts/
reject() {
    local pattern=$1
    shift
    if "$@" > result 2>&1 || ! grep -qF "$pattern" result; then
        cat result >&2
        echo "Expected failure containing $pattern from $*" >&2
        exit 1
    fi
}
domain="VVTerm/Features/Test/Domain/Some File.swift"
ui=VVTerm/Features/Test/UI/Screen+iOS.swift
echo 'import Foundation' > "$domain"
printf '#if os(iOS)\nimport UIKit\nlet app = UIApplication.shared\n#endif\n' > "$ui"
printf '# Example\n' > README.md
echo '[Read](README.md#example)' > AGENTS.md
git add .
reject 'finished commit' git commit -qm 'WIP: unfinished'
git commit -qm 'Initial fixture'
base=$(git rev-parse HEAD)
./scripts/lint.sh --all
echo 'import UIKit' > "$domain"
git add "$domain"
echo 'import Foundation' > "$domain"
reject 'framework imports' git commit -qm 'Invalid domain'
git add "$domain"
echo '// staged' >> "$domain"
git add "$domain"
echo 'import UIKit' >> "$domain"
git commit -qm 'Keep unstaged edits out of the commit'
reject 'framework imports' ./scripts/lint.sh --changed
git restore "$domain"
echo 'import AppKit' > "$ui"
git add "$ui"
reject 'missing #if' .githooks/pre-commit
printf '#if os(iOS)\n#endif\nstruct Exposed {}\n' > "$ui"
git add "$ui"
reject 'around platform code' .githooks/pre-commit
sed 's/UIApplication/KeychainManager/' < <(git show "HEAD:$ui") > "$ui"
git add "$ui"
reject 'inject live services' .githooks/pre-commit
git restore --staged --worktree "$ui"
printf 'let value = maybe!\n' >> "$domain"
git add "$domain"
./scripts/lint.sh --staged | grep -q 'forced operation'
git restore --staged --worktree "$domain"
printf '<<<<<<< HEAD\nlet a = 1\n=======\nlet a = 2\n>>>>>>> incoming\n' > "$domain"
git add "$domain"
reject 'conflict marker' .githooks/pre-commit
git restore --staged --worktree "$domain"
printf 'bad  \n' >> README.md
git add README.md
reject 'trailing whitespace' .githooks/pre-commit
echo '# Other' > README.md
git add README.md
reject 'missing heading' .githooks/pre-commit
git rm -qf README.md
reject 'broken link' .githooks/pre-commit
git restore --staged --worktree README.md
echo 'instructions' > VVTerm/AGENTS.md
touch VVTerm.xcodeproj/project.pbxproj
git add VVTerm/AGENTS.md VVTerm.xcodeproj
reject 'exclude from VVTerm' .githooks/pre-commit
git rm -qf VVTerm/AGENTS.md
echo 'if then' > scripts/invalid.sh
git add scripts/invalid.sh
reject 'syntax error' .githooks/pre-commit
printf 'xcodebuild -%s /tmp/build\n' derivedDataPath > scripts/invalid.sh
git add scripts/invalid.sh
reject 'default Derived Data' .githooks/pre-commit
git rm -qf scripts/invalid.sh
touch unwanted.ipa
git add -f unwanted.ipa
reject 'build output' .githooks/pre-commit
git rm -qf unwanted.ipa
echo 'import AppKit' > "$domain"
git add "$domain"
git -c core.hooksPath=/dev/null commit -qm 'Create invalid push fixture'
tip=$(git rev-parse HEAD)
git restore --source="$base" --worktree "$domain"
reject 'framework imports' .githooks/pre-push <<< "refs/heads/test $tip refs/heads/test $base"
.githooks/pre-push <<< "refs/heads/test $base refs/heads/test $base"
.githooks/pre-push <<< "(delete) 0000000000000000000000000000000000000000 refs/heads/test $tip"

# An exception for two adjacent Swift header strings must never skip the source file.
if command -v gitleaks >/dev/null; then
    keySource=VVTerm/Core/SSH/Security/SSHKeyGenerator.swift
    mkdir -p "$(dirname "$keySource")"
    cp "$root/.gitleaks.toml" .
    cp "$root/$keySource" "$keySource"
    gitleaks dir --redact --no-banner .
    {
        printf '%s%s\n' '-----BEGIN ' 'PRIVATE KEY-----'
        for _ in 1 2 3 4 5 6; do
            echo 'VGhpcyBpcyBhIHRlc3QgZm9yIGZha2Uga2V5IGRldGVjdGlvbiBvbmx5Lg=='
        done
        printf '%s%s\n' '-----END ' 'PRIVATE KEY-----'
    } >> "$keySource"
    status=0
    gitleaks dir --redact --no-banner --exit-code 7 . > result 2>&1 || status=$?
    [[ $status == 7 ]] || { echo "Expected the synthetic key to fail scanning" >&2; exit 1; }
fi
echo 'Git hook tests passed.'
