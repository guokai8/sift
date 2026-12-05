import SwiftUI

/// The look of the app.
///
/// The app is a tool, so the look is quiet: one accent colour, a
/// small set of sizes for text, and a spacing rhythm that every panel
/// follows. The panels are separated by hairlines and not by boxes, so
/// that the window reads as one surface rather than as a pile of
/// cards.
///
/// The colours are the system's own, so that the app looks at home in
/// both the light and the dark appearance and follows the accent the
/// user has chosen.
enum Design {
    // MARK: - The measurements

    /// The width of the hairline that separates two panels.
    static let hairline: CGFloat = 1

    /// The padding of the outside of a bar.
    static let barPadding: CGFloat = 12

    /// The padding of the inside of a bar.
    static let barPaddingVertical: CGFloat = 8

    /// The spacing between the parts of a bar.
    static let barSpacing: CGFloat = 10

    /// The corner of a small control.
    static let corner: CGFloat = 6

    /// The corner of a picture.
    static let pictureCorner: CGFloat = 8

    /// The width of the column that holds the size of a file.
    ///
    /// The sizes are lined up in a column of this width, so that the eye
    /// can go down the column and compare them without reading each
    /// number on its own.
    static let sizeColumn: CGFloat = 76

    /// The width of the column that holds a count.
    static let countColumn: CGFloat = 44

    /// The distance from the left of a row to the name of the file.
    ///
    /// The check box and the picture come before the name, and the
    /// heading of the column has to sit above the name and not above
    /// the check box.
    static let nameInset: CGFloat = 16 + 10 + 36 + 10

    // MARK: - The colours

    /// The colour of a picture that stands for a file.
    ///
    /// A picture that has no colour of its own is the system's own
    /// grey, so that it is clear that there is nothing to show.
    static let thumbnailPlaceholder = Color(nsColor: .controlBackgroundColor)

    /// The colour of the hairline between two panels.
    ///
    /// The system's own separator is used, because it is the colour
    /// that the rest of the system draws its own lines with.
    static let separator = Color(nsColor: .separatorColor)

    /// The colour of the bar at the top of a panel.
    ///
    /// The bar is the system's own control background, which is a shade
    /// away from the window's own. That is what tells the head of a
    /// panel apart from the list under it.
    static let barBackground = Color(nsColor: .controlBackgroundColor)

    /// The colour of the text that is not the most important text.
    ///
    /// The secondary label of the system is used and not a grey of the
    /// app's own, so that the text stays readable in both the light and
    /// the dark appearance.
    static let muted = Color.secondary

    /// The colour of the text that is the least important.
    ///
    /// The tertiary label of the system is used. It is the system's own
    /// step down from the secondary, and it is the step that still keeps
    /// the contrast the guidelines ask for. A grey of the app's own
    /// would go too far and the text would be hard to read.
    static let faint = Color(nsColor: .tertiaryLabelColor)

    // MARK: - The type

    /// The size of the title of a bar.
    ///
    /// The size of a title is the size the system uses for a title of
    /// its own, so that the panels and the rest of the window read as
    /// one thing.
    static let titleSize: CGFloat = 13

    /// The size of the text of a bar.
    ///
    /// The text of a panel is the size the system uses for a row of a
    /// list. Smaller text is hard to read in a narrow panel.
    static let bodySize: CGFloat = 13

    /// The size of the smallest text of a panel.
    ///
    /// This is for the lines that carry a fact the user reads only
    /// when they are looking for it.
    static let smallSize: CGFloat = 11

    /// The size of the title of a sheet or a dialog.
    ///
    /// A sheet is a thing of its own and its title is a step above the
    /// title of a bar.
    static let sheetTitleSize: CGFloat = 15

    /// The size of the title of an empty panel.
    ///
    /// The symbol of an empty panel is big and quiet, and the text under
    /// it says what the panel would hold.
    static let emptySymbolSize: CGFloat = 30

    /// The size of the title of the first run screen.
    static let appTitleSize: CGFloat = 34

    /// The size of the symbol of a warning.
    static let warningSymbolSize: CGFloat = 36
}

// MARK: - The parts

/// The title of a bar, and the line under it.
///
/// The two lines are one unit: the title says what the panel is, and
/// the line under it says what is in it. They are held together so
/// that a panel always reads the same way.
struct PanelHeading: View {
    /// The title.
    var title: String

    /// The line under the title.
    var subtitle: String?

    /// The symbol shown in front of the title.
    var symbol: String?

    /// The colour of the symbol.
    var symbolStyle: AnyShapeStyle = AnyShapeStyle(Color.accentColor)

    /// A view shown at the end of the title line.
    var accessory: AnyView?

    init(
        title: String,
        subtitle: String? = nil,
        symbol: String? = nil,
        symbolStyle: AnyShapeStyle = AnyShapeStyle(Color.accentColor),
        accessory: AnyView? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.symbolStyle = symbolStyle
        self.accessory = accessory
    }

