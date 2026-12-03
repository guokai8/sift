import SwiftUI
import AppKit

/// The keys that act on the results.
///
/// The space bar opens the Quick Look panel, the way it does in
/// Finder, and the command and the return key open the folder of the
/// picked file.
///
/// The keys are watched and not bound as the key equivalent of a menu
/// item, for two reasons. A menu item of the space bar swallows the
/// space bar of the filter field, and the user types there. And a
/// key handler that is a view of its own only gets the keys while it
/// is the one that is in front, which it is not: the list takes the
/// focus when a row is picked.
///
/// The keys are only taken when the window is the one that is in front
/// and when the user is not typing.
@MainActor
final class KeyWatcher: ObservableObject {
    /// The state of the app.
    private weak var model: AppModel?

    /// The monitor that watches the keys.
    private var monitor: Any?

    /// Starts watching.
    func start(model: AppModel) {
        self.model = model

        guard monitor == nil else { return }

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }

            // The keys are only taken when the user is not typing.
            //
            // The filter field is a text field, and the space bar is
            // a space in the text the user is writing. The space bar
            // of the filter field is left alone, and so is the space
            // bar of every other field.
            guard !KeyWatcher.isTyping else { return event }

            // The keys are only taken when the list of the results is
            // the one that has the focus. A key that acts on the
            // results must not act while the user is somewhere else,
            // and the window can hold a sheet of its own.
            guard KeyWatcher.isResultsFocused else { return event }

            switch KeyWatcher.action(for: event) {
            case .none:
                return event
            case .quickLook:
                self.model?.toggleQuickLook()
                return nil
            case .openFolder:
                self.model?.openContainingFolder()
                return nil
            }
        }
    }

    /// Whether the user is typing in a field.
    ///
    /// The first responder of the window that is in front is asked. A
    /// text field that is being edited is a text view, and the space
    /// bar belongs to the text.
    static var isTyping: Bool {
        guard let window = NSApp.keyWindow else { return false }
        guard let editor = window.firstResponder as? NSTextView else { return false }
        return editor.isEditable
    }

    /// Whether the list of the results is the one that has the focus.
    ///
    /// The space bar is a shortcut of the list, and not a shortcut of
    /// the whole app: a window that holds a sheet, or a field that is
    /// being written in, takes the key for itself.
    ///
    /// The key window is asked, and a sheet of it is asked first: a
    /// sheet is a window of its own, and the key window is the sheet
    /// while the sheet is open.
    static var isResultsFocused: Bool {
        guard let window = NSApp.keyWindow else { return false }

        // A sheet that is open has the key, and the list under it does
        // not have it.
        if let sheet = window.attachedSheet, sheet.isKeyWindow {
            return false
        }

        guard let editor = window.firstResponder as? NSTextView else {
            // Nothing is being written in, so the list has the focus
            // as long as the window itself is the one in front.
            return window.isKeyWindow
        }

        return !editor.isEditable
    }

    /// Stops watching.
    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    /// What a key does.
    enum Action {
        /// The key is not one of the keys of the app.
        case none
        /// The key opens the Quick Look panel.
        case quickLook
        /// The key opens the folder of the picked file.
        case openFolder
    }

    /// What a key event does.
    ///
    /// The key codes are the ones of the keyboard: 49 is the space bar,
    /// 36 is the return key and 76 is the keypad's enter.
    static func action(for event: NSEvent) -> Action {
        let command = event.modifierFlags.contains(.command)

        if !command, event.keyCode == 49 {
            return .quickLook
        }

        if command, event.keyCode == 36 || event.keyCode == 76 {
            return .openFolder
        }

        return .none
    }
}
