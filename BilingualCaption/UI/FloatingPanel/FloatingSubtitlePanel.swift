// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import AppKit
import SwiftUI

final class FloatingSubtitlePanel: NSPanel {
    static let shared = FloatingSubtitlePanel()
    private var asrManager: ASREngineManager?
    private var hostingView: NSHostingView<FloatingSubtitleView>?
    private var moveObserver: NSObjectProtocol?

    private static let frameKey = "floatingPanelFrame"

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
            UserDefaults.standard.set(NSStringFromRect(self.frame), forKey: FloatingSubtitlePanel.frameKey)
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: self,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            UserDefaults.standard.set(NSStringFromRect(self.frame), forKey: FloatingSubtitlePanel.frameKey)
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
        // 每次 show 刷新透明度
        backgroundColor = NSColor.black.withAlphaComponent(SettingsManager.shared.panelOpacity)

        if !isVisible {
            // 恢复上次位置，否则居中
            if let saved = UserDefaults.standard.string(forKey: FloatingSubtitlePanel.frameKey) {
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

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