    var body: some View {
        // The alignment is the top and not the first baseline: a title
        // and a line under it are two lines, and the line under it
        // hangs below the baseline of the title. Aligned on the
        // baseline, the line is cut off.
        HStack(alignment: .top, spacing: 8) {
            titleBlock
                .accessibilityElement(children: .combine)
                .accessibilityLabel(subtitle.map { "\(title). \($0)" } ?? title)

            Spacer(minLength: 8)

            if let accessory {
                accessory
            }
        }
    }

    /// The symbol and the two lines of the title.
    private var titleBlock: some View {
        HStack(alignment: .top, spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: Design.titleSize))
                    .foregroundStyle(symbolStyle)
                    .accessibilityHidden(true)
                    .padding(.top, 1)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: Design.titleSize, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: Design.bodySize))
                        .foregroundStyle(Design.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }
}

/// A bar that holds the filter of a list.
///
/// The bar is one surface and not a row of controls: the controls sit
/// on a single background, so that the panel reads as one thing.
struct FilterBar<Content: View>: View {
    /// The content of the bar.
    @ViewBuilder var content: Content

    /// Whether the bar has a line under it.
    ///
    /// A bar that is followed by another bar does not need one: the
    /// line of the bar below it is enough.
    var showsSeparator: Bool = true

    init(showsSeparator: Bool = true, @ViewBuilder content: () -> Content) {
        self.showsSeparator = showsSeparator
        self.content = content()
    }

    var body: some View {
        HStack(spacing: Design.barSpacing) {
            content
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Design.barPadding)
        .padding(.vertical, Design.barPaddingVertical)
        .background(.bar)
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle()
                    .fill(Design.separator)
                    .frame(height: Design.hairline)
            }
        }
    }
}

/// A field that the user types into.
///
/// The field is a plain one with a frame of its own, so that it can be
/// told apart from the text around it and so that the focus of the
/// field can be seen.
struct SearchField: View {
    /// The text in the field.
    @Binding var text: String

    /// The placeholder of the field.
    var placeholder: String

    /// The symbol shown in front of the text.
    var symbol: String = "magnifyingglass"

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: Design.bodySize))
                .foregroundStyle(Design.muted)
                .accessibilityHidden(true)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: Design.bodySize))

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: Design.bodySize))
                        .foregroundStyle(Design.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the filter")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: Design.corner)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Design.corner)
                .strokeBorder(Design.separator, lineWidth: Design.hairline)
        )
    }
}

/// A number that is shown next to a label.
///
/// The numbers are lined up with each other, so that the eye can go
/// down the column and compare them. The label is in the ordinary
/// case of the system's own small text: small capitals at this size
/// are hard to read, and the label does not need to shout to be read.
struct StatValue: View {
    /// The number.
    var value: String

    /// The label under the number.
    var label: String

    /// Whether the number is the one the eye should go to.
    var isHighlighted: Bool = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(value)
                .font(.system(size: Design.titleSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isHighlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .lineLimit(1)

            Text(label)
                .font(.system(size: Design.smallSize))
                .foregroundStyle(Design.faint)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(value) \(label)")
    }
}

/// A bar that says what the results are.
///
/// The numbers are the most important thing in the panel, so they are
/// given the most weight and the text around them is quiet.
struct ResultSummary: View {
    /// The number of groups.
    var groups: UInt64

    /// The number of files.
    var files: UInt64

    /// The size that can be freed.
    var reclaimable: String

    /// The number of files that are picked, if any.
    var selectedCount: Int = 0

    /// The size of the files that are picked.
    var selectedSize: String = ""

    var body: some View {
        HStack(spacing: 14) {
            StatValue(value: "\(groups)", label: String(localized: "groups"))
            StatValue(value: "\(files)", label: String(localized: "files"))
            StatValue(value: reclaimable, label: String(localized: "can be freed"), isHighlighted: true)

            Spacer(minLength: 8)

            if selectedCount > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: Design.bodySize))
                        .accessibilityHidden(true)
                    Text("\(selectedCount) picked")
                        .font(.system(size: Design.bodySize))
                        .monospacedDigit()
                    if !selectedSize.isEmpty {
                        Text("· \(selectedSize)")
                            .font(.system(size: Design.bodySize))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, Design.barPadding)
        .padding(.bottom, 8)
        .padding(.top, 2)
    }
}

/// A picture of a file.
///
/// The picture keeps the shape of the file, so that a picture and a
/// document do not look the same. The frame is drawn in the app's own
/// hairline, so that the picture sits on the surface it is on.
struct FilePicture: View {
    /// The file the picture is of.
    var url: URL

    /// The width of the picture.
    var size: CGFloat = 40

    var body: some View {
        FileThumbnail(url: url, size: CGSize(width: size, height: size))
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: Design.pictureCorner))
            .overlay {
                RoundedRectangle(cornerRadius: Design.pictureCorner)
                    .strokeBorder(Design.separator, lineWidth: Design.hairline)
            }
            .background(Design.thumbnailPlaceholder)
    }
}
