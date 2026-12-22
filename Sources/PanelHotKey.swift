import Carbon.HIToolbox
import Cocoa

/// The system-wide shortcut that opens the panel. A choice of three around A for "agents"
/// instead of a recorder, and off until someone asks: an app must not take a key combination
/// away from the others on its own.
enum PanelHotKey: String, CaseIterable {
    case off, controlOption, controlShift, controlOptionCommand

    var title: String {
        switch self {
        case .off:                  return "Off"
        case .controlOption:        return "⌃⌥A"
        case .controlShift:         return "⌃⇧A"
        case .controlOptionCommand: return "⌃⌥⌘A"
        }
    }

    fileprivate var modifiers: Int {
        switch self {
        case .off:                  return 0
        case .controlOption:        return controlKey | optionKey
        case .controlShift:         return controlKey | shiftKey
        case .controlOptionCommand: return controlKey | optionKey | cmdKey
        }
    }
}

extension StatusController {
    /// Carbon's hot keys: old, but the only ones that need no Accessibility permission, and they
    /// work by the physical key in any keyboard layout.
    func registerPanelHotKey() {
        if let ref = panelHotKeyRef { UnregisterEventHotKey(ref) }
        panelHotKeyRef = nil
        panelHotKeyFailed = false
        guard panelHotKey != .off else { return }
        if panelHotKeyHandler == nil {
            var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, controller in
                Unmanaged<StatusController>.fromOpaque(controller!).takeUnretainedValue().panelHotKeyPressed()
                return noErr
            }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &panelHotKeyHandler)
        }
        let id = EventHotKeyID(signature: OSType(0x41434250), id: 1)   // "ACBP"
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(panelHotKey.modifiers), id,
                                         GetApplicationEventTarget(), 0, &panelHotKeyRef)
        panelHotKeyFailed = status != noErr
        if panelHotKeyFailed { NSLog("ClaudeControlBar: could not register \(panelHotKey.title): \(status)") }
    }

    /// Opens Live with its first row picked, so Return alone goes to the session at the top: the
    /// one that needs you, when there is one. A second press closes the panel.
    func panelHotKeyPressed() {
        if panelIsOpen { closePanel(); handPanelFocusBack(); return }
        openPanel(showLive: true)
        _ = panelStore.perform(.down)
    }
}
