import AppKit
import Foundation
import IOKit
import SwiftUI

private final class HardwareTapticActuator {
    private typealias CreateFn = @convention(c) (UInt64) -> CFTypeRef?
    private typealias OpenFn = @convention(c) (CFTypeRef) -> Int32
    private typealias ActuateFn = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32
    private typealias CloseFn = @convention(c) (CFTypeRef) -> Int32

    private var handle: UnsafeMutableRawPointer?
    private var actuator: CFTypeRef?
    private var actuateFn: ActuateFn?
    private var closeFn: CloseFn?

    init() {
        setup()
    }

    deinit {
        if let actuator, let closeFn {
            _ = closeFn(actuator)
        }
        if let handle {
            dlclose(handle)
        }
    }

    private func setup() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let h = dlopen(path, RTLD_NOW) else { return }
        handle = h

        guard let createSym = dlsym(h, "MTActuatorCreateFromDeviceID"),
              let openSym = dlsym(h, "MTActuatorOpen"),
              let actuateSym = dlsym(h, "MTActuatorActuate"),
              let closeSym = dlsym(h, "MTActuatorClose") else {
            return
        }

        let create = unsafeBitCast(createSym, to: CreateFn.self)
        let open = unsafeBitCast(openSym, to: OpenFn.self)
        let actuate = unsafeBitCast(actuateSym, to: ActuateFn.self)
        let close = unsafeBitCast(closeSym, to: CloseFn.self)

        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("AppleMultitouchDevice"),
            &iter
        ) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iter) }

        while case let svc = IOIteratorNext(iter), svc != 0 {
            defer { IOObjectRelease(svc) }
            if let prop = IORegistryEntryCreateCFProperty(
                svc,
                "Multitouch ID" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? NSNumber {
                if let act = create(prop.uint64Value), open(act) == 0 {
                    self.actuator = act
                    self.actuateFn = actuate
                    self.closeFn = close
                    return
                }
            }
        }
    }

    @discardableResult
    func actuate(id: Int32) -> Bool {
        guard let actuator, let actuateFn else { return false }
        return actuateFn(actuator, id, 0, 0, 0) == 0
    }
}

@MainActor
final class HapticEngine: ObservableObject {
    static let shared = HapticEngine()

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "hapticFeedbackEnabled")
        }
    }

    private let hardware = HardwareTapticActuator()
    private let fallback = NSHapticFeedbackManager.defaultPerformer
    private var lastHoverTime: CFTimeInterval = 0

    // Hardware Apple Taptic Engine actuation IDs (restrained & consistent):
    // 3 = subtle micro-tick, 4 = clean confirmation click
    private init() {
        if UserDefaults.standard.object(forKey: "hapticFeedbackEnabled") == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: "hapticFeedbackEnabled")
        }
    }

    func hoverControl() {
        // Intentionally silent on passive button hover to stay unobtrusive
    }

    func dropHoverEnter() {
        let now = CACurrentMediaTime()
        guard now - lastHoverTime >= 0.15 else { return }
        lastHoverTime = now
        fire(id: 3, fallbackPattern: .alignment)
    }

    func dropAccepted() {
        fire(id: 4, fallbackPattern: .alignment)
    }

    func recordStart() {
        fire(id: 4, fallbackPattern: .levelChange)
    }

    func recordStop() {
        fire(id: 3, fallbackPattern: .alignment)
    }

    func transcriptionSuccess() {
        sequence([(3, 0), (4, 65)])
    }

    func copied() {
        fire(id: 3, fallbackPattern: .alignment)
    }

    func saved() {
        fire(id: 3, fallbackPattern: .alignment)
    }

    func stepDetent() {
        fire(id: 3, fallbackPattern: .levelChange)
    }

    func summon() {
        fire(id: 3, fallbackPattern: .alignment)
    }

    func cancelled() {
        // Silent on cancel
    }

    func error() {
        sequence([(4, 0), (4, 60)])
    }

    private func fire(id: Int32, fallbackPattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard isEnabled else { return }
        if !hardware.actuate(id: id) {
            fallback.perform(fallbackPattern, performanceTime: .now)
        }
    }

    private func sequence(_ steps: [(Int32, Int)]) {
        guard isEnabled else { return }
        for (actID, delayMs) in steps {
            if delayMs == 0 {
                fire(id: actID, fallbackPattern: .levelChange)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                    guard let self, self.isEnabled else { return }
                    self.fire(id: actID, fallbackPattern: .alignment)
                }
            }
        }
    }
}

@MainActor
private final class HoverBox: ObservableObject {
    @Published var isHovered = false
}

private struct HapticHoverModifier: ViewModifier {
    @StateObject private var box = HoverBox()

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                if hovering && !box.isHovered {
                    HapticEngine.shared.hoverControl()
                }
                box.isHovered = hovering
            }
    }
}

extension View {
    func hapticHover() -> some View {
        modifier(HapticHoverModifier())
    }
}
