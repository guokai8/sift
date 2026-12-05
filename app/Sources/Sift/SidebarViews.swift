import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The sidebar of the window.
///
/// The tree is the one the spec asks for: the places that are scanned,
/// the drives under internal and external storage, and the folders the
/// user picked. The permission to clean a drive is a separate thing
/// from picking it for a scan, and it is shown apart from it.
struct SidebarView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            List {
                locationsSection
                drivesSection
                foldersSection
                cleanupSection
            }
            .listStyle(.sidebar)

            if model.isScanning {
                ScanStatusBar()
            }
        }
    }

    // MARK: - Locations

    /// The places the app is looking at.
    private var locationsSection: some View {
        Section("Locations") {
            LocationRow(
                symbol: "square.grid.2x2",
                title: String(localized: "All Locations"),
                subtitle: nil,
                isCurrent: model.currentLocation == .all
            ) {
                Task { await model.chooseLocation(.all) }
            }

            ForEach(model.volumes) { volume in
                LocationRow(
                    symbol: volume.symbol,
                    title: volume.name,
                    subtitle: volume.capacityText,
                    isCurrent: model.currentLocation == .volume(volume.index)
                ) {
                    Task { await model.chooseLocation(.volume(volume.index)) }
                }
            }

            ForEach(model.selectedFolders, id: \.self) { folder in
                LocationRow(
                    symbol: "folder",
                    title: folder.lastPathComponent,
                    subtitle: folder.deletingLastPathComponent().path,
                    isCurrent: model.currentLocation == .folder(folder)
                ) {
                    Task { await model.chooseLocation(.folder(folder)) }
                }
            }
        }
    }

    // MARK: - Drives

    /// The drives that are picked for scanning.
    private var drivesSection: some View {
        Section {
            if internalVolumes.isEmpty && externalVolumes.isEmpty {
                Text("No drives are mounted.")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(.secondary)
            } else {
                if !internalVolumes.isEmpty {
                    Text("Internal")
                        .font(.system(size: Design.smallSize))
                        .foregroundStyle(.secondary)

                    ForEach(internalVolumes) { volume in
                        VolumeRow(volume: volume)
                    }
                }

                if !externalVolumes.isEmpty {
                    Text("External")
                        .font(.system(size: Design.smallSize))
                        .foregroundStyle(.secondary)

                    ForEach(externalVolumes) { volume in
                        VolumeRow(volume: volume)
                    }
                }
            }
        } header: {
            Text("Drives")
        } footer: {
            Text("A drive is scanned when it is ticked. The tick is what is picked; the switch further down is the permission to move files there.")
        }
    }

    /// The volumes that are inside this Mac.
    private var internalVolumes: [Volume] {
        model.volumes.filter(\.isInternal)
    }

    /// The volumes that are not inside this Mac.
    private var externalVolumes: [Volume] {
        model.volumes.filter { !$0.isInternal }
    }

    // MARK: - Folders

    /// The folders that are picked for scanning.
    private var foldersSection: some View {
        Section {
            if model.selectedFolders.isEmpty {
                Text("No folders are picked.")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.selectedFolders, id: \.self) { folder in
                    FolderRow(folder: folder)
                }
            }

            Button {
                model.chooseFoldersToAdd()
            } label: {
                Label("Add Folder…", systemImage: "plus")
            }
            .buttonStyle(.plain)
        } header: {
            Text("Folders")
        }
    }

    // MARK: - Cleanup

    /// The permission to move files to the Trash.
    ///
    /// The permission is shown on its own, because it is not the same
    /// thing as picking a drive for a scan. A drive can be scanned and
    /// still not be cleaned.
    private var cleanupSection: some View {
        Section {
            if model.volumes.isEmpty {
                Text("No drives are mounted.")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.volumes) { volume in
                    CleanupPermissionRow(volume: volume)
                }
            }
        } header: {
            Text("Cleanup permission")
        } footer: {
            Text("Files are moved to the Trash only on a drive that is allowed here, and only after every file is checked again.")
        }
    }
}

/// The sheet that lets the user pick the drives to scan.
struct DriveChooserSheet: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// Closes the sheet.
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Choose Drives")
                    .font(.system(size: Design.sheetTitleSize, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)

            Divider()

            List {
                ForEach(model.volumes) { volume in
                    Toggle(isOn: Binding(
                        get: { model.isSelected(volume) },
                        set: { _ in model.toggleSelection(volume) }
                    )) {
                        HStack(spacing: 8) {
                            Image(systemName: volume.symbol)
                                .frame(width: 18)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(volume.name)
                                Text(volume.capacityText)
                                    .font(.system(size: Design.smallSize))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(volume.isReadOnly)
                    .help(volume.isReadOnly ? "\(volume.name) is mounted read-only." : "Scan this drive")
                }
            }
            .listStyle(.inset)

            Divider()

            HStack {
                Text("\(model.scopedVolumes.count) of \(model.volumes.count) drives selected")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Start Scan") {
                    let indices = model.selectedVolumeIndices
                    Task { await model.scanVolumes(indices) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.scopedVolumes.isEmpty)
                .help("Scan only the drives that are ticked")
            }
            .padding(12)
        }
        .frame(minWidth: 420, minHeight: 320)
    }
}
