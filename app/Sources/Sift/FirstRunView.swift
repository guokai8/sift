import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The first-run screen.
///
/// The app introduces itself and says what it does, and the user says
/// where to look. Nothing is scanned until the user asks for it, and
/// the screen says that nothing is deleted on its own.
struct FirstRunView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// Whether the window is over a dragged folder.
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 40)

            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 76, height: 76)
                .accessibilityHidden(true)

            Text("Sift")
                .font(.system(size: Design.appTitleSize, weight: .semibold))
                .padding(.top, 18)

            Text("Find the duplicate files on your Mac.")
                .font(.system(size: Design.sheetTitleSize))
                .foregroundStyle(Design.muted)
                .padding(.top, 2)

            VStack(spacing: 10) {
                Button {
                    chooseFolders()
                } label: {
                    Label("Choose Folders…", systemImage: "folder")
                        .frame(maxWidth: 240)
                }
                .controlSize(.large)

                Button {
                    model.isDriveChooserVisible = true
                } label: {
                    Label("Choose Drives…", systemImage: "internaldrive")
                        .frame(maxWidth: 240)
                }
                .controlSize(.large)
            }
            .padding(.top, 28)

            dropTarget
                .padding(.top, 24)

            Button {
                Task { await model.startScan() }
            } label: {
                Label("Start Scan", systemImage: "magnifyingglass")
                    .frame(maxWidth: 240)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(model.scopeNames.isEmpty)
            .help(model.scopeNames.isEmpty
                ? "Pick a drive or a folder to scan first"
                : "Scan the places that are picked")
            .padding(.top, 20)

            Spacer(minLength: 40)

            Text("Your files stay on your Mac. Nothing is deleted automatically.")
                .font(.system(size: Design.bodySize))
                .foregroundStyle(Design.faint)
                .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The place a folder can be dropped on.
    private var dropTarget: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    Color.accentColor.opacity(isDropTargeted ? 0.9 : 0.35),
                    style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [6, 4])
                )
                .frame(width: 340, height: 76)

            VStack(spacing: 3) {
                Image(systemName: "arrow.down.doc")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Text("Drop a folder here")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(.secondary)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            addDroppedFolders(providers)
        }
    }

    /// Opens the folder chooser.
    private func chooseFolders() {
        model.chooseFoldersToAdd()
    }

    /// Adds the folders that were dropped on the window.
    private func addDroppedFolders(_ providers: [NSItemProvider]) -> Bool {
        let items = providers

        Task { @MainActor in
            let folders = await DroppedFolders.load(from: items)
            guard !folders.isEmpty else { return }

            for folder in folders {
                model.addFolderToScan(folder)
            }
        }

        return true
    }
}
