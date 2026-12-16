import Carbon.HIToolbox
import SwiftUI

private extension NSWindow {
    var acceptsReadingKeys: Bool {
        isKeyWindow && isMainWindow && attachedSheet == nil && !(firstResponder is NSTextView)
    }
}

extension Reader {
    var canUsePageReadingShortcut: Bool { canSwitch && canReadPage }

    // The menu can also receive a key equivalent outside the desk's local monitor.
    @discardableResult
    func pageReadingCommand(from event: NSEvent?) -> Bool {
        guard canUsePageReadingShortcut else { return false }
        if let event, event.type == .keyDown {
            if let window = event.window, !window.acceptsReadingKeys { return false }
            if event.isARepeat { return true }
        }
        togglePageReading()
        return true
    }

    /// Only plain reading keys and Shift+R. Arrows may also carry .numericPad and .function.
    func handleReadingKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              sheet == nil, notice == nil, pending == nil, !openingPage, !requestingCamera else { return false }

        let key = Int(event.keyCode)
        let shift = event.modifierFlags.contains(.shift)
        guard !shift || key == kVK_ANSI_R else { return false }
        switch key {
        case kVK_UpArrow, kVK_DownArrow:
            guard readingPageVisible, !previous, showNotes, !lines.isEmpty else { return false }
            stepLine(forward: key == kVK_DownArrow)
        case kVK_ANSI_R:
            guard readingPageVisible, !previous, showNotes, let id = lineFocus.selectedID else { return false }
            if !event.isARepeat { listen(to: id, slow: shift) }
        case kVK_ANSI_E:
            return pageReadingCommand(from: event)
        case kVK_ANSI_S:
            guard speech.target != nil else { return false }
            if !event.isARepeat { speech.stop() }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard readingPageVisible, !previous, showNotes, let id = lineFocus.anchorID else { return false }
            if !event.isARepeat { toggleLine(id) }
        case kVK_LeftArrow, kVK_RightArrow:
            guard let entry = adjacentPage(older: key == kVK_LeftArrow) else { return false }
            if !event.isARepeat { Task { await openPage(entry) } }
        case kVK_Tab, kVK_Escape:
            guard canToggleImmersion, key == kVK_Tab || immersive else { return false }
            if !event.isARepeat { toggleImmersion() }
        default:
            return false
        }
        return true
    }
}

/// Handle Tab and arrows before the scroll view or macOS focus traversal consumes them.
/// The monitor belongs to the desk's own window, never a popover, panel or text editor.
struct ReadingKeyMonitor: NSViewRepresentable {
    let reader: Reader

    final class Coordinator { var monitor: Any? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let anchor = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak reader, weak anchor] event in
            guard let window = anchor?.window, window === event.window, window.acceptsReadingKeys,
                  reader?.handleReadingKey(event) == true else { return event }
            return nil
        }
        return anchor
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}
