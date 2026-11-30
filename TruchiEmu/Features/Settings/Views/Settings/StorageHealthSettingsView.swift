import SwiftUI

// MARK: - Storage Health

// Manual storage audit for files TruchiEmu generated for games that are no
// longer in the library. Items can go to the app-owned trash (restorable for
// 30 days) or to the macOS Trash.
struct StorageHealthSettingsView: View {
    @EnvironmentObject private var library: ROMLibrary
    @EnvironmentObject private var coreManager: CoreManager
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var trash = TrashBinService.shared
    @StateObject private var scanner = StorageHealthScanner()

    @State private var selectedIDs: Set<String> = []
    @State private var expandedCategories: Set<OrphanCategory> = []
    @State private var showAppTrashConfirmation = false
    @State private var showSystemTrashConfirmation = false
    @State private var showEmptyLibraryConfirmation = false
    @State private var showTrashBin = false
    @State private var isWorking = false
    @State private var statusMessage: String?

    private var selectedItems: [StorageOrphanItem] {
        scanner.items.filter { selectedIDs.contains($0.id) }
    }

    private var selectedSize: Int64 {
        selectedItems.reduce(0) { $0 + $1.sizeBytes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            Text(loc.localized("storage.description"))
                .font(.caption)
                .foregroundStyle(AppColors.textSecondary(colorScheme))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: AppSpacing.sm) {
                SettingsActionButton(
                    scanner.hasScanned ? loc.localized("storage.rescan") : loc.localized("storage.scan"),
                    systemImage: "magnifyingglass",
                    prominent: true
                ) {
                    requestScan()
                }
                .disabled(scanner.isScanning || library.isScanning || isWorking)

                SettingsActionButton(
                    loc.localized("storage.trashBin"),
                    systemImage: "trash"
                ) {
                    showTrashBin = true
                }

                if !trash.items.isEmpty {
                    Text(String(format: loc.localized("storage.trashBinCount"), trash.items.count))
                        .font(.caption)
                        .foregroundStyle(AppColors.textTertiary(colorScheme))
                }

                if isWorking {
                    ProgressView().controlSize(.small)
                }
            }

            if scanner.isScanning {
                HStack(spacing: AppSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text(loc.localized("storage.scanning"))
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }
                .padding(.vertical, AppSpacing.sm)
            } else if scanner.hasScanned {
                resultsView
            } else {
                Text(loc.localized("storage.hint"))
                    .font(.caption)
                    .foregroundStyle(AppColors.textTertiary(colorScheme))
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(AppColors.textSecondary(colorScheme))
            }
        }
        .task {
            // Load the trash list once so the count is correct before the sheet opens.
            await trash.purgeExpired()
        }
        .sheet(isPresented: $showTrashBin) {
            TrashBinSheet()
        }
        .confirmationDialog(
            loc.localized("storage.confirmEmptyLibraryTitle"),
            isPresented: $showEmptyLibraryConfirmation,
            titleVisibility: .visible
        ) {
            Button(loc.localized("storage.confirmEmptyLibraryAction")) {
                startScan()
            }
            Button(loc.localized("general.cancel"), role: .cancel) {}
        } message: {
            Text(loc.localized("storage.confirmEmptyLibraryMessage"))
        }
        .confirmationDialog(
            loc.localized("storage.confirmAppTrashTitle"),
            isPresented: $showAppTrashConfirmation,
            titleVisibility: .visible
        ) {
            Button(loc.localized("storage.moveToAppTrash"), role: .destructive) {
                moveSelectedToAppTrash()
            }
            Button(loc.localized("general.cancel"), role: .cancel) {}
        } message: {
            Text(loc.localized("storage.confirmAppTrashMessage"))
        }
        .confirmationDialog(
            loc.localized("storage.confirmSystemTrashTitle"),
            isPresented: $showSystemTrashConfirmation,
            titleVisibility: .visible
        ) {
            Button(loc.localized("storage.moveToSystemTrash"), role: .destructive) {
                moveSelectedToSystemTrash()
            }
            Button(loc.localized("general.cancel"), role: .cancel) {}
        } message: {
            Text(loc.localized("storage.confirmSystemTrashMessage"))
        }
    }

    // MARK: - Results

    @ViewBuilder
    private var resultsView: some View {
        if scanner.items.isEmpty {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(AppColors.success(colorScheme))
                Text(loc.localized("storage.noOrphans"))
                    .font(.caption)
                    .foregroundStyle(AppColors.textSecondary(colorScheme))
            }
            .padding(.vertical, AppSpacing.sm)
        } else {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                summaryRow

                ForEach(OrphanCategory.allCases) { category in
                    let items = scanner.items(for: category)
                    if !items.isEmpty {
                        categorySection(category, items: items)
                    }
                }

                if !selectedIDs.isEmpty {
                    selectionBar
                }
            }
            .padding(.top, AppSpacing.xs)
        }
    }

    private var summaryRow: some View {
        HStack(spacing: AppSpacing.md) {
            Text(String(
                format: loc.localized("storage.summary"),
                scanner.items.count,
                scanner.totalSize.formattedByteSize
            ))
            .font(.caption)
            .foregroundStyle(AppColors.textSecondary(colorScheme))

            Spacer()

            Button(loc.localized("storage.selectAll")) {
                selectedIDs = Set(scanner.items.map { $0.id })
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(AppColors.brandAccent)

            Button(loc.localized("storage.deselectAll")) {
                selectedIDs.removeAll()
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(AppColors.textSecondary(colorScheme))
            .disabled(selectedIDs.isEmpty)
        }
    }

    private func categorySection(_ category: OrphanCategory, items: [StorageOrphanItem]) -> some View {
        let isExpanded = expandedCategories.contains(category)
        let categorySize = items.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let allSelected = items.allSatisfy { selectedIDs.contains($0.id) }

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: AppSpacing.sm) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if isExpanded {
                            expandedCategories.remove(category)
                        } else {
                            expandedCategories.insert(category)
                        }
                    }
                } label: {
                    HStack(spacing: AppSpacing.sm) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(AppColors.textTertiary(colorScheme))
                            .frame(width: 10)
                        Image(systemName: category.icon)
                            .font(.caption)
                            .foregroundStyle(AppColors.brandAccent)
                            .frame(width: 16)
                        Text(loc.localized(category.localizationKey))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(AppColors.textPrimary(colorScheme))
                        Text("(\(items.count))")
                            .font(.caption2)
                            .foregroundStyle(AppColors.textTertiary(colorScheme))
                        Text(categorySize.formattedByteSize)
                            .font(.caption2)
                            .foregroundStyle(AppColors.textTertiary(colorScheme))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button(allSelected ? loc.localized("storage.deselectAll") : loc.localized("storage.selectAll")) {
                    if allSelected {
                        for item in items { selectedIDs.remove(item.id) }
                    } else {
                        for item in items { selectedIDs.insert(item.id) }
                    }
                }
                .buttonStyle(.plain)
                .font(.caption2)
                .foregroundStyle(AppColors.textTertiary(colorScheme))
            }
            .padding(.vertical, AppSpacing.sm)

            if isExpanded {
                VStack(spacing: AppSpacing.xs) {
                    ForEach(items) { item in
                        row(for: item)
                    }
                }
                .padding(.bottom, AppSpacing.sm)
            }

            Divider().opacity(0.4)
        }
    }

    private func row(for item: StorageOrphanItem) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Toggle("", isOn: Binding(
                get: { selectedIDs.contains(item.id) },
                set: { isOn in
                    if isOn { selectedIDs.insert(item.id) } else { selectedIDs.remove(item.id) }
                }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(AppColors.textPrimary(colorScheme))
                Text(detailText(for: item))
                    .font(.caption2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(AppColors.textTertiary(colorScheme))
            }

            Spacer(minLength: AppSpacing.sm)

            Text(item.sizeBytes.formattedByteSize)
                .font(.caption2)
                .foregroundStyle(AppColors.textSecondary(colorScheme))

            Button {
                moveToAppTrash([item])
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppColors.textTertiary(colorScheme))
            }
            .buttonStyle(.plain)
            .help(loc.localized("storage.moveToAppTrash"))
            .disabled(isWorking)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func detailText(for item: StorageOrphanItem) -> String {
        var parts: [String] = []
        if !item.subtitle.isEmpty {
            parts.append(item.subtitle)
        }
        parts.append(loc.localized(item.reasonKey))
        if item.fileCount > 1 {
            parts.append(String(format: loc.localized("storage.fileCount"), item.fileCount))
        }
        return parts.joined(separator: " · ")
    }

    private var selectionBar: some View {
        HStack(spacing: AppSpacing.sm) {
            Text(String(
                format: loc.localized("storage.selection"),
                selectedIDs.count,
                selectedSize.formattedByteSize
            ))
            .font(.caption)
            .foregroundStyle(AppColors.textSecondary(colorScheme))

            Spacer()

            SettingsActionButton(
                loc.localized("storage.moveToAppTrash"),
                systemImage: "trash",
                role: .destructive
            ) {
                showAppTrashConfirmation = true
            }
            .disabled(isWorking)

            SettingsActionButton(
                loc.localized("storage.moveToSystemTrash"),
                systemImage: "trash.slash"
            ) {
                showSystemTrashConfirmation = true
            }
            .disabled(isWorking)
        }
        .padding(AppSpacing.sm)
        .background(AppColors.cardBackgroundSubtle(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md))
    }

    // MARK: - Actions

    private func requestScan() {
        guard !scanner.isScanning, !library.isScanning, !isWorking else { return }
        if library.roms.isEmpty {
            showEmptyLibraryConfirmation = true
        } else {
            startScan()
        }
    }

    private func startScan() {
        statusMessage = nil
        selectedIDs = []
        Task {
            await scanner.scan(library: library, coreManager: coreManager)
            expandedCategories = Set(
                OrphanCategory.allCases.filter {
                    let count = scanner.count(for: $0)
                    return count > 0 && count <= 25
                }
            )
        }
    }

    private func moveSelectedToAppTrash() {
        moveToAppTrash(selectedItems)
    }

    private func moveToAppTrash(_ items: [StorageOrphanItem]) {
        guard !items.isEmpty else { return }
        isWorking = true
        statusMessage = nil
        // One batched request list: the service moves everything and reloads
        // its list once, instead of once per file.
        let requests = items.flatMap { item in
            item.urls.map { url in
                TrashRequest(
                    url: url,
                    category: item.category.rawValue,
                    sizeBytes: item.urls.count == 1 ? item.sizeBytes : 0
                )
            }
        }
        let ids = Set(items.map { $0.id })
        Task {
            let movedFiles = await trash.moveToTrash(requests)
            scanner.removeItems(withIDs: ids)
            selectedIDs.subtract(ids)
            statusMessage = String(format: loc.localized("storage.movedToAppTrash"), movedFiles)
            isWorking = false
        }
    }

    private func moveSelectedToSystemTrash() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        isWorking = true
        statusMessage = nil
        let urls = items.flatMap { $0.urls }
        let ids = Set(items.map { $0.id })
        Task {
            let moved = await trash.moveToSystemTrash(urls)
            scanner.removeItems(withIDs: ids)
            selectedIDs.removeAll()
            statusMessage = String(format: loc.localized("storage.movedToSystemTrash"), moved)
            isWorking = false
        }
    }
}

