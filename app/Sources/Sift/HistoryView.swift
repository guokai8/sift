import SwiftUI
import AppKit

/// The log of what was done to the user's files.
///
/// Every file that was moved to the Trash is written down before it is
/// moved, and the record is kept. The panel shows that record, so that
/// the user can see what the app did and can put a file back.
struct HistoryView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            PanelHeading(
                title: String(localized: "History"),
                subtitle: model.history.isEmpty
                    ? "Nothing has been moved yet"
                    : "\(model.history.count) operations",
                symbol: "clock.arrow.circlepath",
                accessory: AnyView(refreshButton)
            )
            .padding(.horizontal, Design.barPadding)
            .padding(.vertical, Design.barPaddingVertical)
            .background(Design.barBackground)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Design.separator)
                    .frame(height: Design.hairline)
            }

            Divider()

            if model.history.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(Design.faint)
                        .accessibilityHidden(true)
                    Text("Nothing has been moved yet")
                        .font(.system(size: Design.bodySize + 1))
                        .foregroundStyle(Design.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Nothing has been moved yet")
            } else {
                List {
                    ForEach(model.history) { operation in
                        HistoryRow(operation: operation)
                    }
                }
                .listStyle(.inset)
                .accessibilityLabel("The log of the files that were moved")
            }
        }
    }

    /// The button that reads the log again.
    private var refreshButton: some View {
        Button {
            Task { await model.reloadHistory() }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Design.muted)
        .help("Read the log again")
        .disabled(model.history.isEmpty)
    }
}

/// One moved file in the log.
struct HistoryRow: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The operation.
    var operation: CleanupOperation

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // The state is shown as a filled badge, so that the state of
            // an operation can be told from the shape of the badge and
            // not only from its colour.
            ZStack {
                Circle()
                    .fill(color.opacity(0.16))
                Image(systemName: symbol)
                    .font(.system(size: Design.smallSize, weight: .semibold))
                    .foregroundStyle(color)
            }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: Design.bodySize, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.head)

                Text(detail)
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(Design.muted)
                    .lineLimit(2)
                    .truncationMode(.middle)

                if let failure = operation.failure {
                    Text(failure)
                        .font(.system(size: Design.smallSize))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            if operation.trashPath != nil {
                Button {
                    Task { await model.restoreFromTrash(operation) }
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Design.muted)
                .help("Put the file back where it was")
                .accessibilityLabel("Put \(name) back where it was")

                Button {
                    reveal()
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Design.muted)
                .help("Show the file in the Trash")
                .accessibilityLabel("Show \(name) in the Trash")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name), \(detail)")
    }

    /// The name of the file.
    private var name: String {
        (operation.originalPath as NSString).lastPathComponent
    }

    /// The path and the time.
    private var detail: String {
        let time = Date(timeIntervalSince1970: TimeInterval(operation.createdAt))
            .formatted(date: .abbreviated, time: .shortened)
        return "\(operation.originalPath) · \(time)"
    }

    /// The symbol that stands for the state of the operation.
    private var symbol: String {
        switch operation.state {
        case "done": return "checkmark.circle.fill"
        case "failed": return "exclamationmark.triangle.fill"
        case "restored": return "arrow.uturn.backward.circle.fill"
        default: return "clock"
        }
    }

    /// The colour of the badge.
    private var color: Color {
        switch operation.state {
        case "done": return .green
        case "failed": return .orange
        case "restored": return .blue
        default: return Design.muted
        }
    }

    /// Shows the file in the Finder.
    private func reveal() {
        guard let path = operation.trashPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
