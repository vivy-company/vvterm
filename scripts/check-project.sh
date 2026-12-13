#!/bin/bash
# Check local Markdown links against the selected tree, including directory links.
set -euo pipefail
inventory=$1
project=VVTerm.xcodeproj/project.pbxproj
while IFS= read -r -d '' file; do
    case "$file" in
        VVTerm*/AGENTS.md)
            owner=${file%%/*}
            case "$owner" in
                VVTerm|VVTermTests|VVTermUITests|VVTermShared|VVTermLiveActivity)
                    [[ -f $file ]] || continue
                    awk -v owner="$owner" -v path="${file#*/}" '
                        /Exceptions for "/ { target = index($0, "Exceptions for \"" owner "\" folder in \"" owner "\" target") }
                        target && /membershipExceptions = \(/ { inside = 1; next }
                        /\);/ { inside = 0 }
                        target && inside { gsub(/^[ \t]+|[",]+$/, ""); if ($0 == path) found = 1 }
                        END { exit !found }
                    ' "$project" || { echo "$file: error: exclude from $owner target" >&2; exit 1; } ;;
            esac ;;
    esac
    case "$file" in
        *.md)
            [[ -f $file && ! -L $file ]] || continue
            while IFS= read -r link; do
                case "$link" in *://*|mailto:*|tel:*) continue ;; esac
                path=${link%%#*}
                case "$path" in
                    /*) path=${path#/} ;;
                    '') path=$file ;;
                    *) path=$(dirname "$file")/$path ;;
                esac
                path=$(awk -F/ '{
                    n = 0
                    for (i=1; i<=NF; i++) {
                        if ($i == "..") { if (!n) exit 1; n-- }
                        else if ($i != "." && $i != "") parts[++n] = $i
                    }
                    for (i=1; i<=n; i++) printf "%s%s", (i==1?"":"/"), parts[i]
                }' <<< "$path")
                if ! tr '\0' '\n' < "$inventory" | awk -v name="$path" '$0 == name || index($0, name "/")==1 { found=1 } END {exit !found}'; then
                    echo "$file: error: broken link $link" >&2
                    exit 1
                fi
                if [[ $link == *#?* && $path == *.md ]]; then
                    awk -v id="${link#*#}" '
                        /^#+ / { sub(/^#+ /, ""); gsub(/[^[:alnum:] _-]/, ""); gsub(/ /, "-"); if (tolower($0)==id) found=1 }
                        END { exit !found }
                    ' "./$path" || { echo "$file: error: missing heading $link" >&2; exit 1; }
                fi
            done < <(awk '{ while (match($0, /\]\([^)]+\)/)) {
                print substr($0, RSTART+2, RLENGTH-3); $0=substr($0, RSTART+RLENGTH)
            }}' "./$file") ;;
    esac
done < "$inventory"
