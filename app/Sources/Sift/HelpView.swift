import SwiftUI
import AppKit

/// The help of the app.
///
/// The window says what the app does and how to use it, and it is the
/// one the Help menu opens. The help of a Mac app is a window of its
/// own and not a file of the disk that the user has to find.
struct HelpView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    whatItDoes
                    howToUse
                    theKeys
                    safety
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            HStack {
                Spacer()
                Button("Done") {
                    NSApp.keyWindow?.close()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 560, minHeight: 480)
    }

    /// The head of the window.
    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Sift Help")
                    .font(.system(size: Design.sheetTitleSize, weight: .semibold))
                Text("Find the duplicate files on your Mac.")
                    .font(.system(size: Design.bodySize))
                    .foregroundStyle(Design.muted)
            }

            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    /// What the app does.
    private var whatItDoes: some View {
        section("What Sift Does") {
            text("Sift looks through the drives and folders you pick and finds the files that are exactly the same as another file. Two files are the same when their content is identical, byte for byte.")
            text("The app never deletes anything on its own. Every file it moves goes to the Trash, where you can put it back.")
        }
    }

    /// How to use it.
    private var howToUse: some View {
        section("How to Use It") {
            number("1", "Pick what to look at. Choose folders, choose drives, or drag a folder onto the window.")
            number("2", "Press Scan. The scan runs in the background and the results appear as it goes.")
            number("3", "Pick the copies you do not want. The checkbox of a group picks every copy but one, and the checkbox of a category picks every copy of that kind of file.")
            number("4", "Press Move to Trash. The app checks every file again before it moves it.")
        }
    }

    /// The keys of the app.
    private var theKeys: some View {
        section("The Keys") {
            key("Space", "Open the picked files in Quick Look. Press it again to close the panel.")
            key("Command + Return", "Open the folder that holds the picked file.")
            key("Command + Shift + A", "Pick every duplicate, keeping one copy of every group.")
            key("Command + Option + A", "Pick every copy, the keepers included, for looking at the files.")
            key("Command + R", "Scan again.")
            key("Escape", "Close the Quick Look panel.")
        }
    }

    /// What is kept safe.
    private var safety: some View {
        section("Your Files") {
            text("The keeper of every group is never moved, whatever the settings say. The permission to move files has to be given for each drive on its own, and a drive that is unmounted and replaced does not inherit it.")
            text("Every move is written down before it happens, and the log is in the History panel. A file that was moved can be put back from the Trash.")
        }
    }

    // MARK: - The parts

    /// A heading with the text under it.
    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: Design.bodySize + 1, weight: .semibold))
            content()
        }
    }

    /// A line of text.
    private func text(_ value: String) -> some View {
        Text(value)
            .font(.system(size: Design.bodySize))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A numbered step.
    private func number(_ number: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number)
                .font(.system(size: Design.bodySize, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 16, alignment: .trailing)

            text(value)
        }
    }

    /// A key and what it does.
    private func key(_ keys: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(keys)
                .font(.system(size: Design.bodySize, weight: .medium, design: .rounded))
                .frame(width: 150, alignment: .leading)

            text(value)
        }
    }
}
