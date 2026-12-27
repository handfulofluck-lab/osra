import AppKit
import OSRAMacMenuLink
import SwiftUI

/// One window over each display, above everything else, with the reason and the SOS on it.
@MainActor
public final class ScreenCover: ScreenCovering {
    /// While covered: no Dock, menu bar, app switching, hiding or Force Quit. Shutting the Mac down stays possible.
    private static let covered: NSApplication.PresentationOptions = [
        .hideDock, .hideMenuBar, .disableAppleMenu, .disableProcessSwitching, .disableForceQuit, .disableHideApplication,
    ]

    private let sos: SosModel
    private let text: MenuText
    private var windows: [NSWindow] = []
    private var notice = ScreenNotice.open

    public init(sos: SosModel, text: MenuText) {
        self.sos = sos
        self.text = text
    }

    public var showing: ScreenNotice.Reason {
        let covers = !windows.isEmpty && windows.allSatisfy(\.isVisible) && windows.map(\.frame) == NSScreen.screens.map(\.frame)
        return covers ? notice.reason : .open
    }

    public func show(_ next: ScreenNotice) {
        if next != notice || showing == .open {
            let old = windows
            notice = next
            windows = NSScreen.screens.map { window(on: $0, next) }
            windows.forEach { $0.orderFrontRegardless() }
            // Only now: the desktop never shows between two covers.
            old.forEach { $0.orderOut(nil) }
        }
        NSApplication.shared.presentationOptions = Self.covered
        if !NSApplication.shared.isActive {
            NSApplication.shared.activate(ignoringOtherApps: true)
            windows.first?.makeKeyAndOrderFront(nil)
        }
    }

    public func hide() {
        guard !windows.isEmpty else { return }
        windows.forEach { $0.orderOut(nil) }
        windows = []
        notice = .open
        NSApplication.shared.presentationOptions = []
    }

    private func window(on screen: NSScreen, _ notice: ScreenNotice) -> NSWindow {
        let window = CoverWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.backgroundColor = .black
        window.contentView = NSHostingView(rootView: LockView(notice: notice, sos: sos, text: text))
        window.setFrame(screen.frame, display: true)
        return window
    }
}

/// A window without a title bar refuses the keyboard unless it says otherwise, and Escape must cancel an SOS here too.
private final class CoverWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    /// macOS would move it below the menu bar.
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

struct LockView: View {
    let notice: ScreenNotice
    @ObservedObject var sos: SosModel
    let text: MenuText

    var body: some View {
        LockPanel(notice: notice, status: sos.status, wasCancelled: sos.wasCancelled, canCancel: sos.canCancel,
                  text: text) { sos.act($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SosPanel.background)
            // The SOS may have been pressed in the menu bar before the screen was covered.
            .task { await sos.refresh() }
    }
}

struct LockPanel: View {
    let notice: ScreenNotice
    let status: SosStatus
    let wasCancelled: Bool
    var canCancel = false
    let text: MenuText
    let act: (SosModel.Question) -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: notice.reason == .bedtime ? "moon.fill" : "lock.fill")
                .font(.system(size: 44))
                .accessibilityHidden(true) // the title says it
            Text(text.title(notice))
                .font(.system(size: 40, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let detail = text.detail(notice) {
                Text(detail)
                    .font(.system(size: 22))
                    .fixedSize(horizontal: false, vertical: true)
            }
            SosPanel(status: status, wasCancelled: wasCancelled, canCancel: canCancel, text: text, scale: 1.5, act: act)
                .padding(.top, 24)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 900)
        .padding(48)
        .environment(\.layoutDirection, text.isRightToLeft ? .rightToLeft : .leftToRight)
    }
}
