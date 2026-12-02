import AppKit
import os

final class MiniRecorderPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "MiniRecorderPanel")

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configurePanel()
    }

    private func configurePanel() {
        isFloatingPanel = true
        canHide = false
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovable = true
        isMovableByWindowBackground = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
    }

    /// Returns `nil` when there is no screen at all, so callers can skip showing the panel
    /// instead of placing it at the global origin.
    static func calculateWindowMetrics(
        size: NSSize = NSSize(width: 540, height: 430),
        screen: NSScreen? = nil
    ) -> NSRect? {
        guard let screen = screen ?? RecorderScreenResolver.resolve() else { return nil }

        // Host stays large enough for assistant output; SwiftUI controls the visible mini width.
        let padding: CGFloat = 24

        let visibleFrame = screen.visibleFrame
        let centerX = visibleFrame.midX
        let xPosition = centerX - (size.width / 2)
        let yPosition = DockStrip.bottom(of: screen) + padding

        return NSRect(
            x: xPosition,
            y: yPosition,
            width: size.width,
            height: size.height
        )
    }

    @discardableResult
    func show(on screen: NSScreen? = nil) -> Bool {
        guard let metrics = MiniRecorderPanel.calculateWindowMetrics(screen: screen) else {
            logger.error("Mini panel show skipped: no screen available")
            return false
        }

        setFrame(metrics, display: true)
        orderFrontRegardless()

        logger.notice(
            "Mini panel frame=\(NSStringFromRect(self.frame), privacy: .public) screens=\(NSScreen.screens.count, privacy: .public) onActiveSpace=\(self.isOnActiveSpace, privacy: .public)"
        )
        return true
    }

    deinit {
        logger.debug("Mini panel deallocated")
    }
}

/// Where the Dock's reserved strip ends at the bottom of a screen, read live from the window
/// server (local patch).
///
/// `NSScreen.visibleFrame` is cached per process and only refreshed when the real Dock
/// announces a change. A Dock replacement such as Frosty reserves its strip with the same
/// window-server call but cannot make that announcement, so a long-running app keeps placing
/// the recorder for wherever the strip used to be: under the bar, or on the wrong display.
/// Asking the window server each time gives the strip as it is now.
enum DockStrip {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias GetDockRect = @convention(c) (Int32, UnsafeMutablePointer<CGRect>,
                                                    UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32

    private static let skyLight: (main: MainConnection, get: GetDockRect)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
              let main = dlsym(handle, "SLSMainConnectionID"),
              let get = dlsym(handle, "SLSGetDockRectWithOrientation") else { return nil }
        return (unsafeBitCast(main, to: MainConnection.self), unsafeBitCast(get, to: GetDockRect.self))
    }()

    /// Orientation the window server reports for a strip along the bottom edge.
    private static let bottomEdge: Int32 = 2

    /// The lowest y (AppKit coordinates) the recorder may use on `screen`: the top of a bottom
    /// strip on that screen, the screen's bottom edge when the strip is elsewhere or empty, and
    /// `visibleFrame.minY` whenever the window server cannot be asked or the Dock is on a side.
    static func bottom(of screen: NSScreen) -> CGFloat {
        guard let sky = skyLight, let primary = NSScreen.screens.first else { return screen.visibleFrame.minY }
        var rect = CGRect.zero, reason: Int32 = 0, orientation: Int32 = 0
        guard sky.get(sky.main(), &rect, &reason, &orientation) == 0, orientation == bottomEdge else {
            return screen.visibleFrame.minY
        }
        // Window-server rects are measured down from the top of the primary display.
        let stripTop = primary.frame.maxY - rect.minY
        let onThisScreen = rect.height > 0
            && rect.midX >= screen.frame.minX && rect.midX < screen.frame.maxX
            && stripTop > screen.frame.minY && stripTop <= screen.frame.maxY
        return onThisScreen ? stripTop : screen.frame.minY
    }
}
