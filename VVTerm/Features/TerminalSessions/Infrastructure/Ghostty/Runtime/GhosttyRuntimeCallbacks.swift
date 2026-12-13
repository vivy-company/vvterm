//
//  GhosttyRuntimeCallbacks.swift
//  VVTerm
//
//  libghostty runtime callback handling.
//

import Foundation
import OSLog
#if os(macOS)
import AppKit
#else
import UIKit
import os
#endif

nonisolated enum GhosttyRuntimeAction: Sendable {
    case title(String)
    case workingDirectory(String)
    case openLink(URL)
    case promptTitle
    case notification(TerminalNotificationContent)
    case progress(stateRawValue: UInt32, value: Int?)
    #if os(iOS)
    case startSearch(String)
    case endSearch
    case searchTotal(Int?)
    case searchSelected(Int?)
    #endif
    case cellSize(width: UInt32, height: UInt32)
    case scrollbar(Ghostty.Action.Scrollbar)
    case readonly(Bool)
}
private nonisolated enum GhosttyRuntimeActionDisposition: Sendable {
    case deliver(GhosttyRuntimeAction)
    case handled
    case unhandled
}

nonisolated struct GhosttyRuntimeActionTarget: Sendable {
    let app: GhosttyRuntime?
    let surfaceAddress: UInt?
    let fallbackTerminalView: GhosttyTerminalView?
    let description: String
    let tagRawValue: UInt32
}

extension GhosttyRuntime {
    @MainActor
    struct TitleDeliveryLogCache {
        static var lastUndeliveredTitleBySurface: [String: String] = [:]
    }

    /// Builds C callbacks outside the app's Main Actor isolation. libghostty may
    /// invoke every callback from its renderer thread.
    nonisolated static func makeRuntimeConfiguration(
        userdata: UnsafeMutableRawPointer?,
        supportsSelectionClipboard: Bool
    ) -> ghostty_runtime_config_s {
        ghostty_runtime_config_s(
            userdata: userdata,
            supports_selection_clipboard: supportsSelectionClipboard,
            wakeup_cb: { userdata in GhosttyRuntime.wakeup(userdata) },
            action_cb: { app, target, action in
                guard let app else { return false }
                return GhosttyRuntime.runtimeAction(app, target: target, action: action)
            },
            read_clipboard_cb: { userdata, location, state, mimes, mimesLength, list in
                GhosttyRuntime.readClipboard(
                    userdata,
                    location: location,
                    state: state,
                    mimes: mimes,
                    mimesLength: mimesLength,
                    list: list
                )
            },
            confirm_read_clipboard_cb: { userdata, confirmation, state, request in
                GhosttyRuntime.confirmReadClipboard(
                    userdata,
                    confirmation: confirmation,
                    state: state,
                    request: request
                )
            },
            write_clipboard_cb: { userdata, location, contents, count, confirm in
                GhosttyRuntime.writeClipboard(
                    userdata,
                    location: location,
                    contents: contents,
                    count: count,
                    confirm: confirm
                )
            },
            close_surface_cb: { userdata, processAlive in
                GhosttyRuntime.closeSurface(userdata, processAlive: processAlive)
            }
        )
    }

    // MARK: - Native callback boundary

    nonisolated private static func wakeup(_ userdata: UnsafeMutableRawPointer?) {
        guard let app = Ghostty.CallbackContext<GhosttyRuntime>.resolve(userdata) else { return }
        DispatchQueue.main.async {
            app.appTick()
        }
    }

    nonisolated private static func runtimeAction(
        _ app: ghostty_app_t,
        target: ghostty_target_s,
        action: ghostty_action_s
    ) -> Bool {
        let actionTarget = makeActionTarget(app: app, target: target)
        #if os(iOS)
        if action.tag == GHOSTTY_ACTION_MOUSE_OVER_LINK {
            // The tap router reads this immediately after sending a mouse position.
            // Only this lock-protected value crosses the native callback thread.
            let link = action.action.mouse_over_link
            let isOverLink = link.url != nil && link.len > 0
            actionTarget.fallbackTerminalView?.linkHoverState.withLock { $0 = isOverLink }
            return true
        }
        #endif
        switch decode(action) {
        case .deliver(let runtimeAction):
            DispatchQueue.main.async {
                deliver(runtimeAction, to: actionTarget)
            }
            return true

        case .handled:
            return true

        case .unhandled:
            DispatchQueue.main.async {
                Ghostty.logger.debug(
                    "Action received: \(action.tag.rawValue) on target: \(actionTarget.tagRawValue)"
                )
            }
            return false
        }
    }

