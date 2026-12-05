import SwiftUI
import AppKit

/// The sheet that shows the pictures that look the same.
///
/// The groups are a suggestion. Two pictures that look the same may
/// still be two pictures the user wants, and the sheet never says which
/// one to remove: it shows them side by side and lets the user open
/// them in Quick Look.
struct SimilarImagesSheet: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The group that is open.
    @State private var openGroup: UInt64?

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            if model.isFindingSimilar {
                ProgressView("Reading the pictures…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.similarPage.groups.isEmpty {
                empty
            } else {
                list
            }
        }
        .frame(minWidth: 640, minHeight: 460)
        .onDisappear {
            // The panel is a child of the window and not of the sheet,
            // so it has to be closed by hand when the sheet goes away.
            model.quickLook.close()
            openGroup = nil
        }
    }

    /// The top of the sheet.
    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            PanelHeading(
                title: String(localized: "Pictures That Look the Same"),
                subtitle: subtitle,
                symbol: "photo.on.rectangle.angled"
            )

            Button {
                Task { await model.findSimilarImages() }
            } label: {
                Label("Find Again", systemImage: "arrow.clockwise")
            }
            .disabled(model.isFindingSimilar)
            .help("Look for the pictures that look the same again")

            Button {
                model.isSimilarSheetShowing = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Design.muted)
            }
            .buttonStyle(.plain)
            .help("Close")
        }
        .padding(.horizontal, Design.barPadding)
        .padding(.vertical, Design.barPaddingVertical)
    }

    /// The line under the title.
    private var subtitle: String {
        let page = model.similarPage
        if page.groups.isEmpty {
            return "No pictures that look the same were found."
        }
        return "\(page.groups.count) groups · \(page.hashed) pictures read · \(page.reclaimableText) can be freed"
    }

    /// Opens the pictures of a group in the preview panel.
    ///
    /// The panel is asked whether it is showing, and not the group that
    /// was opened last, because the user can close the panel with the
    /// escape key.
    private func open(_ group: SimilarGroup) {
        if openGroup == group.id {
            model.quickLook.close()
            openGroup = nil
            return
        }

        model.showSimilarGroup(group)
        openGroup = group.id
    }

    /// The message that is shown when there is nothing.
    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: Design.emptySymbolSize))
                .foregroundStyle(.tertiary)
            Text("No pictures that look the same")
                .font(.system(size: Design.sheetTitleSize, weight: .semibold))
            Text("Pictures that are the same picture in another format — a JPEG of a HEIC, a scaled-down copy — are shown here.")
                .font(.system(size: Design.bodySize))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The list of the groups.
    private var list: some View {
        List {
            ForEach(model.similarPage.groups) { group in
                Section {
                    ForEach(group.members) { member in
                        SimilarRow(
                            member: member,
                            group: group,
                            isOpen: openGroup == group.id,
                            onOpen: { open(group) }
                        )
                    }
                } header: {
                    HStack {
                        Text(group.displayName)
                        Spacer()
                        Text("\(group.copyCount) pictures · \(group.distance) apart")
                            .font(.system(size: Design.bodySize))
                            .foregroundStyle(Design.muted)
                    }
                }
            }
        }
        .listStyle(.inset)
    }
}

/// One picture of a group.
private struct SimilarRow: View {
    /// The picture.
    let member: SimilarMember
    /// The group the picture is in.
    let group: SimilarGroup
    /// Whether the panel of this group is open.
    let isOpen: Bool
    /// What happens when the picture is opened.
    var onOpen: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            FilePicture(url: URL(fileURLWithPath: member.path), size: 44)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(member.name)
                    .font(.system(size: Design.bodySize + 1, weight: .medium))
                    .lineLimit(1)

