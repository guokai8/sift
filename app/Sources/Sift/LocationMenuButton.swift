import SwiftUI

/// The button in the toolbar that says where the app is looking.
///
/// It shows the symbol of the place and its name, and opens a menu of
/// the places there are: the internal storage, every mounted volume and
/// every folder that was picked for scanning. Choosing one of them makes
/// it the place the results are shown for.
///
/// The menu also holds the way out of the current scan: another folder,
/// another drive, or a scan again of what is picked now. The three
/// controls used to be a bar of their own above the panels, and the bar
/// left a wide gap between the name of the place and the buttons. They
/// live here now, where the rest of the controls are.
struct LocationMenuButton: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            sections
            scanActions
        } label: {
            HStack(spacing: 5) {
                Image(systemName: model.currentLocation.symbol(volumes: model.volumes))
                    .accessibilityHidden(true)

                Text(model.currentLocation.name(volumes: model.volumes))
                    .lineLimit(1)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Where the results are shown, and where to scan next")
        .accessibilityLabel("Location")
        .accessibilityValue(model.currentLocation.name(volumes: model.volumes))
        .accessibilityHint("Opens the list of drives and folders")
    }

    /// The places there are.
    @ViewBuilder
    private var sections: some View {
        Button {
            choose(.all)
        } label: {
            Label {
                Text("All Locations")
            } icon: {
                Image(systemName: "square.grid.2x2")
            }
        }

        if !internalVolumes.isEmpty {
            Section("Internal Storage") {
                ForEach(internalVolumes) { volume in
                    volumeButton(volume)
                }
            }
        }

        if !externalVolumes.isEmpty {
            Section("External Storage") {
                ForEach(externalVolumes) { volume in
                    volumeButton(volume)
                }
            }
        }

        if !model.selectedFolders.isEmpty {
            Section("Folders") {
                ForEach(model.selectedFolders, id: \.self) { folder in
                    folderButton(folder)
                }
            }
        }
    }

    /// The ways out of the current scan.
    ///
    /// They are the way to scan another place without leaving the window.
    private var scanActions: some View {
        Section {
            Button {
                model.chooseFoldersToScan()
            } label: {
                Label("Scan Other Folders…", systemImage: "folder.badge.plus")
            }
            .disabled(model.isScanning)

            Button {
                model.isDriveChooserVisible = true
            } label: {
                Label("Scan Other Drives…", systemImage: "internaldrive")
            }
            .disabled(model.isScanning)

            Divider()

            Button {
                Task { await model.startScan() }
            } label: {
                Label(
                    model.hasScanned ? "Rescan" : "Scan Now",
                    systemImage: "arrow.clockwise"
                )
            }
            .disabled(model.scopeNames.isEmpty || model.isScanning)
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

    /// The item that stands for a volume.
    private func volumeButton(_ volume: Volume) -> some View {
        Button {
            choose(.volume(volume.index))
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(volume.name)
                    Text(capacityText(volume))
                        .font(.system(size: Design.smallSize))
                }
            } icon: {
                Image(systemName: volume.symbol)
            }
        }
    }

    /// The item that stands for a folder.
    private func folderButton(_ folder: URL) -> some View {
        Button {
            choose(.folder(folder))
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(folder.lastPathComponent)
                    Text(folder.deletingLastPathComponent().path)
                        .font(.system(size: Design.smallSize))
                        .lineLimit(1)
                }
            } icon: {
                Image(systemName: "folder")
            }
        }
    }

    /// The capacity and the free space of a volume, as one line.
    private func capacityText(_ volume: Volume) -> String {
        let free = volume.freeSpaceText
        return "\(volume.capacityText) · \(free) free"
    }

    /// Makes a place the one the results are shown for.
    ///
    /// The place is also picked for scanning, because a place the user
    /// asks to look at is a place they mean to scan. A volume that is
    /// already picked is left alone.
    private func choose(_ location: ScanLocation) {
        if case .volume(let index) = location {
            if let volume = model.volumes.first(where: { $0.index == index }),
               !model.isSelected(volume) {
                model.toggleSelection(volume)
            }
        }

        if case .folder(let url) = location,
           !model.selectedFolders.contains(url) {
            model.addFolderToScan(url)
        }

        Task { await model.chooseLocation(location) }
    }
}
