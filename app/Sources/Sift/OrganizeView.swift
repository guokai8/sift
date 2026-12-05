import SwiftUI

/// The organize mode.
///
/// The duplicates are shown in buckets: the groups whose copies are in
/// the same folder, or that share the same name, or that are the same
/// kind of file, or that are the same size. The buckets come first,
/// because the user works through them one at a time, and the groups
/// of a bucket come when the bucket is opened.
///
/// The point of the mode is that the user does not have to pick files
/// one by one out of a list of six thousand groups. A bucket is picked
/// with one click, and the keeper of every group is left alone.
struct OrganizeView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The search text.
    @State private var searchText = ""

    var body: some View {
        VStack(spacing: 0) {
            bar

            Divider()

            if model.bucketPage.buckets.isEmpty {
                EmptyResultsView()
            } else {
                bucketList
            }
        }
        .onAppear {
            if model.bucketPage.buckets.isEmpty {
                Task { await model.reloadBuckets() }
            }
        }
        .onChange(of: searchText) { new in
            Task { await model.scheduleFilter(new) }
        }
        .onChange(of: model.resultKinds) { _ in
            Task { await model.reloadBuckets() }
        }
    }

    /// The bar above the buckets.
    private var bar: some View {
        VStack(spacing: 8) {
            FilterBar(showsSeparator: false) {
                SearchField(text: $searchText, placeholder: String(localized: "Filter by name"))
                    .frame(maxWidth: 260)
                    .onSubmit { Task { await applyFilter() } }

                // The kinds of file the results are filtered by.
                KindFilterMenu()

                if model.selectedCount > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: Design.bodySize))
                            .accessibilityHidden(true)
                        Text("\(model.selectedCount) picked")
                            .font(.system(size: Design.bodySize))
                            .monospacedDigit()
                        Text("· \(model.selectedSizeText)")
                            .font(.system(size: Design.bodySize))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Color.accentColor)
                }
            }

            // The way the buckets are made, and what can be done with
            // them.
            HStack(spacing: 10) {
                Picker("", selection: $model.bucketBy) {
                    ForEach(BucketBy.allCases) { by in
                        Text(by.title).tag(by)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
                .onChange(of: model.bucketBy) { _ in
                    Task {
                        model.closeBucket()
                        await model.reloadBuckets()
                    }
                }

                // The order the buckets are in.
                Menu {
                    ForEach(BucketSort.allCases) { sort in
                        Button {
                            Task { await model.setBucketSort(sort) }
                        } label: {
                            Label(sort.title, systemImage: "arrow.up.arrow.down")
                        }
                    }

                    Divider()

                    Button {
                        let descending = !model.preferences.bucketSortDescending
                        Task { await model.setBucketSortDescending(descending) }
                    } label: {
                        Label(
                            model.preferences.bucketSortDescending ? "Least First" : "Most First",
                            systemImage: model.preferences.bucketSortDescending
                                ? "arrow.up" : "arrow.down"
                        )
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .help("Order the buckets")
                .fixedSize()

                Spacer()

                Button {
                    Task { await model.selectAllBuckets() }
                } label: {
                    Label("Select All", systemImage: "checkmark.circle")
                }
                .help("Pick every duplicate, keeping one copy of each group")

                Button {
                    model.deselectAll()
                } label: {
                    Label("Deselect", systemImage: "xmark.circle")
                }
                .disabled(model.selectedCount == 0)
            }
            .padding(.horizontal, Design.barPadding)
            .padding(.bottom, Design.barPaddingVertical)
        }
        .background(.bar)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Design.separator)
                .frame(height: Design.hairline)
        }
    }

    /// The buckets.
    private var bucketList: some View {
        List(selection: $model.openBucketKey) {
            Section {
                ForEach(model.bucketPage.buckets) { bucket in
                    BucketRow(bucket: bucket)
                        .tag(bucket.key)
                        .contextMenu {
                            Button("Open") {
                                Task { await model.openBucket(bucket) }
                            }
                            Button("Select This Bucket") {
                                Task { await select(bucket) }
                            }
                            Button("Deselect This Bucket") {
                                Task { await deselect(bucket) }
                            }
                            Divider()
                            Button("Open Folder") { openFolder(bucket) }
                                .disabled(bucket.key.hasPrefix("/") == false)
                        }
                }
            } header: {
                HStack(spacing: 14) {
                    StatValue(value: "\(model.bucketPage.totalBuckets)", label: String(localized: "buckets"))
                    StatValue(value: "\(model.bucketPage.totalFiles)", label: String(localized: "files"))
                    StatValue(
                        value: model.bucketPage.totalDuplicateDataText,
                        label: String(localized: "can be freed"),
                        isHighlighted: true
                    )
                    Spacer(minLength: 0)
                }
            }

            if let key = model.openBucketKey,
               let bucket = model.bucketPage.buckets.first(where: { $0.key == key }) {
                Section {
                    ForEach(model.bucketGroups) { group in
                        OrganizeGroupRow(group: group)
                    }

                    // The last row of the list reads more of the bucket.
                    //
                    // A bucket can hold tens of thousands of groups, and
                    // reading them all at once costs a read of the whole
                    // result set and a list that is drawn row by row for
                    // a long time. The list grows as the user reaches
                    // the end of it.
                    if model.bucketHasMore {
                        HStack {
                            Spacer()
                            Button("Load More") {
                                Task { await model.loadMoreBucketGroups() }
                            }
                                .help("Show the next groups of this bucket")
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }
                } header: {
                    HStack {
                        Text("In \(bucket.label)")
                        Spacer()
                        Button("Select All in Bucket") { model.selectOpenBucket() }
                            .buttonStyle(.plain)
                            .font(.system(size: Design.smallSize))
                    }
                }
            }
        }
        .listStyle(.inset)
        .accessibilityLabel("Duplicate buckets")
    }

    /// Applies the filter to the results.
    func applyFilter() async {
        await model.applyFilter(searchText)
    }

    /// Picks every file of a bucket, except the keepers.
    ///
    /// The bucket is picked without being opened, so that the list is
    /// not disturbed by a pick.
    private func select(_ bucket: GroupBucket) async {
        await model.selectBucket(bucket)
    }

    /// Unpicks every file of a bucket.
    private func deselect(_ bucket: GroupBucket) async {
        await model.deselectBucket(bucket)
    }

    /// Opens the folder of a bucket in Finder.
    private func openFolder(_ bucket: GroupBucket) {
        guard bucket.key.hasPrefix("/") else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: bucket.key))
    }
}