                Text(member.directory)
                    .font(.system(size: Design.bodySize))
                    .foregroundStyle(Design.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text(member.sizeText)
                .font(.system(size: Design.bodySize))
                .foregroundStyle(Design.muted)
                .monospacedDigit()

            Button {
                onOpen()
            } label: {
                Image(systemName: isOpen ? "eye.fill" : "eye")
            }
            .buttonStyle(.plain)
            .foregroundStyle(isOpen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Design.muted))
            .help(isOpen ? "Close the preview" : "Look at this picture")
            .accessibilityLabel(isOpen ? "Close the preview of \(group.displayName)" : "Look at \(member.name)")

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: member.path)])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Design.muted)
            .help("Show the picture in the Finder")
            .accessibilityLabel("Show \(member.name) in the Finder")
        }
        .contextMenu {
            Button(isOpen ? "Close the Preview" : "Look at This Picture") { onOpen() }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: member.path)])
            }
        }
    }
}

/// The sheet that shows the folders that hold nothing.
///
/// A folder that holds nothing is not a duplicate and not a waste of
/// space worth counting. It is clutter, and the sheet says which
/// folders would go away.
struct EmptyFoldersSheet: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The folders that are picked.
    @State private var picked: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            if model.isFindingEmptyFolders {
                ProgressView("Looking at the folders…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.emptyFolderPage.folders.isEmpty {
                empty
            } else {
                list
            }

            Divider()

            footer
        }
        .frame(minWidth: 560, minHeight: 420)
    }

    /// The top of the sheet.
    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            PanelHeading(
                title: String(localized: "Empty Folders"),
                subtitle: subtitle,
                symbol: "folder"
            )

            Button {
                Task { await model.findEmptyFolders() }
            } label: {
                Label("Look Again", systemImage: "arrow.clockwise")
            }
            .disabled(model.isFindingEmptyFolders)
            .help("Look for the empty folders again")

            Button {
                model.isEmptyFoldersSheetShowing = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Design.muted)
            }
            .buttonStyle(.plain)
            .help("Close")
        }
        .padding(.horizontal, Design.barPadding)
        .padding(.vertical, Design.barPaddingVertical)
    }

    /// The line under the title.
    private var subtitle: String {
        let page = model.emptyFolderPage
        if page.folders.isEmpty {
            return "No empty folders were found."
        }
        return "\(page.folders.count) folders hold nothing · \(page.visited) folders looked at"
    }

    /// The message that is shown when there is nothing.
    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder")
                .font(.system(size: Design.emptySymbolSize))
                .foregroundStyle(.tertiary)
            Text("No empty folders")
                .font(.system(size: Design.sheetTitleSize, weight: .semibold))
            Text("A folder that holds nothing is clutter. Folders that hold only empty folders are shown as well.")
                .font(.system(size: Design.bodySize))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The list of the folders.
    private var list: some View {
        List(selection: $picked) {
            ForEach(model.emptyFolderPage.folders) { folder in
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: Design.bodySize + 2))
                        .foregroundStyle(Design.faint)
                        .frame(width: 22)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.name)
                            .font(.system(size: Design.bodySize + 1, weight: .medium))
                        Text(folder.directory)
                            .font(.system(size: Design.bodySize))
                            .foregroundStyle(Design.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    if folder.emptyChildren > 0 {
                        Text("holds \(folder.emptyChildren) empty")
                            .font(.system(size: Design.bodySize))
                            .foregroundStyle(Design.muted)
                    }
                }
                .tag(folder.path)
                .contextMenu {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path)])
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    /// The bottom of the sheet.
    private var footer: some View {
        HStack {
            Text("The folders are not removed by the app. Open them in the Finder and move them to the Trash yourself.")
                .font(.system(size: Design.smallSize))
                .foregroundStyle(.secondary)

            Spacer()

            Button("Show in Finder") {
                let urls = picked
                    .sorted()
                    .map { URL(fileURLWithPath: $0) }
                guard !urls.isEmpty else { return }
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            }
            .disabled(picked.isEmpty)
            .help("Show the picked folders in the Finder")

            Button("Done") {
                model.isEmptyFoldersSheetShowing = false
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
