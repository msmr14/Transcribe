import AppKit
import Carbon.HIToolbox
import os

private let hotkeyLogger = Logger(subsystem: "com.local.TranscribeApp", category: "HotKey")

/// System-wide Option+Shift+T hotkey using Carbon (requires no Accessibility or Input Monitoring permissions).
@MainActor
final class GlobalHotKeyManager {
    private final class CarbonStorage {
        var hotKeyRef: EventHotKeyRef?
        var eventHandlerRef: EventHandlerRef?
        var onTrigger: (() -> Void)?

        func unregister() {
            if let hotKeyRef {
                UnregisterEventHotKey(hotKeyRef)
                self.hotKeyRef = nil
            }
            if let eventHandlerRef {
                RemoveEventHandler(eventHandlerRef)
                self.eventHandlerRef = nil
            }
            onTrigger = nil
        }

        deinit {
            unregister()
        }
    }

    private let storage = CarbonStorage()

    var isRegistered: Bool {
        storage.hotKeyRef != nil
    }

    init(onTrigger: @escaping () -> Void) {
        storage.onTrigger = onTrigger
        registerHotKey()
    }

    private func registerHotKey() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(storage).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData else { return noErr }
                let storage = Unmanaged<CarbonStorage>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    storage.onTrigger?()
                }
                return noErr
            },
            1,
            &eventType,
            userData,
            &storage.eventHandlerRef
        )
        guard status == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: OSType(0x54524E53), id: 1) // 'TRNS'
        var hotKeyRef: EventHotKeyRef?
        let regStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_T),
            UInt32(optionKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if regStatus == noErr {
            storage.hotKeyRef = hotKeyRef
        } else {
            hotkeyLogger.error("RegisterEventHotKey failed status=\(regStatus)")
        }
    }
}
