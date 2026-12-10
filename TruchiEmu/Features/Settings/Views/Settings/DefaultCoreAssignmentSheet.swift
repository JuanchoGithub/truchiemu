import SwiftUI

/// Sheet that makes one installed core the default core of one or more systems.
/// The list holds only the systems that the core supports. The user can select
/// one system, some systems, or all systems.
struct DefaultCoreAssignmentSheet: View {
    let core: LibretroCore

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var coreManager: CoreManager
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var prefs = SystemPreferences.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedSystemIDs: Set<String> = []
    @State private var didInitialize = false

    private struct SystemChoice: Identifiable {
        let id: String
        let name: String
        let internalIDs: [String]
        let isFactoryDefault: Bool
        let otherCoreName: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppColors.divider(colorScheme))
            systemList
            Divider().overlay(AppColors.divider(colorScheme))
            footer
        }
        .frame(width: 460, height: 540)
        .background(AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
        .onAppear(perform: initializeSelection)
        .gamepadDismissable { dismiss() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: AppSpacing.md) {
            Image(systemName: "cpu")
                .foregroundColor(AppColors.brandAccent)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                Text(loc.localized("core.default.title"))
                    .font(.headline)
                    .foregroundColor(AppColors.textPrimary(colorScheme))
                Text(verbatim: core.displayName)
                    .font(.subheadline)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                Text(loc.localized("core.default.subtitle"))
                    .font(.caption)
                    .foregroundColor(AppColors.textTertiary(colorScheme))
            }

            Spacer()
        }
        .padding(AppSpacing.xl)
    }

    // MARK: - System list

    private var systemList: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(choices) { choice in
                    systemRow(choice)
                }

                if choices.contains(where: { $0.isFactoryDefault }) {
                    Text(loc.localized("core.default.factoryNote"))
                        .font(.caption2)
                        .foregroundColor(AppColors.textTertiary(colorScheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, AppSpacing.md)
                }
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
        }
        .frame(maxHeight: .infinity)
    }

    private func systemRow(_ choice: SystemChoice) -> some View {
        let selected = selectedSystemIDs.contains(choice.id)
        return Button {
            toggle(choice)
        } label: {
            HStack(spacing: AppSpacing.md) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .foregroundColor(selected ? AppColors.brandAccent : AppColors.textTertiary(colorScheme))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: AppSpacing.xs) {
                        Text(verbatim: choice.name)
                            .font(AppTypography.callout)
                            .foregroundColor(AppColors.textPrimary(colorScheme))

                        if choice.isFactoryDefault {
                            Text(loc.localized("core.default.factoryBadge"))
                                .font(.caption2)
                                .padding(.horizontal, AppSpacing.xs)
                                .padding(.vertical, 1)
                                .background(AppColors.cardBackground(colorScheme))
                                .cornerRadius(AppRadius.xs)
                                .foregroundColor(AppColors.textSecondary(colorScheme))
                        }
                    }

                    if !selected, let other = choice.otherCoreName {
                        Text(verbatim: loc.localized("core.default.currentOther").replacingOccurrences(of: "{0}", with: other))
                            .font(.caption2)
                            .foregroundColor(AppColors.textTertiary(colorScheme))
                    }
                }

                Spacer()
            }
            .padding(.vertical, AppSpacing.sm)
            .padding(.horizontal, AppSpacing.sm)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.sm)
                    .fill(selected ? AppColors.accentBackground(colorScheme) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: AppSpacing.md) {
            Button(loc.localized("core.default.selectAll")) {
                selectedSystemIDs = Set(choices.map(\.id))
            }
            .buttonStyle(.link)

            Button(loc.localized("core.default.clearAll")) {
                selectedSystemIDs = []
            }
            .buttonStyle(.link)

            Spacer()

            Button(loc.localized("core.cancel")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button(loc.localized("core.default.apply")) {
                apply()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        }
        .padding(AppSpacing.md)
    }

    // MARK: - Data

    private var choices: [SystemChoice] {
        let supported = Set(CoreManager.supportedSystems(for: core.id))
        var result: [SystemChoice] = []
        var covered = Set<String>()

        for system in SystemDatabase.systemsForDisplay {
            let internalIDs = SystemDatabase.allInternalIDs(forDisplayID: system.id)
                .filter { supported.contains($0) }
            guard !internalIDs.isEmpty else { continue }
            covered.formUnion(internalIDs)
            result.append(choice(displayID: system.id, name: system.name, internalIDs: internalIDs))
        }

        // The display list hides the second half of a merged system (for
        // example GBC). Add any system that no display row covers.
        for internalID in supported.subtracting(covered) {
            guard let system = SystemDatabase.system(forID: internalID) else { continue }
            result.append(choice(displayID: internalID, name: system.name, internalIDs: [internalID]))
        }

        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func choice(displayID: String, name: String, internalIDs: [String]) -> SystemChoice {
        let isFactoryDefault = internalIDs.contains {
            SystemDatabase.system(forID: $0)?.defaultCoreID == core.id
        }

        var otherCoreName: String? = nil
        for internalID in internalIDs {
            guard let effective = prefs.effectiveCoreID(for: internalID), effective != core.id else { continue }
            otherCoreName = coreName(for: effective)
            break
        }

        return SystemChoice(
            id: displayID,
            name: name,
            internalIDs: internalIDs,
            isFactoryDefault: isFactoryDefault,
            otherCoreName: otherCoreName
        )
    }

    private func coreName(for coreID: String) -> String {
        coreManager.installedCores.first { $0.id == coreID }?.displayName ?? coreID
    }

    private func isSelected(_ choice: SystemChoice) -> Bool {
        choice.internalIDs.contains { prefs.effectiveCoreID(for: $0) == core.id }
    }

    private func initializeSelection() {
        guard !didInitialize else { return }
        didInitialize = true
        selectedSystemIDs = Set(choices.filter(isSelected).map(\.id))
    }

    private func toggle(_ choice: SystemChoice) {
        if selectedSystemIDs.contains(choice.id) {
            selectedSystemIDs.remove(choice.id)
        } else {
            selectedSystemIDs.insert(choice.id)
        }
    }

    // MARK: - Apply

    private func apply() {
        for choice in choices {
            let selected = selectedSystemIDs.contains(choice.id)
            for internalID in choice.internalIDs {
                let factoryCoreID = SystemDatabase.system(forID: internalID)?.defaultCoreID

                if selected {
                    if prefs.effectiveCoreID(for: internalID) != core.id {
                        prefs.setPreferredCoreID(core.id, for: internalID)
                    }
                } else if prefs.effectiveCoreID(for: internalID) == core.id {
                    // The user turned this system off. A cleared preference
                    // cannot override the factory default, so pick another
                    // installed core in that case.
                    if factoryCoreID == core.id {
                        if let other = fallbackCoreID(for: internalID) {
                            prefs.setPreferredCoreID(other, for: internalID)
                        }
                    } else {
                        prefs.setPreferredCoreID(nil, for: internalID)
                    }
                }
            }
        }
        dismiss()
    }

    private func fallbackCoreID(for systemID: String) -> String? {
        let compatible = SystemDatabase.compatibleIDs(for: systemID)
        return coreManager.installedCores
            .filter {
                $0.id != core.id
                    && $0.isInstalled
                    && !Set($0.systemIDs).isDisjoint(with: compatible)
            }
            .min { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }?
            .id
    }
}
