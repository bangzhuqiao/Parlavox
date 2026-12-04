// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import Carbon.HIToolbox

final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()

    private var hotKeyRef1: EventHotKeyRef?
    private var hotKeyRef2: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    var onDictate: (() -> Void)?
    var onDictateTranslate: (() -> Void)?

    private init() {}

    func register() {
        var id1 = EventHotKeyID(signature: 0x504B5931, id: 1)
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(cmdKey | shiftKey),
                            id1, GetApplicationEventTarget(), 0, &hotKeyRef1)

        var id2 = EventHotKeyID(signature: 0x504B5931, id: 2)
        RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(cmdKey | shiftKey),
                            id2, GetApplicationEventTarget(), 0, &hotKeyRef2)

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))

        let selfPtr = Unmanaged.passRetained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, eventRef, userData) -> OSStatus in
                guard let userData = userData, let eventRef = eventRef else {
                    return OSStatus(eventNotHandledErr)
                }
                let mgr = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                var hkID = EventHotKeyID()
                GetEventParameter(eventRef,
                                  EventParamName(kEventParamDirectObject),
                                  EventParamType(typeEventHotKeyID),
                                  nil,
                                  MemoryLayout<EventHotKeyID>.size,
                                  nil,
                                  &hkID)
                DispatchQueue.main.async {
                    switch hkID.id {
                    case 1: mgr.onDictate?()
                    case 2: mgr.onDictateTranslate?()
                    default: break
                    }
                }
                return OSStatus(noErr)
            },
            1, &eventType, selfPtr, &eventHandlerRef)
    }

    func unregister() {
        if let r = hotKeyRef1 { UnregisterEventHotKey(r) }
        if let r = hotKeyRef2 { UnregisterEventHotKey(r) }
        if let h = eventHandlerRef { RemoveEventHandler(h) }
        hotKeyRef1 = nil; hotKeyRef2 = nil; eventHandlerRef = nil
    }
}
