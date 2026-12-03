import SwiftUI
import AppKit

/// A panel of the main window.
///
/// The panels stand in a row, and each one has a width that the user
/// can drag. The panels are named and not numbered, because the number
/// of a panel changes when another panel is shown or hidden, and the
/// name does not.
enum WindowPanel: String, CaseIterable, Sendable {
    /// The drives and the folders on the left.
    case sidebar
    /// The folder browser.
    case browser
    /// The log of what was done.
    case history
    /// The duplicate groups in the middle.
    case results
    /// The files of the focused group.
    case preview

    /// The smallest the panel may be.
    ///
    /// The smallest is small enough for the window to fit on a laptop
    /// screen: a window that cannot be made smaller than the sum of its
    /// panels is a window that hangs over the edge of the screen.
    var minimumWidth: CGFloat {
        switch self {
        case .sidebar: return 150
        case .browser, .history: return 180
        case .results: return 300
        case .preview: return 200
        }
    }

    /// The width the panel has when the user has not dragged it.
    ///
    /// The widths fit a window of the size the window opens at, so that
    /// the panels are the size they are meant to be and none of them is
    /// squeezed on the first launch.
    var defaultWidth: CGFloat {
        switch self {
        case .sidebar: return 200
        case .browser, .history: return 230
        case .results: return 330
        case .preview: return 220
        }
    }

    /// The key the width of the panel is kept under.
    var preferenceKey: String {
        switch self {
        case .sidebar: return PreferenceKey.sidebarWidth
        case .browser: return PreferenceKey.browserWidth
        case .history: return PreferenceKey.historyWidth
        case .results: return PreferenceKey.resultsWidth
        case .preview: return PreferenceKey.previewWidth
        }
    }
}

/// The widths of the panels of the window.
///
/// The widths are written down when the user has dragged a divider, so
/// that the window opens the way the user left it.
///
/// The width of the panel is held here and not in the view, because
/// the split view that SwiftUI makes does not say how wide its panels
/// became when a divider was dragged. The `SplitWidthObserver` watches
/// the split view and tells this about it.
@MainActor
final class PanelWidths: ObservableObject {
    /// The width of each panel.
    private var widths: [WindowPanel: CGFloat]

    /// Reads the widths that were written down.
    init() {
        var loaded: [WindowPanel: CGFloat] = [:]

        for panel in WindowPanel.allCases {
            let saved = UserDefaults.standard.double(forKey: panel.preferenceKey)
            loaded[panel] = saved > 0 ? CGFloat(saved) : panel.defaultWidth
        }

        widths = loaded
    }

    /// The width of a panel.
    func width(of panel: WindowPanel) -> CGFloat {
        widths[panel] ?? panel.defaultWidth
    }

    /// Writes down the width of a panel.
    ///
    /// A width that is the same as the one that is written down is not
    /// written down again, so that the settings are not churned by a
    /// layout that did not change anything.
    func setWidth(_ width: CGFloat, of panel: WindowPanel) {
        let clamped = min(max(width, panel.minimumWidth), 4000)
        guard abs(clamped - (widths[panel] ?? 0)) > 0.5 else { return }

        widths[panel] = clamped
        UserDefaults.standard.set(Double(clamped), forKey: panel.preferenceKey)
    }

    /// Forgets the widths that were written down.
    func reset() {
        for panel in WindowPanel.allCases {
            widths[panel] = panel.defaultWidth
            UserDefaults.standard.removeObject(forKey: panel.preferenceKey)
        }
    }
}

/// Watches the panels of the split view and keeps their widths.
///
/// SwiftUI's split view has a divider that the user can drag, but it
/// does not say how wide the panels became. This view finds the split
/// view that SwiftUI made, watches the panels of it, and writes down
/// the width of each panel as the user drags.
///
/// The panels are matched by their place in the row and not by their
/// number in the split view, because the split view drops a panel that
/// is not shown and the numbers move about when it does.
struct SplitWidthObserver: NSViewRepresentable {
    /// The panels that are shown, in the order they stand in.
    var panels: [WindowPanel]

    /// The widths that are written down.
    var widths: PanelWidths

    func makeNSView(context: Context) -> NSView {
        let view = SplitWidthView()
        view.widths = widths
        view.setPanels(panels)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? SplitWidthView else { return }
        view.widths = widths
        view.setPanels(panels)
        view.attach()
    }

    /// The view that watches the split view.
    ///
    /// The view lies over the split view and is not part of it, so the
    /// split view is found by walking down from the window, which
    /// holds both.
    @MainActor
    final class SplitWidthView: NSView {
        /// The widths that are written down.
        var widths: PanelWidths?

        /// The panels that are shown, in the order they stand in.
        private var panels: [WindowPanel] = []

        /// The split view that is being watched.
        private var split: NSSplitView?

        /// The view is not there to be touched.
        ///
        /// The view lies over the split view, and a view that is there
        /// takes the mouse away from the panels underneath it: the list
        /// could not be scrolled and the rows could not be clicked.
        ///
        /// The view is here to watch and not to be used, so it says so
        /// and lets every event through to the panel underneath.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        /// Whether the widths are being put back at the moment.
        ///
        /// Putting the widths back moves the panels, which moves the
        /// frames, which would be taken for a drag of the divider.
        private var isRestoring = false

