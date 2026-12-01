import AppKit
import SwiftUI

final class FloatingSubtitlePanel: NSPanel {
    static let shared = FloatingSubtitlePanel()
    private var asrManager: ASREngineManager?
    private var hostingView: NSHostingView<FloatingSubtitleView>?

    private init() {
        // 高度约 3 行双语字幕：每行约 36px × 3 + 顶部底部 padding = ~140px
        super.init(
            contentRect: NSRect(x: 100, y: 200, width: 580, height: 140),
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        self.level = .floating
        self.isMovableByWindowBackground = true
        self.backgroundColor = NSColor.black.withAlphaComponent(0.80)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isOpaque = false
        self.hasShadow = true
        self.minSize = NSSize(width: 320, height: 80)
    }

    func configure(asrManager: ASREngineManager) {
        self.asrManager = asrManager
        let view = FloatingSubtitleView(asrManager: asrManager)
        let hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        self.hostingView = hosting
        self.contentView = hosting

        // 確保 hostingView 填滿整個 panel contentView
        if let cv = self.contentView {
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: cv.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: cv.bottomAnchor),
            ])
        }
    }

    func show() {
        if !isVisible {
            // 顯示在螢幕下方 1/4 處，居中
            if let screen = NSScreen.main {
                let screenRect = screen.visibleFrame
                let panelW: CGFloat = 580
                let panelH: CGFloat = 140
                let x = screenRect.midX - panelW / 2
                let y = screenRect.minY + screenRect.height * 0.12
                setFrame(NSRect(x: x, y: y, width: panelW, height: panelH), display: true)
            }
            orderFront(nil)
        }
    }

    func hide() { orderOut(nil) }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
