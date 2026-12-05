import SwiftUI

/// The list of duplicate groups.
struct GroupListView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The search text.
    @State private var searchText = ""

    var body: some View {
        VStack(spacing: 0) {
            // The filter bar.
            FilterBar {
                SearchField(text: $searchText, placeholder: String(localized: "Filter by name"))
                    .frame(maxWidth: 220)
                    .onSubmit { Task { await applyFilter() } }

                // The kinds of file the results are filtered by.
                KindFilterMenu()

                // The way the groups are grouped.
                Picker("", selection: $model.groupBy) {
                    ForEach(GroupBy.allCases) { by in
                        Text(by.title).tag(by)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                .help("Show the groups one by one, or grouped by the kind of file they are")

                Spacer(minLength: 0)
            }

            // The summary.
            ResultSummary(
                groups: model.page.total,
                files: model.page.files,
                reclaimable: model.page.duplicateDataText,
                selectedCount: model.selectedCount,
                selectedSize: model.selectedSizeText
            )

            Divider()

            // The headings of the columns. They say what the numbers on
            // the right of each row are, so that the numbers can be
            // read down the column instead of one row at a time.
            //
            // The headings are left out when the groups are grouped by
            // their category: the heading of the category says what the
            // rows below it are, and two rows of headings in a row say
            // the same thing twice.
            if model.groupBy != .kind {
                HStack(spacing: 10) {
                    Text("DUPLICATES")
                        .font(.system(size: Design.smallSize))
                        .foregroundStyle(Design.faint)
                        .padding(.leading, Design.nameInset)

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 0) {
                        Text("SIZE")
                            .font(.system(size: Design.smallSize))
                            .foregroundStyle(Design.faint)
                            .frame(width: Design.sizeColumn, alignment: .trailing)
                        Text("FREEABLE")
                            .font(.system(size: Design.smallSize))
                            .foregroundStyle(Design.faint)
                            .frame(width: Design.sizeColumn, alignment: .trailing)
                    }
                    .tracking(0.3)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(.bar)
                .accessibilityHidden(true)
            }

            // The groups.
            //
            // The categories are rows of their own and not the
            // sections of the list. A section of a list that picks a
            // row draws its heading in the style of the system's own,
            // and the heading here has to say how much can be freed in
            // the category, which is a number of the app's own.
            List(selection: $model.focusedGroup) {
                if model.groupBy == .kind {
                    ForEach(sections) { section in
                        CategoryHeader(section: section)
                            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 4, trailing: 12))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)

                        ForEach(section.groups) { group in
                            GroupRow(group: group)
                                .tag(group.id)
                                .listRowInsets(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12))
                        }
                    }
                } else {
                    ForEach(model.page.groups) { group in
                        GroupRow(group: group)
                            .tag(group.id)
                            .listRowInsets(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12))
                    }
                }

                if model.hasMoreGroups {
                    HStack {
                        Spacer()
                        Button("Load More") {
                            Task { await model.loadMore() }
                        }
                            .help("Show the next groups")
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }
            }
            .listStyle(.inset)
            .accessibilityLabel("Duplicate groups")
        }
        .onChange(of: searchText) { new in
            Task { await model.scheduleFilter(new) }
        }
        .onChange(of: model.resultKinds) { _ in
            Task { await applyFilter() }
        }
    }

    /// The groups, grouped by the kind of file they are.
    ///
    /// The groups of the page are grouped in the app and not in the
    /// core: the core pages the groups, and a page is one kind of
    /// file as often as it is another. Grouping in the app means the
    /// page is read the same way and only the heading is added.
    private var sections: [CategorySection] {
        model.sections
    }

    /// Applies the filter to the results.
    func applyFilter() async {
        await model.applyFilter(searchText)
    }
}

