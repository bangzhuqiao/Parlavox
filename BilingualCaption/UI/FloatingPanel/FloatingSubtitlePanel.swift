// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import AppKit
import SwiftUI

final class FloatingSubtitlePanel: NSPanel {
    static let shared = FloatingSubtitlePanel()
    private var asrManager: ASREngineManager?
    private var hostingView: NSHostingView<FloatingSubtitleView>?
    private var moveObserver: NSObjectProtocol?

    private static let frameKey     = "floatingPanelFrame"
    private static let demoFrameKey = "floatingPanelDemoFrame"

    private var activeFrameKey: String {
        SettingsManager.shared.subtitleDemoMode ? Self.demoFrameKey : Self.frameKey
    }

    private init() {
        super.init(
            contentRect: NSRect(x: 100, y: 200, width: 580, height: 140),
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        self.level = .floating
        self.isMovableByWindowBackground = true
        self.backgroundColor = NSColor.black.withAlphaComponent(SettingsManager.shared.panelOpacity)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isOpaque = false
        self.hasShadow = true
        self.minSize = NSSize(width: 320, height: 80)

        // 圆角
        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = 12
        contentView?.layer?.masksToBounds = true

        // 位置变化时持久化
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: self,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            UserDefaults.standard.set(NSStringFromRect(self.frame), forKey: self.activeFrameKey)
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: self,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            UserDefaults.standard.set(NSStringFromRect(self.frame), forKey: self.activeFrameKey)
        }
    }

    func configure(asrManager: ASREngineManager) {
        self.asrManager = asrManager
        let view = FloatingSubtitleView(asrManager: asrManager)
        let hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        self.hostingView = hosting
        self.contentView = hosting

        // 重新应用圆角（contentView 刚被替换）
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 12
        hosting.layer?.masksToBounds = true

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
        applyDemoAppearance()  // 刷新背景色 + 恢复当前模式 frame

        if !isVisible {
            if let saved = UserDefaults.standard.string(forKey: activeFrameKey) {
                let rect = NSRectFromString(saved)
                if rect.width > 0, NSScreen.screens.contains(where: { $0.frame.intersects(rect) }) {
                    setFrame(rect, display: true)
                    orderFront(nil)
                    return
                }
            }
            if let screen = NSScreen.main {
                let sr = screen.visibleFrame
                let w: CGFloat = 580, h: CGFloat = 140
                setFrame(NSRect(x: sr.midX - w / 2, y: sr.minY + sr.height * 0.12, width: w, height: h), display: true)
            }
            orderFront(nil)
        }
    }

    func hide() { orderOut(nil) }

    /// 演示/标准模式外观：背景色 + 各模式独立 frame 记忆。面板隐藏时只更新背景色。
    func applyDemoAppearance() {
        let demo = SettingsManager.shared.subtitleDemoMode
        backgroundColor = NSColor.black.withAlphaComponent(demo ? 0.95 : SettingsManager.shared.panelOpacity)
        guard isVisible else { return }
        if let saved = UserDefaults.standard.string(forKey: activeFrameKey) {
            let rect = NSRectFromString(saved)
            if rect.width > 0, NSScreen.screens.contains(where: { $0.frame.intersects(rect) }) {
                setFrame(rect, display: true, animate: true)
                return
            }
        }
        if demo {
            guard let screen = NSScreen.main else { return }
            var f = frame
            f.size.width  = min(f.width  * 1.5, screen.visibleFrame.width  * 0.8)
            f.size.height = min(f.height * 2.0, screen.visibleFrame.height * 0.5)
            setFrame(f, display: true, animate: true)
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
