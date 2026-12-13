#!/bin/bash
# Commits read the index, pushes read a private index, manual checks read disk.
set -euo pipefail
export LC_ALL=C
cd "$(git rev-parse --show-toplevel)"
root=$PWD
tmp=$(mktemp -d "${TMPDIR:-/tmp}/vvterm-lint.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
mode=${1:---changed}
unset VVTERM_SIZE_CHANGES
project=false
case "$mode" in
    --staged)
        git diff --cached --check
        compare=(--cached)
        git diff --cached --name-only --no-renames --diff-filter=d -z > "$tmp/changes"
        git diff --cached --name-only --no-renames --diff-filter=D -z > "$tmp/deleted"
        if [[ -s $tmp/deleted ]]; then project=true; fi
        ;;
    --tree)
        export GIT_INDEX_FILE="$tmp/index"
        git read-tree "${2:?Missing commit}^{commit}"
        # Check the whole tree, but apply the size limit only to files in this push or PR.
        if [[ -n ${3:-} ]]; then
            git diff --cached --no-renames --name-only --diff-filter=d -z "$3" -- '*.swift' |
                while IFS= read -r -d '' path; do printf './%s\n' "$path"; done > "$tmp/size-changes"
            export VVTERM_SIZE_CHANGES="$tmp/size-changes"
        fi
        git ls-files -z > "$tmp/changes"
        project=true ;;
    --changed)
        base=$(git rev-parse --verify -q HEAD || git hash-object -t tree /dev/null)
        git diff --check "$base"
        compare=("$base")
        git diff --name-only --no-renames --diff-filter=d -z "$base" > "$tmp/changes"
        git ls-files --others --exclude-standard -z >> "$tmp/changes"
        project=true ;;
    --all)
        git ls-files --cached --others --exclude-standard -z > "$tmp/changes"
        project=true ;;
    *) echo "Usage: $0 --staged | --changed | --all | --tree COMMIT [BASE]" >&2; exit 2 ;;
esac

while IFS= read -r -d '' file; do
    case "$file" in
        *.md|*.pbxproj) project=true ;;
        *.swift|*.sh|scripts/*.py|.githooks/*|.github/workflows/*)
            printf '%s\0' "$file" ;;
    esac
    case "/$file" in
        */DerivedData/*|*/.build/*|*/xcuserdata/*|*.dSYM/*|*.xcarchive/*|*.app/*|*.ipa|*.xcresult/*|*.o)
            echo "$file: error: remove the build output from Git" >&2
            exit 1 ;;
    esac
done < "$tmp/changes" > "$tmp/selected"

if [[ -s $tmp/selected && ( $mode == --staged || $mode == --changed ) ]]; then
    # A small edit should not report every old warning in a large Swift file.
    git -c core.quotePath=false diff "${compare[@]}" --no-color --no-ext-diff --no-renames -U0 -- '*.swift' |
        awk '/^\+\+\+ b\// { path="./" substr($0,7); sub(/\t$/, "", path); print path ":0" }
             /^@@ / { split(substr($3,2), range, ","); n = index($3,",") ? range[2] : 1
                      for (i=0; i<n; ++i) print path ":" (range[1]+i) }' > "$tmp/lines"
    export VVTERM_LINT_LINES="$tmp/lines"
else
    unset VVTERM_LINT_LINES
fi

if [[ $mode == --staged || $mode == --tree ]]; then
    mkdir "$tmp/snapshot"
    # Check cross-file dependencies only once the project adopts this check.
    if ! git ls-files --error-unmatch scripts/check-project.sh >/dev/null 2>&1; then
        project=false
    fi
    if $project; then
        git ls-files -z > "$tmp/files"
        git ls-files -z -- '*.md' '*.pbxproj' >> "$tmp/selected"
    fi
    git checkout-index --prefix="$tmp/snapshot/" -z --stdin < "$tmp/selected"
    cd "$tmp/snapshot"
elif $project; then
    git ls-files --cached --others --exclude-standard -z > "$tmp/inventory"
    while IFS= read -r -d '' file; do
        if [[ -e $file ]]; then printf '%s\0' "$file"; fi
    done < "$tmp/inventory" > "$tmp/files"
fi

: > "$tmp/swift"
while IFS= read -r -d '' file; do
    [[ -f $file && ! -L $file ]] || continue
    case "$file" in
        *.swift) printf './%s\0' "$file" >> "$tmp/swift" ;;
        *.sh|.githooks/*) /bin/bash -n "./$file" ;;
    esac
    case "$file" in
        *.sh|scripts/*.py|.githooks/*|.github/workflows/*)
            if grep -nE -- "(^|[[:space:]\"'=])-derivedDataPath([[:space:]\"'=]|$)" "./$file"; then
                echo "$file: error: use default Derived Data" >&2
                exit 1
            fi ;;
    esac
done < "$tmp/selected"
if [[ -s $tmp/swift ]]; then
    xargs -0 /bin/bash "$root/scripts/check-architecture.sh" < "$tmp/swift" |
        awk -v mode="$mode" '/: warning: / && (mode=="--tree" || mode=="--all") {warnings++; next}
            {print} END {if (warnings) print warnings " Swift warnings. Run --changed for details on edits."}'
fi
if $project; then
    /bin/bash "$root/scripts/check-project.sh" "$tmp/files"
fi