/// The heading of a category of duplicates.
///
/// The heading says what the groups below it are, how many there are
/// and how much space they take. The space is the number the user reads
/// first, so it leads.
///
/// The heading is a row of the list and not a section of it, because a
/// section of a list draws its heading in the system's own style, and
/// this one has to carry a number of the app's own.
struct CategoryHeader: View {
    /// The category the heading is for.
    var section: CategorySection

    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                // The box that picks the whole kind of file.
                //
                // The user wants to get rid of a kind of duplicate in
                // one go, and not one group at a time. The box picks
                // every duplicate of the kind and leaves the keeper of
                // every group alone.
                Button {
                    Task {
                        if model.isCategorySelected(section.category) {
                            await model.deselectCategory(section.category)
                        } else {
                            await model.selectCategory(section.category)
                        }
                    }
                } label: {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(isSelected
                    ? "Unpick every \(section.category.title.lowercased()) duplicate"
                    : "Pick every \(section.category.title.lowercased()) duplicate, keeping one copy")
                .accessibilityLabel(isSelected
                    ? "Unpick every \(section.category.title) duplicate"
                    : "Pick every \(section.category.title) duplicate")
                .accessibilityValue(isSelected ? "Picked" : "Not picked")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])

                Image(systemName: section.category.symbol)
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)

                Text(section.category.title)
                    .font(.system(size: Design.bodySize, weight: .semibold))

                Text("\(section.groupCount) groups")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(Design.muted)

                Spacer(minLength: 8)

                // The two numbers are lined up with the two numbers of
                // the rows below, so that the eye can go down the
                // columns.
                VStack(alignment: .trailing, spacing: 0) {
                    Text(section.totalSizeText)
                        .font(.system(size: Design.smallSize))
                        .foregroundStyle(Design.faint)
                        .frame(width: Design.sizeColumn, alignment: .trailing)
                    Text("\(section.duplicateDataText) free")
                        .font(.system(size: Design.smallSize, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .frame(width: Design.sizeColumn, alignment: .trailing)
                }
            }

            // The line under the heading, so that the category reads as
            // a heading and not as another row.
            Rectangle()
                .fill(Design.separator)
                .frame(height: Design.hairline)
        }
        .padding(.bottom, 2)
        .contentShape(Rectangle())
        .contextMenu {
            Button(isSelected ? "Unpick All \(section.category.title)" : "Pick All \(section.category.title)") {
                Task {
                    if isSelected {
                        await model.deselectCategory(section.category)
                    } else {
                        await model.selectCategory(section.category)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(section.category.title). \(section.groupCount) groups, \(section.duplicateDataText) can be freed"
        )
        .accessibilityHint("Press to pick every duplicate of this kind, keeping one copy of every group")
    }

    /// Whether every duplicate of the kind is picked.
    private var isSelected: Bool {
        model.isCategorySelected(section.category)
    }
}

/// A duplicate group in the list.
///
/// The row says what the group is, how many copies it has and where
/// they are. The copy that is kept is named, because the user has to
/// know which one the app is holding on to.
struct GroupRow: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The group this row shows.
    var group: DuplicateGroup

    var body: some View {
        HStack(spacing: 10) {
            // The check box that picks the whole group.
            Button {
                if isFullySelected {
                    model.deselectGroup(group)
                } else {
                    model.selectGroup(group)
                }
            } label: {
                Image(systemName: isFullySelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isFullySelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(isFullySelected ? "Unpick this group" : "Pick this group, keeping one copy")
            .accessibilityLabel(isFullySelected ? "Unpick \(group.displayName)" : "Pick \(group.displayName)")
            .accessibilityValue(isFullySelected ? "Picked" : "Not picked")
            .accessibilityAddTraits(isFullySelected ? [.isSelected] : [])

            // The picture of the file. It is the one thing that tells
            // the groups apart at a glance.
            FilePicture(url: URL(fileURLWithPath: group.members.first?.path ?? ""), size: 36)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(group.displayName)
                        .font(.system(size: Design.bodySize + 1, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    // The copies are a fact of their own and they are
                    // counted in a column of their own, so that the
                    // numbers line up down the list.
                    Text("\(group.copyCount)×")
                        .font(.system(size: Design.smallSize, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Design.muted)
                        .frame(width: Design.countColumn, alignment: .leading)
                        .accessibilityLabel("\(group.copyCount) copies")

                    if !tagNames.isEmpty {
                        HStack(spacing: 3) {
                            ForEach(tagNames, id: \.self) { name in
                                TagDot(name: name)
                            }
                        }
                    }
                }

                Text(subtitle)
                    .font(.system(size: Design.bodySize))
                    .foregroundStyle(Design.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            // The sizes are lined up in a column of their own width.
            VStack(alignment: .trailing, spacing: 1) {
                Text(group.sizeText)
                    .font(.system(size: Design.bodySize + 1, weight: .medium))
                    .monospacedDigit()
                    .frame(width: Design.sizeColumn, alignment: .trailing)

                Text("\(group.duplicateDataText) free")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(Design.muted)
                    .monospacedDigit()
                    .frame(width: Design.sizeColumn, alignment: .trailing)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Pick This Group") {
                model.selectGroup(group)
            }
            Button("Unpick This Group") {
                model.deselectGroup(group)
            }
            Button("Invert Selection in This Group") {
                model.invertSelection(in: group)
            }
            Divider()
            Menu("Tag As") {
                ForEach(model.knownTagNames, id: \.self) { name in
                    Button {
                        model.addTags([name], to: group.members.map(\.path))
                    } label: {
                        Label(name, systemImage: "circle.fill")
                            .foregroundStyle(TagColor.color(for: name))
                    }
                }
                Divider()
                Button {
                    model.askForNewTag(on: group.members.map(\.path))
                } label: {
                    Label("New Tag…", systemImage: "tag.badge.plus")
                }
            }
            Divider()
            Button("Keep This One") {
                if let keeper = model.keeper(of: group) {
                    Task { await model.setKeeper(keeper, in: group) }
                }
            }
            .disabled(model.keeper(of: group) == nil)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(group.displayName)
        .accessibilityValue("\(group.copyCount) copies, \(group.sizeText) each, \(group.duplicateDataText) can be freed")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Press to show the copies of this group in the inspector")
    }

    /// The tags of the copies of the group.
    ///
    /// The tags are the ones macOS keeps for the files, so that the
    /// same tags are shown in Finder. A copy that has a tag the others
    /// do not is a copy the user has marked on purpose.
    ///
    /// The tags of the copies are read when the page is loaded, and
    /// they are read off the main thread. They used to be read while
    /// the row was drawn: every row of the list read the attribute of
    /// every copy of its group from the disk, and scrolling the list
    /// read the disk again and again.
    private var tagNames: [String] {
        var names: Set<String> = []
        for member in group.members {
            names.formUnion(model.knownTags(of: member.path))
        }
        return names.sorted()
    }

    /// Whether every member but the keeper is picked.
    private var isFullySelected: Bool {
        let keeper = model.keeper(of: group)?.path
        let others = group.members.filter { $0.path != keeper }
        guard !others.isEmpty else { return false }
        return others.allSatisfy { model.selectedPaths.contains($0.path) }
    }

    /// The line under the group's name.
    private var subtitle: String {
        var parts: [String] = []

        if let keeper = model.keeper(of: group) {
            parts.append("keeping \(keeper.name)")
        }

        if !group.hasIdenticalMetadata {
            parts.append("metadata differs")
        }

        if group.members.contains(where: { $0.isHardLink }) {
            parts.append("hard links")
        }

        if !parts.isEmpty {
            parts.append(drivesText)
        }

        return parts.joined(separator: " · ")
    }

    /// The drives the copies are on.
    ///
    /// The names are the drives the app knows; a copy whose drive is not
    /// known is said to be on a drive that is not there.
    ///
    /// The lookup is by a map and not by a search of the list: the row
    /// is drawn again every time the window changes, and a search of
    /// the list of the drives for every copy of every group is a search
    /// that is made a thousand times for nothing.
    private var drivesText: String {
        let byIndex = model.volumeNamesByIndex
        var names: [String] = []
        for member in group.members {
            let name = byIndex[member.volume] ?? "Drive \(member.volume)"
            if !names.contains(name) { names.append(name) }
        }
        return names.joined(separator: " · ")
    }
}