/// A bucket in the list.
///
/// The row says what the bucket is, how many duplicates it holds and
/// how much space it takes. The whole row is a button that opens the
/// bucket.
struct BucketRow: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The bucket this row shows.
    var bucket: GroupBucket

    /// The symbol that stands for the way the buckets are made.
    private var symbol: String {
        model.bucketBy.symbol
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: Design.bodySize + 2))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(bucket.label)
                    .font(.system(size: Design.bodySize + 1, weight: .medium))
                    .lineLimit(1)

                Text("\(bucket.groupCount) groups · \(bucket.files) files")
                    .font(.system(size: Design.bodySize))
                    .foregroundStyle(Design.muted)
                    .lineLimit(1)

                if model.bucketBy == .folder {
                    Text(bucket.detailPath)
                        .font(.system(size: Design.smallSize))
                        .foregroundStyle(Design.faint)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            Spacer(minLength: 8)

            // The size that can be freed is lined up in a column of its
            // own width, so that the buckets can be compared.
            VStack(alignment: .trailing, spacing: 1) {
                Text(bucket.duplicateDataText)
                    .font(.system(size: Design.bodySize + 1, weight: .medium))
                    .monospacedDigit()
                    .frame(width: Design.sizeColumn, alignment: .trailing)

                Text("free")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(Design.muted)
                    .frame(width: Design.sizeColumn, alignment: .trailing)
            }

            Button {
                Task { await model.openBucket(bucket) }
            } label: {
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Show the duplicates in this bucket")
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await model.openBucket(bucket) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(bucket.label)
        .accessibilityValue("\(bucket.groupCount) groups, \(bucket.files) files, \(bucket.duplicateDataText) can be freed")
    }
}

/// A duplicate group inside an open bucket.
///
/// The row is the same as the row of the list, with the addition of
/// the box that picks the group.
struct OrganizeGroupRow: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The group this row shows.
    var group: DuplicateGroup

    var body: some View {
        HStack(spacing: 10) {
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

            VStack(alignment: .leading, spacing: 2) {
                Text(group.displayName)
                    .font(.system(size: Design.bodySize + 1, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(subtitle)
                    .font(.system(size: Design.bodySize))
                    .foregroundStyle(Design.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(group.members.map(\.directory).joined(separator: " · "))
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(Design.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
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
            Button("Pick This Group") { model.selectGroup(group) }
            Button("Unpick This Group") { model.deselectGroup(group) }
            Divider()
            Button("Keep This One") {
                if let keeper = model.keeper(of: group) {
                    Task { await model.setKeeper(keeper, in: group) }
                }
            }
            .disabled(model.keeper(of: group) == nil)
        }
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
        var parts: [String] = ["\(group.copyCount) copies"]

        if let keeper = model.keeper(of: group) {
            parts.append("keeping \(keeper.name)")
        }

        if !group.hasIdenticalMetadata {
            parts.append("metadata differs")
        }

        return parts.joined(separator: " · ")
    }
}
