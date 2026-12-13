#!/bin/bash
# Scan batches of Swift files in one pass. Syntax that needs type resolution is advisory.
set -eu
awk '
BEGIN {
    scope = ENVIRON["VVTERM_SIZE_CHANGES"]
    if (scope) {
        while ((getline item < scope) > 0) changed[item] = 1
        close(scope)
    }
    changes = ENVIRON["VVTERM_LINT_LINES"]
    if (changes) {
        while ((getline item < changes) > 0) added[item] = 1
        close(changes)
    }
}
function report(level, message) {
    if (level == "warning" && (file ":0") in added && !((file ":" lines) in added) && message !~ /^review size/) return
    print file ":" lines ": " level ": " message
    if (level == "error") failed = 1
}
function finish() {
    if (platform && !guarded) report("error", "missing #if os(" platform ")")
    if (lines > 400 && (!scope || file in changed || file ~ /\n/))
        report("error", "Swift file has " lines " lines. Split it into files of at most 400 lines.")
    else if (lines > 300) report("warning", "review size of " lines " lines (limit 400)")
}
FNR == 1 {
    if (file) finish()
    file = FILENAME
    platform = (FILENAME ~ /\+iOS\.swift$/ ? "iOS" : FILENAME ~ /\+macOS\.swift$/ ? "macOS" : "")
    domain = FILENAME ~ /\/VVTerm\/Features\/[^\/]+\/Domain\//
    ui = FILENAME ~ /\/VVTerm\/Features\/[^\/]+\/UI\//
    core = FILENAME ~ /\/VVTerm\/Core\//
    guarded = depth = comment = literal = pending = 0
}
{
    lines = FNR
    line = $0
    sub(/^[[:space:]]+/, "", line)
    if (line ~ /^\/\*/) comment = 1
    if (comment) {
        if (line ~ /\*\//) comment = 0
        next
    }
    if (line ~ /^\/\//) next
    if (gsub(/"""/, "", line) % 2) { literal = !literal; next }
    if (literal) next
    gsub(/"([^"\\]|\\.)*"/, "", line)
    sub(/\/\/.*/, "", line)
    if (platform && line ~ /[^ \t]/) {
        if (!depth && line ~ ("^#if[ \t]+os\\(" platform "\\)([ \t]*&&|[ \t]*$)") && line !~ /\|\|/)
            guarded = 1
        else if (!depth && line !~ /^(@preconcurrency[ \t]+)?import[ \t]+/)
            report("error", "missing #if os(" platform ") around platform code")
        if (line ~ /^#if[ \t]/) depth++
        if (line ~ /^#endif/) depth--
        if (depth == 1 && line ~ /^#else/) report("error", "keep platform alternatives in their own file")
    }
    if (domain && line ~ /(^|[ \t])import[ \t]+((struct|enum|class|func|protocol|var|let|typealias)[ \t]+)?(SwiftUI|UIKit|AppKit|CloudKit|StoreKit|Network|Security|Combine)([.; \t]|$)/)
        report("error", "move framework imports out of Domain")
    if (domain && line ~ /(^|[^[:alnum:]_])(URLSession|UserDefaults|FileManager|NotificationCenter|SSHClient|KeychainManager|CloudKitManager)[. (]/)
        report("error", "inject I/O outside Domain")
    if (ui && line ~ /(^|[^[:alnum:]_])(KeychainManager|CloudKitManager|NetworkMonitor|KnownHostsManager|LiveActivityManager|RemoteMoshManager|MoshResumeStore|EternalTerminalResumeStore|URLSession)[ \t]*\.[ \t]*shared([^[:alnum:]_]|$)/)
        report("error", "inject live services at the composition root")
    if (ui && line ~ /(^|[^[:alnum:]_])(SSHClient|KeychainManager|CloudKitManager|CKContainer|SecItemAdd|SecItemUpdate|SecItemDelete|SecItemCopyMatching)[ \t]*\(/)
        report("error", "keep transport and persistence out of UI")
    if (ui && line ~ /[><=]=?[ \t]*FreeTierLimits\./)
        report("warning", "check limits in the application policy")
    if (core && line ~ /(^|[^[:alnum:]_])(ServerManager|TerminalTabManager|RemoteFileBrowserStore|ServerStatsRuntimeStore)([^[:alnum:]_]|$)/)
        report("warning", "review Core dependency on a feature")
    if (line ~ /(^|[^[:alnum:]_])(try|as)!/ || line ~ /[[:alnum:]_)\]]!([., )\[]|$)/)
        report("warning", "review forced operation")
    if (line ~ /catch[ \t]*\{[ \t]*\}/ || (pending && line ~ /^}/))
        report("warning", "review empty catch")
    if (line ~ /[^ \t]/) pending = line ~ /catch[ \t]*\{[ \t]*$/
}
END { finish(); exit failed }
' "$@"