    nonisolated private static func makeActionTarget(
        app: ghostty_app_t,
        target: ghostty_target_s
    ) -> GhosttyRuntimeActionTarget {
        guard target.tag == GHOSTTY_TARGET_SURFACE,
              let surface = target.target.surface else {
            return GhosttyRuntimeActionTarget(
                app: nil,
                surfaceAddress: nil,
                fallbackTerminalView: nil,
                description: "target \(target.tag.rawValue)",
                tagRawValue: target.tag.rawValue
            )
        }

        let appOwner = ghostty_app_userdata(app).flatMap {
            Ghostty.CallbackContext<GhosttyRuntime>.resolve($0)
        }
        let fallbackTerminalView = ghostty_surface_userdata(surface).flatMap {
            Ghostty.CallbackContext<GhosttyTerminalView>.resolve($0)
        }
        return GhosttyRuntimeActionTarget(
            app: appOwner,
            surfaceAddress: UInt(bitPattern: surface),
            fallbackTerminalView: fallbackTerminalView,
            description: String(describing: surface),
            tagRawValue: target.tag.rawValue
        )
    }

    /// Copy bounded C data before returning from libghostty's callback.
    nonisolated static func notificationContent(
        _ notification: ghostty_action_desktop_notification_s
    ) -> TerminalNotificationContent {
        func copy(_ pointer: UnsafePointer<CChar>?, limit: Int) -> String {
            guard let pointer else { return "" }
            var count = 0
            while count < limit, pointer[count] != 0 { count += 1 }
            return String(decoding: UnsafeRawBufferPointer(start: pointer, count: count), as: UTF8.self)
        }
        return TerminalNotificationContent(
            title: copy(notification.title, limit: TerminalNotificationContent.titleByteLimit),
            body: copy(notification.body, limit: TerminalNotificationContent.bodyByteLimit)
        )
    }

    nonisolated private static func decode(
        _ action: ghostty_action_s
    ) -> GhosttyRuntimeActionDisposition {
        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            guard let title = action.action.set_title.title else { return .handled }
            return .deliver(.title(String(cString: title)))

        case GHOSTTY_ACTION_OPEN_URL:
            let request = action.action.open_url
            // Keep Ghostty's explicit local screen-export actions unchanged.
            if request.kind == GHOSTTY_ACTION_OPEN_URL_KIND_TEXT
                || request.kind == GHOSTTY_ACTION_OPEN_URL_KIND_HTML {
                return .unhandled
            }
            guard let url = linkDestination(request) else { return .handled }
            return .deliver(.openLink(url))

        case GHOSTTY_ACTION_PWD:
            guard let pwd = action.action.pwd.pwd else { return .handled }
            return .deliver(.workingDirectory(String(cString: pwd)))

        case GHOSTTY_ACTION_PROMPT_TITLE:
            return .deliver(.promptTitle)

        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            return .deliver(.notification(notificationContent(action.action.desktop_notification)))

        case GHOSTTY_ACTION_PROGRESS_REPORT:
            let report = action.action.progress_report
            return .deliver(.progress(
                stateRawValue: report.state.rawValue,
                value: report.progress >= 0 ? Int(report.progress) : nil
            ))

        case GHOSTTY_ACTION_START_SEARCH:
            #if os(iOS)
            let needle = action.action.start_search.needle.map { String(cString: $0) } ?? ""
            return .deliver(.startSearch(needle))
            #else
            return .unhandled
            #endif

        case GHOSTTY_ACTION_END_SEARCH:
            #if os(iOS)
            return .deliver(.endSearch)
            #else
            return .unhandled
            #endif

        case GHOSTTY_ACTION_SEARCH_TOTAL:
            #if os(iOS)
            let total = action.action.search_total.total
            return .deliver(.searchTotal(total >= 0 ? Int(total) : nil))
            #else
            return .unhandled
            #endif

        case GHOSTTY_ACTION_SEARCH_SELECTED:
            #if os(iOS)
            let selected = action.action.search_selected.selected
            return .deliver(.searchSelected(selected >= 0 ? Int(selected) : nil))
            #else
            return .unhandled
            #endif

        case GHOSTTY_ACTION_CELL_SIZE:
            let cellSize = action.action.cell_size
            return .deliver(.cellSize(width: cellSize.width, height: cellSize.height))

        case GHOSTTY_ACTION_SCROLLBAR:
            return .deliver(.scrollbar(Ghostty.Action.Scrollbar(c: action.action.scrollbar)))

        case GHOSTTY_ACTION_READONLY:
            return .deliver(.readonly(action.action.readonly == GHOSTTY_READONLY_ON))

        case GHOSTTY_ACTION_MOUSE_SHAPE,
             GHOSTTY_ACTION_MOUSE_VISIBILITY,
             GHOSTTY_ACTION_MOUSE_OVER_LINK:
            #if os(iOS)
            return .handled
            #else
            return .unhandled
            #endif

        default:
            return .unhandled
        }
    }

    nonisolated static func linkDestination(_ request: ghostty_action_open_url_s) -> URL? {
        guard let pointer = request.url,
              let count = Int(exactly: request.len),
              count > 0, count <= TerminalLinkPolicy.maximumURLByteCount,
              let text = String(
                  bytes: UnsafeBufferPointer(start: UnsafeRawPointer(pointer).assumingMemoryBound(to: UInt8.self), count: count),
                  encoding: .utf8
              ) else { return nil }
        return TerminalLinkPolicy.destination(text)
    }
}
