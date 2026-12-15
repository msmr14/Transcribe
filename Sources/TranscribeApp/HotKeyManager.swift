import AppKit
import Carbon.HIToolbox

@MainActor
final class GlobalHotKeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var globalMonitor: Any?
    private var localMonitor: Any?

    private var lastCmdTTime: Date?
    private var lastCmdRTime: Date?
    private let onTrigger: () -> Void

    private static weak var activeInstance: GlobalHotKeyManager?

    init(onTrigger: @escaping () -> Void) {
        self.onTrigger = onTrigger
        GlobalHotKeyManager.activeInstance = self
        registerCarbonFallbackHotKey()
        registerCmdTRChordMonitor()
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let eventHandlerRef { RemoveEventHandler(eventHandlerRef) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    /// System-wide Option+Shift+T hotkey via Carbon (works everywhere without Accessibility prompts)
    private func registerCarbonFallbackHotKey() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ -> OSStatus in
                Task { @MainActor in
                    GlobalHotKeyManager.activeInstance?.onTrigger()
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
        guard status == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: OSType(0x54524E53), id: 1) // 'TRNS'
        // kVK_ANSI_T = 17, modifiers = optionKey | shiftKey
        RegisterEventHotKey(
            UInt32(kVK_ANSI_T),
            UInt32(optionKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    /// Global & local chord detector for Cmd + T + R (pressed together or within 400ms)
    private func registerCmdTRChordMonitor() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                self?.handleKeyEvent(event)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let self, self.handleKeyEvent(event) {
                return nil
            }
            return event
        }
    }

    @discardableResult
    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), !flags.contains(.control) else {
            return false
        }

        let now = Date()
        let window: TimeInterval = 0.45

        // Key codes: T = 17, R = 15 (layout-independent: works in both RU and EN keyboard layouts!)
        if event.keyCode == UInt16(kVK_ANSI_T) {
            lastCmdTTime = now
            if let rTime = lastCmdRTime, now.timeIntervalSince(rTime) <= window {
                lastCmdTTime = nil
                lastCmdRTime = nil
                onTrigger()
                return true
            }
        } else if event.keyCode == UInt16(kVK_ANSI_R) {
            lastCmdRTime = now
            if let tTime = lastCmdTTime, now.timeIntervalSince(tTime) <= window {
                lastCmdTTime = nil
                lastCmdRTime = nil
                onTrigger()
                return true
            }
        }
        return false
    }
}
