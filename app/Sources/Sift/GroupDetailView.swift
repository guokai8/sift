import SwiftUI
import AppKit

/// The inspector: the files of the focused group.
///
/// The list shows the copies. The details of the copy that is selected
/// are below it, the way a Finder inspector shows them. The technical
/// facts — the hash, the inode, the device — are behind a disclosure,
/// because they are for a person who is looking for them and not for
/// everyone.
struct GroupDetailView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// Whether the technical details are open.
    @AppStorage(PreferenceKey.advancedDetails) private var isAdvancedOpen = false

    var body: some View {
        if let group = focusedGroup {
            VStack(spacing: 0) {
                header(group)

                Divider()

                List(selection: $model.focusedMemberPath) {
                    ForEach(group.members) { member in
                        MemberRow(member: member, group: group)
                            .tag(member.path)
                    }
                }
                .listStyle(.inset)
                .accessibilityLabel("Copies in this group")

                Divider()

                if let member = selectedMember(group) {
                    fileDetails(member, group: group)
                    Divider()
                }

                footer(group)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "sidebar.right")
                    .font(.system(size: Design.emptySymbolSize))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text("Select a group")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("No group is selected")
        }
    }

    /// The group the user is looking at.
    ///
    /// The group is found by a map and not by a search of the page: the
    /// inspector is drawn again every time the window changes, and a
    /// search of a hundred groups for every draw is a search that is
    /// made a hundred times for nothing.
    private var focusedGroup: DuplicateGroup? {
        guard let id = model.focusedGroup else { return nil }
        return model.group(with: id)
    }

    /// The copy whose details are shown.
    ///
    /// The first copy is shown until the user picks another one, so
    /// that the inspector is never empty.
    private func selectedMember(_ group: DuplicateGroup) -> GroupMember? {
        if let path = model.focusedMemberPath,
           let member = group.members.first(where: { $0.path == path }) {
            return member
        }
        return model.keeper(of: group) ?? group.members.first
    }

    /// The header of the inspector.
    private func header(_ group: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelHeading(
                title: group.displayName,
                subtitle: "\(group.copyCount) copies · \(group.sizeText) each",
                symbol: "square.stack.3d.down.right"
            )

            if !group.hasIdenticalMetadata {
                Label("The metadata differs between these files.", systemImage: "info.circle")
                    .font(.system(size: Design.bodySize))
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Design.barPadding)
        .padding(.vertical, Design.barPaddingVertical)
        .accessibilityElement(children: .combine)
    }

    /// The details of one copy.
    ///
    /// The list is the one the spec asks for: the name, the drive, the
    /// path, the folder, the kind, the two sizes, the dates, the state
    /// of the verification and whether the copy is the one that is kept.
    private func fileDetails(_ member: GroupMember, group: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            detail("Name", member.name)
            detail("Drive", driveName(of: member))
            detail("Folder", member.directory)
            detail("Path", member.path, monospaced: true)
            detail("Type", fileType(of: member))
            detail("Logical size", member.sizeText)
            detail("Created", createdText(of: member))
            detail("Modified", member.modifiedDate.formatted(date: .abbreviated, time: .shortened))
            detail("Verification", member.verification)
            detail("Kept", isKeeper(member, in: group) ? "Yes" : "No")
            tagRow(member)

            DisclosureGroup("Advanced Details", isExpanded: $isAdvancedOpen) {
                VStack(alignment: .leading, spacing: 0) {
                    detail("Content hash", group.hash, monospaced: true)
                    detail("Inode", String(member.inode), monospaced: true)
                    detail("Device", String(member.device), monospaced: true)
                    detail("Hard links", String(member.hardLinkCount))
                    detail("Volume index", String(member.volume))
                }
                .padding(.top, 2)
            }
            .font(.system(size: Design.smallSize))
            .padding(.top, 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// The tags of a copy.
    ///
    /// The tags are the ones macOS keeps for the file, so that the same
    /// tags are shown in Finder. A file with no tags says so, and the
    /// menu to put one on it is right there.
    private func tagRow(_ member: GroupMember) -> some View {
        let names = model.tags(of: member)

        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Tags")
                .font(.system(size: Design.smallSize))
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)

            if names.isEmpty {
                Text("None")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(.tertiary)
            } else {
                HStack(spacing: 6) {
                    ForEach(names, id: \.self) { name in
                        HStack(spacing: 3) {
                            TagDot(name: name)
                            Text(name)
                                .font(.system(size: Design.smallSize))
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
    }

    /// One line of the details.
    private func detail(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: Design.bodySize))
                .foregroundStyle(Design.muted)
                .frame(width: 96, alignment: .leading)

            Text(value)
                .font(.system(size: Design.bodySize))
                .lineLimit(2)
                .truncationMode(.head)
                .textSelection(.enabled)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
    }

    /// The name of the drive a file is on.
    private func driveName(of member: GroupMember) -> String {
        model.volumes.first { $0.index == member.volume }?.name ?? "Drive \(member.volume)"
    }

    /// The kind of the file.
    private func fileType(of member: GroupMember) -> String {
        let url = URL(fileURLWithPath: member.path)
        guard let values = try? url.resourceValues(forKeys: [.contentTypeKey]),
              let type = values.contentType,
              let description = type.localizedDescription else {
            return "Document"
        }
        return description
    }

    /// When the file was made.
    ///
    /// The core does not carry the creation time into the results, so
    /// it is read from the file itself. It is read once, when the
    /// details are asked for, and not for every row.
    private func createdText(of member: GroupMember) -> String {
        let url = URL(fileURLWithPath: member.path)
        guard let values = try? url.resourceValues(forKeys: [.creationDateKey]),
              let created = values.creationDate else {
            return "Unknown"
        }
        return created.formatted(date: .abbreviated, time: .shortened)
    }

    /// Whether the copy is the one that is kept.
    private func isKeeper(_ member: GroupMember, in group: DuplicateGroup) -> Bool {
        model.keeper(of: group)?.path == member.path
    }

    /// The footer of the inspector.
    private func footer(_ group: DuplicateGroup) -> some View {
        VStack(spacing: 10) {
            if let keeper = model.keeper(of: group) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Keeping")
                            .font(.system(size: Design.smallSize))
                            .foregroundStyle(.secondary)
                        Text(keeper.name)
                            .font(.system(size: Design.bodySize))
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Keeping \(keeper.name)")
            }

            HStack(spacing: 8) {
                Button {
                    model.toggleQuickLook()
                } label: {
                    Label("Quick Look", systemImage: "eye")
                        .frame(maxWidth: .infinity)
                }
                .help("Look at the files without leaving the app (space bar)")

                Button {
                    model.requestTrashMove()
                } label: {
                    Label("Move to Trash", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .disabled(model.selectedCount == 0 || model.cleanupBlockedReason != nil)
                .help(model.cleanupBlockedReason ?? "Move the picked files to the Trash")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

/// The coloured dot of a Finder tag.
///
/// The dot is what Finder shows next to the name of a file, and it is
/// the same colour for the same tag.
struct TagDot: View {
    /// The name of the tag.
    var name: String

    var body: some View {
        Circle()
            .fill(TagColor.color(for: name))
            .frame(width: 7, height: 7)
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
            .help(name)
            .accessibilityLabel(name)
    }
}

/// A file in the inspector.
struct MemberRow: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The file this row shows.
    var member: GroupMember

    /// The group the file belongs to.
    var group: DuplicateGroup

    var body: some View {
        HStack(spacing: 8) {
            Button {
                model.toggleSelection(member)
            } label: {
                Image(systemName: model.isSelected(member) ? "checkmark.square.fill" : "square")
                    .foregroundStyle(model.isSelected(member) ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(model.isSelected(member) ? "Do not move this file" : "Move this file to the Trash")
            .accessibilityLabel(model.isSelected(member) ? "Unpick \(member.name)" : "Pick \(member.name)")
            .accessibilityValue(model.isSelected(member) ? "Will be moved to the Trash" : "Will be kept")
            .accessibilityAddTraits(model.isSelected(member) ? [.isSelected] : [])

            if model.preferences.showsThumbnails {
                FilePicture(url: URL(fileURLWithPath: member.path), size: 32)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(member.name)
                        .font(.system(size: Design.bodySize + 1, weight: .medium))
                        .lineLimit(1)

                    if isKeeper {
                        Image(systemName: "lock.fill")
                            .font(.system(size: Design.smallSize))
                            .foregroundStyle(.green)
                            .help("This copy is kept")
                            .accessibilityHidden(true)
                    }

                    if member.isHardLink {
                        Image(systemName: "link")
                            .font(.system(size: Design.smallSize))
                            .foregroundStyle(Design.muted)
                            .help("This is another name for a file in this group")
                            .accessibilityHidden(true)
                    }
                }

                HStack(spacing: 4) {
                    Text(member.directory)
                        .font(.system(size: Design.bodySize))
                        .foregroundStyle(Design.muted)
                        .lineLimit(1)
                        .truncationMode(.head)

                    ForEach(model.tags(of: member), id: \.self) { name in
                        TagDot(name: name)
                    }
                }
            }

            Spacer(minLength: 4)

            // The size is lined up in a column of its own width.
            VStack(alignment: .trailing, spacing: 1) {
                Text(member.sizeText)
                    .font(.system(size: Design.bodySize))
                    .monospacedDigit()
                    .frame(width: Design.sizeColumn, alignment: .trailing)

                Text(member.modifiedDate, format: .dateTime.year().month().day())
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(Design.faint)
                    .frame(width: Design.sizeColumn, alignment: .trailing)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Keep This One") {
                Task { await model.setKeeper(member, in: group) }
            }
            Button("Show Details") {
                model.focusedMemberPath = member.path
            }
            Button("Quick Look") {
                model.toggleQuickLook()
            }
            Button("Reveal in Finder") {
                reveal(member)
            }
            Divider()
            Menu("Tag As") {
                ForEach(model.knownTagNames, id: \.self) { name in
                    Button {
                        model.addTags([name], to: [member.path])
                    } label: {
                        Label(name, systemImage: "circle.fill")
                            .foregroundStyle(TagColor.color(for: name))
                    }
                }
                Divider()
                Button {
                    model.askForNewTag(on: [member.path])
                } label: {
                    Label("New Tag…", systemImage: "tag.badge.plus")
                }
                Button("Remove All Tags") {
                    model.removeTags(model.tags(of: member), from: [member.path])
                }
                .disabled(model.tags(of: member).isEmpty)
            }
            Divider()
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(member.path, forType: .string)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(member.name)
        .accessibilityValue("\(member.sizeText), \(isKeeper ? "the keeper" : "a copy")")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Press to show the details of this file")
    }

    /// Whether this member is the keeper.
    private var isKeeper: Bool {
        model.keeper(of: group)?.path == member.path
    }

    /// Shows the file in Finder.
    private func reveal(_ member: GroupMember) {
        let url = URL(fileURLWithPath: member.path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
