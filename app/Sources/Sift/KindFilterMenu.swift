import SwiftUI

/// The menu that filters the results by the kind of file.
///
/// The kinds are the same as the ones in the settings: the same names
/// and the same extensions. A kind that is chosen narrows the results
/// down to the files of that kind, and the filter is made by the core,
/// so that a page holds the groups that match.
///
/// The menu says how many kinds are chosen, so that the user sees that
/// a filter is on even when the menu is closed.
struct KindFilterMenu: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            ForEach(FileKind.allCases) { kind in
                Button {
                    Task { await toggle(kind) }
                } label: {
                    Label(label(for: kind), systemImage: symbol(for: kind))
                }
            }

            Divider()

            // An extension of the user's own, so that one particular
            // file type can be shown without choosing a whole kind.
            Menu {
                TextField("Extension, e.g. md", text: $model.customExtensions)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        let text = model.customExtensions
                        Task { await model.setCustomExtensions(text) }
                    }
            } label: {
                Label(
                    model.customExtensions.isEmpty ? "Other Extensions…" : model.customExtensions,
                    systemImage: "text.cursor"
                )
            }

            if !model.resultKinds.isEmpty || !model.customExtensions.isEmpty {
                Divider()
                Button("Show Everything") {
                    Task { await model.setResultKinds([]) }
                    Task { await model.setCustomExtensions("") }
                }
            }
        } label: {
            // The button says the kinds that are chosen, so that the
            // user sees that a filter is on even when the menu is
            // closed.
            HStack(spacing: 4) {
                Image(systemName: model.resultKinds.isEmpty && model.customExtensions.isEmpty
                    ? "line.3.horizontal.decrease.circle"
                    : "line.3.horizontal.decrease.circle.fill")
                Text(title)
            }
            .font(.system(size: Design.smallSize))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Show only the files of one or more kinds")
    }

    /// The name on the button.
    ///
    /// The name says how many kinds are chosen, and not which ones: the
    /// menu says which ones.
    private var title: String {
        if !model.customExtensions.isEmpty {
            return "Custom"
        }
        return model.resultKinds.isEmpty ? "All Kinds" : "\(model.resultKinds.count) Kinds"
    }

    /// The name of a kind in the menu.
    ///
    /// A kind that is chosen says so.
    private func label(for kind: FileKind) -> String {
        model.resultKinds.contains(kind) ? "✓ \(kind.title)" : kind.title
    }

    /// The symbol of a kind.
    private func symbol(for kind: FileKind) -> String {
        switch kind {
        case .images: return "photo"
        case .documents: return "doc.text"
        case .archives: return "archivebox"
        case .audio: return "music.note"
        case .video: return "film"
        case .code: return "chevron.left.forwardslash.chevron.right"
        }
    }

    /// Turns a kind on, or off when it is already on.
    private func toggle(_ kind: FileKind) async {
        var kinds = model.resultKinds
        if kinds.contains(kind) {
            kinds.remove(kind)
        } else {
            kinds.insert(kind)
        }
        await model.setResultKinds(kinds)
    }
}
