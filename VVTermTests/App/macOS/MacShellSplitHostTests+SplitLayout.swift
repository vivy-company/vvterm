#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import VVTerm

extension MacShellSplitHostTests {
    @Test
    @MainActor
    func splitHostKeepsDetailHeaderTitleMonotonicWithoutOverlapAcrossCollapseAndExpand() async throws {
        let windowChrome = MacWindowChromeState()
        let probeBox = TitleProbeBox()
        let host = MacShellSplitHost(
            isSidebarCollapsed: false,
            sidebarContentIdentity: "sidebar",
            detailContentIdentity: "detail",
            windowChrome: windowChrome,
            sidebar: { Color.clear },
            detail: {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        TitlePositionProbeView(box: probeBox)
                            .frame(width: 80, height: 20)
                        Spacer()
                    }
                    .macDetailHeaderLeadingPadding(windowChrome: windowChrome, base: 12)
                    .frame(height: windowChrome.metrics.headerHeight)
                    Spacer()
                }
            }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: host)
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        let container = try #require(
            sequence(first: hostingView as NSView, next: { $0.subviews.first })
                .compactMap { $0.nextResponder as? MacShellContainerViewController }
                .first
                ?? hostingView.findSubcontroller(MacShellContainerViewController.self)
        )
        let splitVC = container.splitViewController
        let probeView = try #require(probeBox.view)
        let clearX = windowChrome.metrics.collapsedDetailLeadingInset

        let initialTitleX = probeView.convert(probeView.bounds, to: nil).minX
        #expect(initialTitleX >= 212)

        func captureCommittedFrames(
            during operation: (@escaping @MainActor () -> Void) -> Void
        ) async -> [CGFloat] {
            var samples: [CGFloat] = []
            let observer = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault,
                CFRunLoopActivity.beforeWaiting.rawValue,
                true,
                CFIndex.max
            ) { _, _ in
                samples.append(probeView.convert(probeView.bounds, to: nil).minX)
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }

            await withCheckedContinuation { continuation in
                operation {
                    continuation.resume()
                }
            }
            window.layoutIfNeeded()
            samples.append(probeView.convert(probeView.bounds, to: nil).minX)
            return samples
        }

        let closeTitleWindowXs = await captureCommittedFrames { done in
            splitVC.applySidebarCollapsed(true, completion: done)
        }
        #expect(closeTitleWindowXs.count >= 5)
        for titleX in closeTitleWindowXs {
            #expect(titleX >= clearX - 0.5, "Closing title overlapped controls: \(titleX) < \(clearX)")
        }
        for index in 1..<closeTitleWindowXs.count {
            #expect(
                closeTitleWindowXs[index] <= closeTitleWindowXs[index - 1] + 0.5,
                "Closing title jumped right: \(closeTitleWindowXs[index - 1]) -> \(closeTitleWindowXs[index])"
            )
        }
        #expect(abs((closeTitleWindowXs.last ?? 0) - clearX) <= 0.5)

        let openTitleWindowXs = await captureCommittedFrames { done in
            splitVC.applySidebarCollapsed(false, completion: done)
        }
        #expect(openTitleWindowXs.count >= 5)
        for titleX in openTitleWindowXs {
            #expect(titleX >= clearX - 0.5, "Opening title overlapped controls: \(titleX) < \(clearX)")
        }
        for index in 1..<openTitleWindowXs.count {
            #expect(
                openTitleWindowXs[index] >= openTitleWindowXs[index - 1] - 0.5,
                "Opening title jumped left: \(openTitleWindowXs[index - 1]) -> \(openTitleWindowXs[index])"
            )
        }
        #expect((openTitleWindowXs.last ?? 0) >= 212)
    }

    @Test
    @MainActor
    func headerActionButtonsInsideInsetHostReceiveClicksInCompactTitlebar() async throws {
        let windowChrome = MacWindowChromeState()
        let dragBox = TitleProbeBox()
        let buttonBox = TitleProbeBox()
        var tapCount = 0

        let host = MacShellSplitHost(
            isSidebarCollapsed: false,
            sidebarContentIdentity: "sidebar",
            detailContentIdentity: "detail",
            windowChrome: windowChrome,
            sidebar: { Color.clear },
            detail: {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        ZStack(alignment: .leading) {
                            MacWindowDragArea()
                                .background(TitlePositionProbeView(box: dragBox))
                            Text("Files")
                                .allowsHitTesting(false)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        MacCompactHeaderButton(
                            systemImage: "square.and.arrow.up",
                            help: "Upload",
                            accessibilityIdentifier: "test.upload"
                        ) {
                            tapCount += 1
                        }
                        .background(TitlePositionProbeView(box: buttonBox))
                    }
                    .macDetailHeaderLeadingPadding(windowChrome: windowChrome, base: 12)
                    .padding(.trailing, 10)
                    .frame(height: windowChrome.metrics.headerHeight)
                    Spacer()
                }
            }
        )

        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 1000, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        MainWindowChromeBridge.configure(window)
        let hostingView = NSHostingView(rootView: host.ignoresSafeArea())
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        let themeFrame = try #require(window.contentView?.superview)

        let dragProbe = try #require(dragBox.view)
        let dragRect = dragProbe.convert(dragProbe.bounds, to: nil)
        let dragHitView = themeFrame.hitTest(NSPoint(x: dragRect.midX, y: dragRect.midY))
        #expect(dragHitView?.mouseDownCanMoveWindow == true)

        let buttonProbe = try #require(buttonBox.view)
        let buttonRectInWindow = buttonProbe.convert(buttonProbe.bounds, to: nil)
        let clickPoint = NSPoint(x: buttonRectInWindow.midX, y: buttonRectInWindow.midY)
        let hitView = themeFrame.hitTest(clickPoint)
        #expect(hitView?.mouseDownCanMoveWindow == false)

        let downEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: clickPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        let upEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: clickPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        ))
        window.sendEvent(downEvent)
        window.sendEvent(upEvent)
        try await Task.sleep(for: .milliseconds(50))

        #expect(tapCount == 1)
    }
}

private final class TitleProbeBox {
    weak var view: NSView?
}

private struct TitlePositionProbeView: NSViewRepresentable {
    let box: TitleProbeBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

private extension NSView {
    func findSubcontroller<T: NSViewController>(_ type: T.Type) -> T? {
        if let vc = nextResponder as? T {
            return vc
        }
        for subview in subviews {
            if let found = subview.findSubcontroller(type) {
                return found
            }
        }
        return nil
    }
}
#endif
