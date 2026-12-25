import SwiftUI

/// Genre filter picker with drill-down navigation.
///
/// The root shows genres at the user's chosen resolution level (`.minimal`,
/// `.detailed`, `.raw` or `.custom`).  Clicking a genre that has children
/// drills down one level (Tier 1 → Tier 2 → Tier 3 raw).  At every level the
/// current genre itself is selectable — selecting it encompasses every
/// descendant beneath it.
struct GenrePickerView: View {
    @Binding var selectedGenres: Set<String>
    /// Genres shown at the root level (current resolution).
    let allGenres: [String]
    /// ROMs used to compute children and per-genre counts.
    let roms: [ROM]
    /// Current grouping — passed as a value so the picker does not re-evaluate
    /// when `GenreManager` publishes unrelated changes.
    let genreGrouping: GenreGrouping
    let onChange: () -> Void
    var onClose: (() -> Void)? = nil

    @State private var searchText: String = ""
    /// Drill-down navigation stack.  Empty = root level.
    @State private var navigationPath: [GenreStep] = []
    /// Cached items — recomputed only when search or navigation changes,
    /// not on every scroll-induced body evaluation.
    @State private var cachedItems: [GenreItem] = []

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var loc = LocalizationManager.shared

    private static let columns: [GridItem] = [
        GridItem(.flexible(), spacing: 6, alignment: .leading),
        GridItem(.flexible(), spacing: 6, alignment: .leading)
    ]

    // MARK: - Current level

    /// The genre level shown at the current point in the navigation stack.
    private var currentLevel: GenreLevel {
        if let last = navigationPath.last {
            switch last.level {
            case .tier1: return .tier2
            case .tier2: return .tier3
            case .tier3: return .tier3
            }
        }
        return genreGrouping.genreLevel
    }

    /// True when drill-down is possible at all (not `.custom`/`.raw` root,
    /// and not already at Tier 3).
    private var canDrillDown: Bool {
        if genreGrouping == .custom || genreGrouping == .raw {
            return false
        }
        if navigationPath.isEmpty {
            return currentLevel == .tier1 || currentLevel == .tier2
        }
        guard let parent = navigationPath.last else { return false }
        return parent.level == .tier1 || parent.level == .tier2
    }

    // MARK: - Items

    struct GenreItem: Identifiable, Hashable {
        var id: String { name }
        let name: String
        let level: GenreLevel
        let count: Int
        /// When true this item represents the parent genre itself
        /// (selecting it encompasses every descendant).
        let isSelectAll: Bool
    }

    struct GenreStep: Hashable {
        let name: String
        let level: GenreLevel
    }

    /// Items to render at the current level.
    private func computeItems() -> [GenreItem] {
        let gm = GenreManager.shared

        // Determine child names and current level.
        var childNames: [String]
        var level: GenreLevel
        if navigationPath.isEmpty {
            childNames = allGenres
            level = currentLevel
        } else if let parent = navigationPath.last {
            switch parent.level {
            case .tier1:
                childNames = gm.tier2Subgenres(for: parent.name, from: roms)
                level = .tier2
            case .tier2:
                childNames = gm.tier3RawGenres(for: parent.name, from: roms)
                level = .tier3
            case .tier3:
                childNames = []
                level = .tier3
            }
        } else {
            childNames = []
            level = currentLevel
        }

        // One pass through roms to count every name at this level.
        let candidates = navigationPath.last.map { [$0.name] + childNames } ?? childNames
        let countMap = gm.counts(for: candidates, at: level, from: roms)

        let search = searchText.lowercased()
        var result: [GenreItem] = []

        // Select-all item for the parent we drilled into.
        if let parent = navigationPath.last {
            result.append(GenreItem(
                name: parent.name, level: parent.level,
                count: countMap[parent.name] ?? 0, isSelectAll: true
            ))
        }

        for name in childNames where search.isEmpty || name.localizedCaseInsensitiveContains(search) {
            result.append(GenreItem(
                name: name, level: level, count: countMap[name] ?? 0, isSelectAll: false
            ))
        }

        return result
    }

