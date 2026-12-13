import Foundation

nonisolated extension ZellijRemoteSessionCommandBuilder {
    static func presenceProbe(
        attachment: RemoteSessionAttachment,
        runtime: RemoteSessionRuntime
    ) throws -> RemoteSessionPresenceProbe {
        let identifier = attachment.identifier
        try requireValid(identifier)
        let markerID = UUID().uuidString
        let existsMarker = "__VVTERM_SESSION_EXISTS_\(markerID)__"
        let missingMarker = "__VVTERM_SESSION_MISSING_\(markerID)__"
        let namespace = ZellijSocketNamespace(ownership: attachment.ownership)
        let executable = try render(arguments: [], runtime: runtime)
        let managedSetup = attachment.ownership == .managed
            ? """
              \(managedMetadataSetupScript())
              vvtermZellijOwnershipMarker="$vvtermZellijOwnershipRoot/$vvtermZellijSessionName"
            """
            : ""
        let ownershipCondition = attachment.ownership == .managed
            ? "[ -f \"$vvtermZellijOwnershipMarker\" ] && [ ! -L \"$vvtermZellijOwnershipMarker\" ]"
            : "true"
        let script = """
        \(namespace.setupScript)
        vvtermZellijSessionName=\(RemoteTerminalBootstrap.shellQuoted(identifier.rawValue))
        \(managedSetup)
        umask 077
        vvtermZellijProbeFile="$(mktemp "${TMPDIR:-/tmp}/vvterm-zellij-probe.XXXXXX")" || exit 0
        vvtermZellijProbeStatusFile="$(mktemp "${TMPDIR:-/tmp}/vvterm-zellij-status.XXXXXX")" || {
          rm -f "$vvtermZellijProbeFile"
          exit 0
        }
        chmod 600 "$vvtermZellijProbeFile" "$vvtermZellijProbeStatusFile" || {
          rm -f "$vvtermZellijProbeFile" "$vvtermZellijProbeStatusFile"
          exit 0
        }
        vvtermZellijCleanupProbeFiles() {
          rm -f "$vvtermZellijProbeFile" "$vvtermZellijProbeStatusFile"
        }
        trap 'vvtermZellijCleanupProbeFiles; exit 0' HUP INT TERM
        trap vvtermZellijCleanupProbeFiles EXIT
        \(liveProbeFunction(executable: executable))
        if [ "$vvtermZellijState" = live ]; then
          if \(ownershipCondition); then
            printf '%s' \(RemoteTerminalBootstrap.shellQuoted(existsMarker))
          else
            printf '%s' \(RemoteTerminalBootstrap.shellQuoted(missingMarker))
          fi
        elif [ "$vvtermZellijState" = missing ]; then
          printf '%s' \(RemoteTerminalBootstrap.shellQuoted(missingMarker))
        fi
        """
        return RemoteSessionPresenceProbe(
            command: RemoteTerminalBootstrap.wrapPOSIXShellCommand(script),
            existsMarker: existsMarker,
            missingMarker: missingMarker
        )
    }

    static func killManagedCommand(
        identifier: RemoteSessionIdentifier,
        runtime: RemoteSessionRuntime
    ) throws -> String {
        try requireValid(identifier)
        let kill = try render(
            arguments: ["kill-session", identifier.rawValue],
            runtime: runtime
        )
        let script = """
        \(ZellijSocketNamespace.managed.setupScript)
        \(managedMetadataSetupScript())
        vvtermZellijSessionName=\(RemoteTerminalBootstrap.shellQuoted(identifier.rawValue))
        vvtermZellijOwnershipMarker="$vvtermZellijOwnershipRoot/$vvtermZellijSessionName"
        [ -f "$vvtermZellijOwnershipMarker" ] \
          && [ ! -L "$vvtermZellijOwnershipMarker" ] || exit 1
        \(kill) >/dev/null 2>&1 || exit $?
        rm -f "$vvtermZellijOwnershipMarker"
        """
        return RemoteTerminalBootstrap.wrapPOSIXShellCommand(script)
    }

    static func managedCreateCommand(
        identifier: RemoteSessionIdentifier,
        initialCommand: String?,
        workingDirectory: String,
        runtime: RemoteSessionRuntime
    ) throws -> String {
        var arguments: [String] = []
        if let initialCommand {
            let encodedCommand = try ZellijKDLStringEncoder.encode(initialCommand)
            let layout = "layout { pane command=\"/bin/sh\" { "
                + "args \"-lc\" \(encodedCommand); }; }"
            guard layout.utf8.count <= ZellijKDLStringEncoder.maximumEncodedByteCount else {
                throw SSHError.outputLimitExceeded
            }
            arguments.append(contentsOf: ["--layout-string", layout])
        }
        arguments.append(contentsOf: [
            "attach",
            "--create-background",
            identifier.rawValue,
            "options",
            "--session-serialization",
            "false"
        ])
        return try render(
            arguments: arguments,
            workingDirectory: workingDirectory == "~" ? nil : workingDirectory,
            runtime: runtime
        )
    }

    static func validatedStartupCommand(_ command: String?) throws -> String? {
        guard let command,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        do {
            return try RemoteShellStartupAction(command: command).command
        } catch {
            throw SSHError.unknown("Invalid custom startup command")
        }
    }

    static func managedMetadataSetupScript() -> String {
        """
        vvtermZellijMetadataRoot="$ZELLIJ_SOCKET_DIR/.vvterm"
        vvtermZellijOwnershipRoot="$vvtermZellijMetadataRoot/owned"
        vvtermZellijLockRoot="$vvtermZellijMetadataRoot/locks"
        for vvtermZellijDirectory in "$vvtermZellijMetadataRoot" \
                                      "$vvtermZellijOwnershipRoot" \
                                      "$vvtermZellijLockRoot"; do
          if [ ! -d "$vvtermZellijDirectory" ]; then
            (umask 077; mkdir "$vvtermZellijDirectory") 2>/dev/null || true
          fi
          [ -d "$vvtermZellijDirectory" ] \
            && [ ! -L "$vvtermZellijDirectory" ] \
            && chmod 700 "$vvtermZellijDirectory" || exit 1
        done
        """
    }

    static func managedOwnershipGuardScript(
        identifier: RemoteSessionIdentifier
    ) -> String {
        """
        vvtermZellijSessionName=\(RemoteTerminalBootstrap.shellQuoted(identifier.rawValue))
        vvtermZellijOwnershipMarker="$vvtermZellijOwnershipRoot/$vvtermZellijSessionName"
        [ -f "$vvtermZellijOwnershipMarker" ] \
          && [ ! -L "$vvtermZellijOwnershipMarker" ] || exit 1
        """
    }

    static func creationLockFunctions() -> String {
        """
        vvtermZellijReleaseCreationLock() {
          if [ "${vvtermZellijOwnsCreationLock:-0}" -eq 1 ]; then
            rmdir "$vvtermZellijCreationLock" 2>/dev/null || true
            vvtermZellijOwnsCreationLock=0
          fi
        }
        vvtermZellijAcquireCreationLock() {
          vvtermZellijLockAttempt=0
          while ! (umask 077; mkdir "$vvtermZellijCreationLock") 2>/dev/null; do
            vvtermZellijLockAttempt=$((vvtermZellijLockAttempt + 1))
            [ "$vvtermZellijLockAttempt" -lt 100 ] || return 1
            sleep 0.05
          done
          vvtermZellijOwnsCreationLock=1
        }
        """
    }

    static func liveProbeFunction(executable: String) -> String {
        """
        vvtermZellijProbe() {
          : >"$vvtermZellijProbeFile" \
            && : >"$vvtermZellijProbeStatusFile" || {
            vvtermZellijState=unknown
            return
          }
          (\(executable) '--session' "$vvtermZellijSessionName" \
            'action' 'list-panes' '--json'; \
            printf '%s\n' "$?" >"$vvtermZellijProbeStatusFile") 2>&1 \
              | head -c \(ZellijRemoteSessionParser.maximumOutputBytes + 1) \
                >"$vvtermZellijProbeFile"
          vvtermZellijCaptureStatus=$?
          vvtermZellijProbeBytes="$(wc -c <"$vvtermZellijProbeFile" | tr -d '[:space:]')"
          vvtermZellijProbeStatus="$(sed -n '1p' "$vvtermZellijProbeStatusFile")"
          case "$vvtermZellijProbeBytes" in
            ''|*[!0-9]*) vvtermZellijState=unknown; return ;;
          esac
          case "$vvtermZellijProbeStatus" in
            ''|*[!0-9]*) vvtermZellijState=unknown; return ;;
          esac
          if [ "$vvtermZellijCaptureStatus" -ne 0 ] \
             || [ "$vvtermZellijProbeBytes" -gt \(ZellijRemoteSessionParser.maximumOutputBytes) ] \
             || [ "$vvtermZellijProbeStatus" -gt 255 ]; then
            vvtermZellijState=unknown
          elif [ "$vvtermZellijProbeStatus" -eq 0 ]; then
            vvtermZellijState=live
          else
            vvtermZellijProbeFirstLine="$(sed -n '1p' "$vvtermZellijProbeFile")"
            vvtermZellijExpectedMissing="Session '$vvtermZellijSessionName' not found. The following sessions are active:"
            if [ "$vvtermZellijProbeFirstLine" = 'There is no active session!' ] \
               || [ "$vvtermZellijProbeFirstLine" = "$vvtermZellijExpectedMissing" ]; then
              vvtermZellijState=missing
            else
              vvtermZellijState=unknown
            fi
          fi
        }
        """
    }

    static func render(
        arguments: [String],
        workingDirectory: String? = nil,
        runtime: RemoteSessionRuntime
    ) throws -> String {
        guard runtime.probe.backendIdentifier == .zellij,
              runtime.probe.shellFamily == .posix else {
            throw SSHError.unknown("Zellij requires a POSIX remote shell")
        }
        return try RemoteSessionCommandRenderer.render(
            RemoteSessionCommandPlan(
                executable: runtime.probe.executable,
                arguments: arguments,
                environmentRemovals: clearedEnvironment,
                workingDirectory: workingDirectory
            ),
            for: .posix
        )
    }

    static func requireValid(_ identifier: RemoteSessionIdentifier) throws {
        guard identifier.backendIdentifier == .zellij,
              ZellijRemoteSessionParser.isValidSessionName(identifier.rawValue) else {
            throw SSHError.unknown("Invalid Zellij session identifier")
        }
    }

    static func wrappedBoundedLaunchScript(_ script: String) throws -> String {
        let command = RemoteTerminalBootstrap.wrapPOSIXShellCommand(script)
        guard command.utf8.count <= maximumLaunchCommandBytes else {
            throw SSHError.outputLimitExceeded
        }
        return command
    }

    static func quotedMarker(
        _ envelope: RemoteSessionLifecycleEnvelope,
        _ event: RemoteSessionEvent
    ) -> String {
        RemoteTerminalBootstrap.shellQuoted(
            RemoteSessionLifecycleMarker.sequence(envelope: envelope, event: event)
        )
    }
}
