import Foundation
import OSLog
#if os(macOS)
import AppKit
#else
import UIKit
import os
#endif

extension GhosttyRuntime {
    nonisolated static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        mimesLength: Int,
        list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard location != GHOSTTY_CLIPBOARD_PRIMARY,
              let terminalView = Ghostty.CallbackContext<GhosttyTerminalView>.resolve(userdata),
              let state else {
            return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
        }
        guard list || requestsPlainText(mimes: mimes, count: mimesLength) else {
            return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
        }
        let stateAddress = UInt(bitPattern: state)

        DispatchQueue.main.async {
            guard let surface = terminalView.surface?.unsafeCValue else { return }
            let clipboardString = Clipboard.readString()
            let callbackState = UnsafeMutableRawPointer(bitPattern: stateAddress)
            completeClipboardRequest(
                surface: surface,
                text: clipboardString,
                availableMIMETypes: list && clipboardString != nil ? ["text/plain"] : [],
                state: callbackState,
                confirmed: false
            )
            Ghostty.logger.debug("Read clipboard [bytes: \(clipboardString?.utf8.count ?? 0)]")
        }
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    nonisolated static func confirmReadClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        confirmation: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        guard let terminalView = Ghostty.CallbackContext<GhosttyTerminalView>.resolve(userdata),
              let state else { return }
        let stateAddress = UInt(bitPattern: state)

        guard let confirmation else {
            DispatchQueue.main.async {
                guard let surface = terminalView.surface?.unsafeCValue,
                      let callbackState = UnsafeMutableRawPointer(bitPattern: stateAddress) else {
                    return
                }
                ghostty_surface_deny_clipboard_request(surface, callbackState)
            }
            return
        }

        let value = confirmation.pointee
        let clipboardString = plainText(contents: value.contents, count: value.contents_len)
        let availableMIMETypes = copiedStrings(value.available, count: value.available_len)
        let kind = clipboardConfirmationKind(request: request)