    /// Whether a genre item can be drilled into further.
    private func isDrillable(_ item: GenreItem) -> Bool {
        guard canDrillDown else { return false }
        if item.isSelectAll { return false }
        return item.level == .tier1 || item.level == .tier2
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider()
            genresScroll
            Divider()
            footer
        }
        .frame(minWidth: 360, idealWidth: 360, maxWidth: 360, minHeight: 360)
        .onChange(of: searchText) { _, _ in
            cachedItems = computeItems()
        }
        .onChange(of: navigationPath) { _, _ in
            cachedItems = computeItems()
        }
        .onAppear {
            cachedItems = computeItems()
        }
    }

    // MARK: - Search

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundColor(AppColors.textSecondary(colorScheme))
            TextField(loc.localized("genre.searchPlaceholder"), text: $searchText)
                .textFieldStyle(.plain)
                .font(.caption)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(AppColors.cardBackgroundSubtle(colorScheme))
    }

    // MARK: - Genre grid

    private var genresScroll: some View {
        ScrollView {
            if cachedItems.isEmpty {
                VStack(spacing: AppSpacing.md) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(AppColors.textTertiary(colorScheme))
                    Text(loc.localized("genre.noResults"))
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, AppSpacing.xl2)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    // Back button when drilled down.
                    if let parent = navigationPath.last {
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                navigationPath.removeLast()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                    .font(.caption2)
                                    .foregroundStyle(AppColors.textSecondary(colorScheme))
                                Text(loc.localized("genre.backTo", parent.name))
                                    .font(.body)
                                    .foregroundStyle(AppColors.textPrimary(colorScheme))
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }

                    LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 6) {
                        ForEach(cachedItems) { item in
                            GenrePill(
                                genre: item.name,
                                isActive: selectedGenres.contains(item.name),
                                count: item.count,
                                drillable: isDrillable(item),
                                isSelectAll: item.isSelectAll,
                                onToggle: { toggle(item.name) },
                                onDrill: { drillInto(item.name, level: item.level) }
                            )
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Text(loc.localized("genre.selectedCount", selectedGenres.count))
                .font(.caption)
                .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
            Spacer()
            Button(loc.localized("app.clearAll")) {
                guard !selectedGenres.isEmpty else { return }
                selectedGenres.removeAll()
                onChange()
            }
            .font(.caption)
            .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
            .disabled(selectedGenres.isEmpty)

            Button(loc.localized("app.done")) {
                if let onClose { onClose() } else { dismiss() }
            }
            .font(.caption)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - Actions

    private func toggle(_ genre: String) {
        if selectedGenres.contains(genre) {
            selectedGenres.remove(genre)
        } else {
            selectedGenres.insert(genre)
        }
        onChange()
    }

    private func drillInto(_ name: String, level: GenreLevel) {
        withAnimation(.easeInOut(duration: 0.15)) {
            navigationPath.append(GenreStep(name: name, level: level))
        }
    }
}

// MARK: - Genre pill

/// A single genre pill in the filter grid.  No animations, no hover state —
/// just a button, so scrolling stays smooth even with hundreds of pills.
private struct GenrePill: View {
    let genre: String
    let isActive: Bool
    let count: Int
    let drillable: Bool
    let isSelectAll: Bool
    let onToggle: () -> Void
    let onDrill: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            if drillable {
                onDrill()
            } else {
                onToggle()
            }
        } label: {
            HStack(spacing: 4) {
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                }
                Text(genre)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: isActive ? 4 : 0)
                Text("\(count)")
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundColor(isActive ? AppColors.textOnAccent(colorScheme) : AppColors.textSecondaryNeutral(colorScheme))
                if drillable {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(AppColors.textTertiary(colorScheme))
                }
            }
            .foregroundColor(isActive ? AppColors.textOnAccent(colorScheme) : AppColors.textPrimary(colorScheme))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Capsule()
                    .fill(isActive ? AppColors.brandAccent : AppColors.cardBackgroundSubtle(colorScheme))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isActive || count > 0 ? 1.0 : 0.5)
    }
}