// MARK: - Trash Bin Sheet

struct TrashBinSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var trash = TrashBinService.shared

    @State private var showEmptyConfirmation = false
    @State private var statusMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(loc.localized("storage.trashBinTitle"), systemImage: "trash")
                    .font(.title3)
                    .fontWeight(.semibold)
                Spacer()
                Text(String(format: loc.localized("storage.trashBinCount"), trash.items.count))
                    .font(.caption)
                    .foregroundStyle(AppColors.textSecondary(colorScheme))
                AppIconButton(icon: "xmark.circle.fill", font: .title2) { dismiss() }
            }
            .padding()

            Divider()

            if trash.items.isEmpty {
                VStack(spacing: AppSpacing.lg) {
                    Spacer()
                    Image(systemName: "trash.slash")
                        .font(.system(size: 44))
                        .foregroundStyle(AppColors.textTertiary(colorScheme))
                    Text(loc.localized("storage.trashEmpty"))
                        .font(.headline)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: AppSpacing.xs) {
                        ForEach(trash.items) { item in
                            trashRow(item)
                        }
                    }
                    .padding()
                }
            }

            Divider()

            HStack(spacing: AppSpacing.sm) {
                Text(loc.localized("storage.retention"))
                    .font(.caption2)
                    .foregroundStyle(AppColors.textTertiary(colorScheme))

                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption2)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }

                Spacer()

                SettingsActionButton(
                    loc.localized("storage.emptyTrash"),
                    systemImage: "trash.slash",
                    role: .destructive
                ) {
                    showEmptyConfirmation = true
                }
                .disabled(trash.items.isEmpty)

                SettingsActionButton(loc.localized("storage.close"), systemImage: "xmark") {
                    dismiss()
                }
            }
            .padding()
        }
        .frame(minWidth: 680, minHeight: 480)
        .task {
            await trash.purgeExpired()
        }
        .confirmationDialog(
            loc.localized("storage.emptyTrashConfirmTitle"),
            isPresented: $showEmptyConfirmation,
            titleVisibility: .visible
        ) {
            Button(loc.localized("storage.emptyTrash"), role: .destructive) {
                statusMessage = nil
                Task { await trash.emptyTrash() }
            }
            Button(loc.localized("general.cancel"), role: .cancel) {}
        } message: {
            Text(loc.localized("storage.emptyTrashConfirmMessage"))
        }
    }

    private func trashRow(_ item: TrashedItem) -> some View {
        HStack(spacing: AppSpacing.md) {
            Image(systemName: categoryIcon(item.category))
                .font(.title3)
                .foregroundStyle(AppColors.textTertiary(colorScheme))
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.originalPath)
                    .font(.caption2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(AppColors.textTertiary(colorScheme))
                HStack(spacing: AppSpacing.sm) {
                    Text(item.deletedAt, format: .dateTime.year().month().day())
                    Text(item.sizeBytes.formattedByteSize)
                    Text(String(format: loc.localized("storage.daysLeft"), item.daysRemaining))
                }
                .font(.caption2)
                .foregroundStyle(AppColors.textTertiary(colorScheme))
            }

            Spacer(minLength: AppSpacing.sm)

            SettingsActionButton(loc.localized("storage.restore"), systemImage: "arrow.uturn.backward") {
                restore(item)
            }

            SettingsActionButton(loc.localized("storage.deleteForever"), systemImage: "trash", role: .destructive) {
                Task { await trash.deletePermanently(item) }
            }
        }
        .padding(AppSpacing.md)
        .background(AppColors.cardBackgroundSubtle(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md))
    }

    private func restore(_ item: TrashedItem) {
        Task {
            if await trash.restore(item) {
                statusMessage = String(format: loc.localized("storage.restored"), item.displayName)
            } else {
                statusMessage = String(format: loc.localized("storage.restoreFailed"), item.displayName)
            }
        }
    }

    private func categoryIcon(_ rawValue: String) -> String {
        OrphanCategory(rawValue: rawValue)?.icon ?? "doc"
    }
}