        /// Whether the layout is still settling after a restore.
        ///
        /// The layout of SwiftUI does not end when the widths are put
        /// back, and the panels move again a moment later. The widths
        /// are not written down while the layout is settling, or the
        /// width that the layout passed through would be written down
        /// in place of the width that the user chose.
        private var isSettling = false

        /// Whether the widths still have to be put back.
        ///
        /// The widths are put back when the row of panels changes, and
        /// not at any other time, so that a redraw of the window does
        /// not undo a divider that the user has just dragged.
        private var needsRestore = false

        /// How many times the widths have been put back for this row
        /// of panels.
        private var restoreCount = 0

        /// The row of panels that the widths were put back for.
        private var restoredFor: [WindowPanel] = []

        /// Says which panels are shown.
        func setPanels(_ panels: [WindowPanel]) {
            guard panels != self.panels else { return }

            self.panels = panels
            needsRestore = true
            restoreCount = 0
        }

        /// The view is put in a window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()

            guard window != nil else {
                // The view has left the window, so the split view is
                // not watched any more.
                NotificationCenter.default.removeObserver(self)
                split = nil
                return
            }

            attach()
        }

        /// Finds the split view and watches it.
        func attach() {
            guard let found = findSplit() else {
                // The split view is not in the window yet, so the
                // search is made again once the window has been laid
                // out.
                scheduleRetry()
                return
            }

            if split !== found {
                split = found
                needsRestore = true
                restoreCount = 0
                watch()
            }

            restore()
        }

        /// Tries again once the run loop has gone round.
        private func scheduleRetry() {
            DispatchQueue.main.async { [weak self] in
                self?.attach()
            }
        }

        /// Finds the split view under the window.
        private func findSplit() -> NSSplitView? {
            guard let window else { return nil }
            guard let content = window.contentView else { return nil }
            return findSplit(in: content)
        }

        /// Finds the split view in a tree.
        private func findSplit(in view: NSView) -> NSSplitView? {
            if let found = view as? NSSplitView { return found }
            for sub in view.subviews {
                if let found = findSplit(in: sub) { return found }
            }
            return nil
        }

        /// Watches the split view.
        ///
        /// The notification is used and not the frames of the panels,
        /// because it comes after the layout of the window, and the
        /// widths have to be put back after the layout and not before
        /// it.
        private func watch() {
            NotificationCenter.default.removeObserver(self)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(splitViewDidResize),
                name: NSSplitView.didResizeSubviewsNotification,
                object: split
            )
        }

        /// The panels of the split view have been resized.
        @objc private func splitViewDidResize() {
            record()
        }

        /// Writes down the widths of the panels.
        private func record() {
            guard !isRestoring, !isSettling else { return }
            guard let split, let widths else { return }
            guard split.arrangedSubviews.count == panels.count else { return }

            // The widths have to be put back. The panels have been
            // moved, so the widths that were written down are put back
            // and not written down again.
            if needsRestore {
                restore()
                return
            }

            for (index, panel) in split.arrangedSubviews.enumerated() {
                // The last panel takes what is left of the window, so
                // its width is not the one the user chose and is not
                // written down. It is put back with the width of the
                // other panels around it.
                guard index < panels.count - 1 else { continue }
                widths.setWidth(panel.frame.width, of: panels[index])
            }
        }

        /// Puts the widths that were written down back.
        ///
        /// Only the panels before the last one can be given a width:
        /// the last one takes what is left of the window.
        private func restore() {
            guard !isRestoring, let split, let widths else { return }
            guard panels.count > 1 else {
                needsRestore = false
                return
            }
            guard split.arrangedSubviews.count == panels.count else { return }

            isRestoring = true
            defer { isRestoring = false }

            var position: CGFloat = 0

            for index in 0..<(panels.count - 1) {
                let width = widths.width(of: panels[index])
                position += width
                split.setPosition(position, ofDividerAt: index)
                position += split.dividerThickness
            }

            split.adjustSubviews()

            restoreCount += 1
            restoredFor = panels
            needsRestore = false

            // The layout of SwiftUI goes on after the widths have been
            // put back, and it may throw them out. The widths are
            // checked once the layout has settled, and put back again
            // if they did not hold.
            isSettling = true
            DispatchQueue.main.async { [weak self] in
                self?.settle()
            }
        }

        /// Checks that the widths held after the layout settled.
        private func settle() {
            isSettling = false

            guard let split, let widths else { return }
            guard restoredFor == panels else { return }
            guard split.arrangedSubviews.count == panels.count else { return }

            for index in 0..<(panels.count - 1) {
                let target = widths.width(of: panels[index])
                let actual = split.arrangedSubviews[index].frame.width

                if abs(actual - target) > 1 {
                    // The layout threw the widths out, so they are put
                    // back once more.
                    guard restoreCount < 5 else { return }
                    needsRestore = true
                    restore()
                    return
                }
            }
        }
    }
}
