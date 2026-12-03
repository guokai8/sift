import SwiftUI

/// The permission to clean a drive.
///
/// The switch is a switch and not a tick, because it is not the same
/// thing as picking the drive for a scan.
struct CleanupPermissionRow: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The drive this row shows.
    var volume: Volume

    var body: some View {
        Toggle(isOn: Binding(
            get: { model.isCleanupAllowed(volume) },
            set: { allowed in
                Task { await model.setCleanupAllowed(allowed, for: volume) }
            }
        )) {
            HStack(spacing: 6) {
                Image(systemName: volume.symbol)
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 0) {
                    Text(volume.name)
                        .lineLimit(1)

                    if model.isRemembered(volume) {
                        Text("Remembered")
                            .font(.system(size: Design.smallSize))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .disabled(volume.isReadOnly)
        .help(model.cleanupBlockedReason(volume) ?? "Allow files to be moved to the Trash on this drive")
        .accessibilityLabel("Allow cleanup on \(volume.name)")
    }
}

/// The bar that shows the scan's progress.
struct ScanStatusBar: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(model.scanProgress.cancelled ? "Stopping…" : "Scanning…")
                    .font(.system(size: Design.smallSize))
                Spacer()
                Text("\(model.scanProgress.files) files")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(.secondary)
            }

            ProgressView()
                .progressViewStyle(.linear)
        }
        .padding(10)
        .background(.bar)
    }
}

/// The view shown while a scan is running.
struct ScanningView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)

            Text(model.scanProgress.cancelled ? "Stopping the scan…" : "Looking for duplicates…")
                .font(.system(size: Design.sheetTitleSize, weight: .semibold))

            Text("\(model.scanProgress.files) files, \(model.scanProgress.dirs) folders")
                .font(.system(size: Design.smallSize))
                .foregroundStyle(.secondary)

            Button("Stop") {
                Task { await model.cancelScan() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The view shown when there is nothing to show.
///
/// After a scan that found nothing this says so, and says why.
struct EmptyResultsView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Design.faint)
                .accessibilityHidden(true)

            Text("No duplicates found")
                .font(.system(size: 15, weight: .medium))

            Text("Every file in the scanned places has its own content.")
                .font(.system(size: Design.bodySize + 1))
                .foregroundStyle(Design.muted)
                .multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