        DispatchQueue.main.async {
            guard let callbackState = UnsafeMutableRawPointer(bitPattern: stateAddress) else { return }
            terminalView.handleClipboardConfirmation(
                clipboardString,
                availableMIMETypes: availableMIMETypes,
                state: callbackState,
                kind: kind
            )
            Ghostty.logger.debug("Queued clipboard confirmation request: \(request.rawValue)")
        }
    }

    nonisolated static func clipboardConfirmationKind(
        request: ghostty_clipboard_request_e
    ) -> TerminalClipboardConfirmationKind {
        switch request {
        case GHOSTTY_CLIPBOARD_REQUEST_PASTE:
            return .unsafePaste
        case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ,
             GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ,
             GHOSTTY_CLIPBOARD_REQUEST_LIST:
            return .remoteRead
        case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE,
             GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE:
            return .remoteWrite
        default:
            return .remoteRead
        }
    }

    nonisolated static func writeClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        contents: UnsafePointer<ghostty_clipboard_content_s>?,
        count: Int,
        confirm: Bool
    ) {
        guard let contents, count > 0 else { return }
        guard let terminalView = Ghostty.CallbackContext<GhosttyTerminalView>.resolve(userdata) else { return }
        #if os(iOS)
        guard location != GHOSTTY_CLIPBOARD_SELECTION else { return }
        #endif

        for index in 0..<count {
            let entry = contents.advanced(by: index).pointee
            guard let mime = entry.mime,
                  String(cString: mime) == "text/plain",
                  let data = entry.data else { continue }
            let bytes = UnsafeRawBufferPointer(start: data, count: entry.len)
            let string = String(decoding: bytes, as: UTF8.self)
            guard !string.isEmpty else { continue }

            DispatchQueue.main.async {
                let cleanedString = TerminalTextCleaner.cleanText(
                    string,
                    settings: .current()
                )
                let action = TerminalClipboardWritePolicy.action(
                    requiresConfirmation: confirm
                )
                terminalView.handleClipboardWrite(cleanedString, action: action)
                Ghostty.logger.debug(
                    "Handled clipboard write [bytes: \(cleanedString.utf8.count)] [confirmation: \(confirm)]"
                )
            }
            return
        }
    }

    nonisolated static func completeClipboardRequest(
        surface: ghostty_surface_t,
        text: String?,
        availableMIMETypes: [String],
        state: UnsafeMutableRawPointer?,
        confirmed: Bool
    ) {
        let contents: [(mime: String, data: Data)]
        if let text {
            contents = [(mime: "text/plain", data: Data(text.utf8))]
        } else {
            contents = []
        }

        var allocatedStrings: [UnsafeMutablePointer<CChar>] = []
        var allocatedData: [UnsafeMutableRawPointer] = []
        defer {
            allocatedStrings.forEach { free($0) }
            allocatedData.forEach { $0.deallocate() }
        }

        var cContents: [ghostty_clipboard_content_s] = []
        for entry in contents {
            guard let mime = strdup(entry.mime) else { continue }
            allocatedStrings.append(mime)

            let buffer = UnsafeMutableRawPointer.allocate(
                byteCount: max(entry.data.count, 1),
                alignment: 1
            )
            allocatedData.append(buffer)
            entry.data.withUnsafeBytes { source in
                guard let sourceAddress = source.baseAddress else { return }
                buffer.copyMemory(from: sourceAddress, byteCount: source.count)
            }
            cContents.append(ghostty_clipboard_content_s(
                mime: mime,
                data: buffer.assumingMemoryBound(to: CChar.self),
                len: entry.data.count
            ))
        }

        var cAvailableMIMETypes: [UnsafePointer<CChar>?] = []
        for availableMIMEType in availableMIMETypes {
            guard let mime = strdup(availableMIMEType) else { continue }
            allocatedStrings.append(mime)
            cAvailableMIMETypes.append(UnsafePointer(mime))
        }

        cContents.withUnsafeBufferPointer { contentBuffer in
            cAvailableMIMETypes.withUnsafeBufferPointer { availableBuffer in
                var completion = ghostty_clipboard_complete_s(
                    contents: contentBuffer.baseAddress,
                    contents_len: contentBuffer.count,
                    available: availableBuffer.baseAddress,
                    available_len: availableBuffer.count,
                    confirmed: confirmed,
                    remember: false
                )
                ghostty_surface_complete_clipboard_request(
                    surface,
                    &completion,
                    state
                )
            }
        }
    }

    nonisolated private static func requestsPlainText(
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        count: Int
    ) -> Bool {
        guard let mimes, count > 0 else { return false }
        for index in 0..<count {
            guard let mime = mimes[index] else { continue }
            if String(cString: mime) == "text/plain" {
                return true
            }
        }
        return false
    }

    nonisolated private static func plainText(
        contents: UnsafePointer<ghostty_clipboard_content_s>?,
        count: Int
    ) -> String? {
        guard let contents, count > 0 else { return nil }
        for index in 0..<count {
            let content = contents[index]
            guard let mime = content.mime,
                  String(cString: mime) == "text/plain",
                  let data = content.data else { continue }
            return String(
                decoding: UnsafeRawBufferPointer(start: data, count: content.len),
                as: UTF8.self
            )
        }
        return nil
    }

    nonisolated private static func copiedStrings(
        _ strings: UnsafePointer<UnsafePointer<CChar>?>?,
        count: Int
    ) -> [String] {
        guard let strings, count > 0 else { return [] }
        var result: [String] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            guard let string = strings[index] else { continue }
            result.append(String(cString: string))
        }
        return result
    }

    nonisolated static func closeSurface(
        _ userdata: UnsafeMutableRawPointer?,
        processAlive: Bool
    ) {
        guard let terminalView = Ghostty.CallbackContext<GhosttyTerminalView>.resolve(userdata) else { return }
        DispatchQueue.main.async {
            Ghostty.logger.info("Close surface: processAlive=\(processAlive)")
            terminalView.onProcessExit?()
        }
    }

    // MARK: - Main Actor delivery

    static func deliver(
        _ action: GhosttyRuntimeAction,
        to target: GhosttyRuntimeActionTarget
    ) {
        let registeredTerminalView: GhosttyTerminalView?
        if let surfaceAddress = target.surfaceAddress,
           let surface = UnsafeMutableRawPointer(bitPattern: surfaceAddress),
           let app = target.app {
            registeredTerminalView = app.terminalView(for: surface)
        } else {
            registeredTerminalView = nil
        }
        let terminalView = registeredTerminalView ?? target.fallbackTerminalView

        switch action {
        case .title(let title):
            guard let terminalView else {
                if TitleDeliveryLogCache.lastUndeliveredTitleBySurface[target.description] != title {
                    TitleDeliveryLogCache.lastUndeliveredTitleBySurface[target.description] = title
                    Ghostty.logger.warning(
                        "Ghostty title received without terminal view: \(title, privacy: .public), target: \(target.description, privacy: .public), active surfaces: \(target.app?.activeSurfaceCount() ?? 0)"
                    )
                }
                return
            }
            guard terminalView.onTitleChange != nil else {
                if TitleDeliveryLogCache.lastUndeliveredTitleBySurface[target.description] != title {
                    TitleDeliveryLogCache.lastUndeliveredTitleBySurface[target.description] = title
                    Ghostty.logger.warning(
                        "Ghostty title received before title callback was installed: \(title, privacy: .public), target: \(target.description, privacy: .public)"
                    )
                }
                return
            }
            terminalView.onTitleChange?(title)

        case .openLink(let url):
            guard let terminalView, !terminalView.isShuttingDown else { return }
            terminalView.onOpenLink?(url)

        case .workingDirectory(let path):
            Ghostty.logger.info("PWD changed: \(path)")
            terminalView?.onPwdChange?(path)

        case .promptTitle:
            Ghostty.logger.debug("Prompt title action received")

        case .notification(let content):
            guard let terminalView, !terminalView.isShuttingDown,
                  terminalView === target.fallbackTerminalView,
                  let surface = terminalView.surface?.unsafeCValue,
                  UInt(bitPattern: surface) == target.surfaceAddress,
                  let context = terminalView.terminalNotificationContext else { return }
            target.app?.notificationClient?.post(content, context: context)

        case .progress(let stateRawValue, let value):
            guard let terminalView, !terminalView.isShuttingDown,
                  terminalView === target.fallbackTerminalView,
                  let surface = terminalView.surface?.unsafeCValue,
                  UInt(bitPattern: surface) == target.surfaceAddress else { return }
            let cState = ghostty_action_progress_report_state_e(rawValue: stateRawValue)
            terminalView.onProgressReport?(GhosttyProgressState(cState: cState), value)

        #if os(iOS)
        case .startSearch(let needle):
            terminalView?.handleGhosttySearchStarted(needle: needle)

        case .endSearch:
            terminalView?.handleGhosttySearchEnded()

        case .searchTotal(let total):
            terminalView?.handleGhosttySearchTotalChange(total)

        case .searchSelected(let selected):
            terminalView?.handleGhosttySearchSelectedChange(selected)
        #endif

        case .cellSize(let width, let height):
            guard let terminalView else { return }
            #if os(macOS)
            let backingSize = NSSize(width: Double(width), height: Double(height))
            terminalView.cellSize = terminalView.convertFromBacking(backingSize)
            #else
            let scale = terminalView.window?.screen.scale
                ?? max(terminalView.traitCollection.displayScale, 1)
            terminalView.cellSize = CGSize(
                width: Double(width) / scale,
                height: Double(height) / scale
            )
            terminalView.terminalScrollView.synchronize()
            #endif

        case .scrollbar(let scrollbar):
            #if os(iOS)
            terminalView?.scrollbar = scrollbar
            terminalView?.terminalScrollView.synchronize()
            #endif
            NotificationCenter.default.post(
                name: .ghosttyDidUpdateScrollbar,
                object: terminalView,
                userInfo: [Notification.Name.ScrollbarKey: scrollbar]
            )

        case .readonly(let isReadonly):
            terminalView?.updateReadonlyState(isReadonly)
        }
    }
}
