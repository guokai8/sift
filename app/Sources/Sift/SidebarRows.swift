import SwiftUI

/// A place in the sidebar.
///
/// The row is a button: clicking it makes the place the one the
/// results are shown for.
struct LocationRow: View {
    /// The symbol of the place.
    var symbol: String

    /// The name of the place.
    var title: String

    /// The line under the name.
    var subtitle: String?

    /// Whether this is the place the app is looking at.
    var isCurrent: Bool

    /// What happens when the row is clicked.
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .frame(width: 16)
                    .foregroundStyle(isCurrent ? Color.accentColor : Design.muted)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .lineLimit(1)
                        .fontWeight(isCurrent ? .medium : .regular)

                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: Design.smallSize))
                            .foregroundStyle(Design.muted)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }

                Spacer(minLength: 0)

                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: Design.smallSize, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(isCurrent ? "Current location" : "")
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }
}

/// A drive in the sidebar.
struct VolumeRow: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The drive this row shows.
    var volume: Volume

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: volume.symbol)
                .foregroundStyle(volume.isExternal ? Design.muted : Color.primary)
                .frame(width: 18)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(volume.name)
                    .lineLimit(1)

                Text(volume.capacityText)
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(Design.muted)
            }

            Spacer()

            Button {
                model.toggleSelection(volume)
            } label: {
                Image(systemName: model.isSelected(volume) ? "checkmark.square.fill" : "square")
                    .foregroundStyle(model.isSelected(volume) ? Color.accentColor : Design.muted)
            }
            .buttonStyle(.plain)
            .help(model.isSelected(volume) ? "Leave this drive out of the scan" : "Scan this drive")
            .accessibilityLabel(model.isSelected(volume)
                ? "Leave \(volume.name) out of the scan"
                : "Scan \(volume.name)")
            .accessibilityValue(model.isSelected(volume) ? "Scanned" : "Not scanned")
            .accessibilityAddTraits(model.isSelected(volume) ? [.isSelected] : [])
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.toggleSelection(volume)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(volume.name)
        .accessibilityValue(model.isSelected(volume) ? "Scanned" : "Not scanned")
        .accessibilityHint(model.isSelected(volume) ? "Click to leave this drive out" : "Click to scan this drive")
        .help(model.isSelected(volume) ? "Click to leave this drive out" : "Click to scan this drive")
    }
}

/// A folder in the sidebar.
struct FolderRow: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The folder this row shows.
    var folder: URL

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .foregroundStyle(Design.muted)
                .frame(width: 18)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(folder.lastPathComponent)
                    .lineLimit(1)

                Text(folder.deletingLastPathComponent().path)
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(Design.muted)
                    .lineLimit(1)
                    .truncationMode(.head)
            }

            Spacer(minLength: 4)

            Button {
                model.selectedFolders.removeAll { $0 == folder }
            } label: {
                Image(systemName: "minus.circle")
                    .foregroundStyle(Design.muted)
            }
            .buttonStyle(.plain)
            .help("Remove this folder from the scan")
            .accessibilityLabel("Remove \(folder.lastPathComponent) from the scan")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(folder.lastPathComponent)
    }
}
