import AppKit
import Carbon.HIToolbox

/// The app's global shortcuts, on Control-Option with S for
/// the next interval, E for the island, B for a break. They work from any app and
/// take no keyboard focus. Registered with the system's hot key service, which needs
/// no Accessibility permission.
@MainActor
final class GlobalShortcuts {
    enum Action: UInt32, CaseIterable {
        case interval = 1, island, rest

        var keyCode: Int {
            switch self {
            case .interval: return kVK_ANSI_S
            case .island: return kVK_ANSI_E
            case .rest: return kVK_ANSI_B
            }
        }

        var keys: String {
            switch self {
            case .interval: return "⌃⌥S"
            case .island: return "⌃⌥E"
            case .rest: return "⌃⌥B"
            }
        }

        var meaning: String {
            switch self {
            case .interval: return "Next interval: opens it with the cursor in the task field; Return or the keys again start it"
            case .island: return "Open or close the island"
            case .rest: return "Take a break"
            }
        }
    }

    /// Preparation's length steps, Control-Option-Left and Right: registered only while
    /// Preparation is open, so the keys stay free in every other app the rest of the time.
    enum LengthStep: UInt32, CaseIterable {
        case shorter = 11, longer = 12

        var keyCode: Int { self == .shorter ? kVK_LeftArrow : kVK_RightArrow }
        var keys: String { self == .shorter ? "⌃⌥←" : "⌃⌥→" }
    }

    private let onLengthStep: (LengthStep) -> Void
    private var lengthKeys: [EventHotKeyRef] = []

    /// The one instance the system's callback reaches; set by `register`.
    private static var current: GlobalShortcuts?
    private static let signature: OSType = 0x5745_5253 // "WERS"

    private let onAction: (Action) -> Void
    private var keys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    /// The shortcuts the system refused, for the log and for Settings.
    private(set) var refused: [Action] = []

    init(onAction: @escaping (Action) -> Void, onLengthStep: @escaping (LengthStep) -> Void = { _ in }) {
        self.onAction = onAction
        self.onLengthStep = onLengthStep
    }

    /// Holds Preparation's length keys while `on`, and gives them back otherwise.
    func lengthKeys(_ on: Bool) {
        guard handler != nil, on != !lengthKeys.isEmpty else { return }
        if on {
            for step in LengthStep.allCases {
                var ref: EventHotKeyRef?
                let status = RegisterEventHotKey(UInt32(step.keyCode), UInt32(controlKey | optionKey),
                                                 EventHotKeyID(signature: Self.signature, id: step.rawValue),
                                                 GetApplicationEventTarget(), 0, &ref)
                if status == noErr, let ref { lengthKeys.append(ref) } else { Log.line("shortcuts: \(step.keys) refused") }
            }
        } else {
            lengthKeys.forEach { UnregisterEventHotKey($0) }
            lengthKeys.removeAll()
        }
    }

    func register() {
        guard handler == nil else { return }
        Self.current = self
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            let raw = id.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let action = Action(rawValue: raw) { GlobalShortcuts.current?.onAction(action) }
                    else if let step = LengthStep(rawValue: raw) { GlobalShortcuts.current?.onLengthStep(step) }
                }
            }
            return noErr
        }, 1, &spec, nil, &handler)
        for action in Action.allCases {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(action.keyCode), UInt32(controlKey | optionKey),
                                             EventHotKeyID(signature: Self.signature, id: action.rawValue),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { keys.append(ref) } else { refused.append(action) }
        }
        let held = Action.allCases.filter { !refused.contains($0) }.map(\.keys).joined(separator: " ")
        Log.line("shortcuts: \(held.isEmpty ? "none" : held) registered"
                 + (refused.isEmpty ? "" : "; refused: \(refused.map(\.keys).joined(separator: " "))"))
    }
}
