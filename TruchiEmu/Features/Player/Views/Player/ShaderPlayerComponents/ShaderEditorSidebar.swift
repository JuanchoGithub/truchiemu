import SwiftUI

/// 2-step live shader editor docked as a sidebar inside a running game window.
/// Step 1 shows the shader list; picking a shader auto-advances to Step 2 which
/// shows its parameters. `Apply` persists but keeps the panel open so the user
/// can keep tweaking while watching the game. Dismiss behaves exactly like the
/// standalone picker: if there are unsaved changes a confirmation is shown.
struct ShaderEditorSidebar: View {
    @ObservedObject var settings: ShaderWindowSettings
    @ObservedObject var windowController: StandaloneGameWindowController

    /// Applies + persists the selected shader/uniforms without closing.
    var onApply: (String, [String: Float]) -> Void
    /// Ends the live-edit session (discard). Called after confirmation when unsaved.
    var onDiscard: () -> Void
    /// Applies + persists, then ends the session.
    var onApplyAndClose: (() -> Void)

    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme

    @ObservedObject private var slangDiscovery = SlangPresetDiscoveryService.shared
    @ObservedObject private var slangService = SlangCompilerService.shared

    enum Step {
        case pick
        case adjust
    }

    @State private var step: Step = .pick
    @State private var selectedCategory: CategoryFilter = .all
    @State private var searchText = ""
    @State private var expandedSlangGroups: Set<String> = ["curated"]
    @State private var savedPresets: [SavedShaderPreset] = []
    @State private var reflectedSlangParams: [ShaderUniform] = []
    @State private var isReflectingParameters: Bool = false
    @State private var compileErrorMessage: String?
    @State private var showSaveDialog = false
    @State private var savePresetName = ""

    @StateObject private var navContext = GamepadCustomNavContext(priority: 101)
    @StateObject private var saveDialogContext = GamepadCustomNavContext(priority: 110)
    @State private var focusedKey: String?

    private enum FocusKey {
        static let reset = "reset"
        static let parameters = "parameters"
        static let clearSearch = "clearSearch"
        static let adjustBack = "adjustBack"
        static let adjustClose = "adjustClose"
        static let statusCancel = "statusCancel"
        static let statusApply = "statusApply"

        static func category(_ token: String) -> String { "cat:\(token)" }
        static func group(_ name: String) -> String { "group:\(name)" }
        static func builtin(_ id: String) -> String { "builtin:\(id)" }
        static func saved(_ id: UUID) -> String { "saved:\(id.uuidString)" }
        static func slang(_ path: String) -> String { "slang:\(path)" }
        static func uniform(_ name: String) -> String { "uniform:\(name)" }

        static func categoryToken(for filter: CategoryFilter) -> String {
            switch filter {
            case .all: return "all"
            case .builtin(let type): return "builtin-\(type.rawValue)"
            case .saved: return "saved"
            case .slang: return "slang"
            }
        }
    }

    enum CategoryFilter: Hashable {
        case all
        case builtin(ShaderType)
        case saved
        case slang
    }

    private var hasSelectedUniforms: Bool {
        if let preset = ShaderPreset.preset(id: settings.shaderPresetID), !preset.globalUniforms.isEmpty { return true }
        if isSlangPresetSelected { return !(slangService.activePreset?.parameters ?? reflectedSlangParams).isEmpty }
        if let saved = savedPresets.first(where: { $0.id.uuidString == settings.shaderPresetID }), !saved.uniformValues.isEmpty { return true }
        return !settings.uniformValues.isEmpty
    }

    private var uniformsDifferFromDefaults: Bool {
        guard !settings.shaderPresetID.isEmpty else { return false }
        // Built-in preset
        if let preset = ShaderPreset.preset(id: settings.shaderPresetID) {
            // Only this preset's own parameters count; the live session also
            // carries unrelated legacy keys, which must not read as edits.
            return preset.globalUniforms.contains { uniform in
                let current = settings.uniformValues[uniform.name] ?? uniform.defaultValue
                return current != uniform.defaultValue
            }
        }
        // Saved preset – defaults are base preset defaults overridden by saved values
        if let saved = savedPresets.first(where: { $0.id.uuidString == settings.shaderPresetID }) {
            if let base = ShaderPreset.preset(id: saved.basePresetID) {
                var defaults: [String: Float] = [:]
                for u in base.globalUniforms { defaults[u.name] = u.defaultValue }
                for (k, v) in saved.uniformValues { defaults[k] = v }
                return settings.uniformValues != defaults
            }
            return !settings.uniformValues.isEmpty
        }
        // Slang preset
        if isSlangPresetSelected {
            let defaults = slangService.activePreset?.parameterDefaults ?? reflectedSlangParams.reduce(into: [:]) { $0[$1.name] = $1.defaultValue }
            return settings.uniformValues != defaults
        }
        return false
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack {
                    if step == .pick {
                        pickerView
                            .transition(.asymmetric(insertion: .identity, removal: .move(edge: .leading).combined(with: .opacity)))
                    }
                    if step == .adjust {
                        adjustView
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .frame(width: 320)
                .frame(maxHeight: .infinity)

                Divider()
                statusBar
            }
        }
        .background(AppColors.sidebarBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
        .onAppear {
            savedPresets = ShaderPresetStorageService.shared.savedPresets
            backfillSelectedReflection()
            configureNavContext()
        }
        .onReceive(ShaderPresetStorageService.shared.$savedPresets) { presets in
            savedPresets = presets
        }
        .onReceive(navContext.$focusIndex) { index in
            let items = focusItems
            focusedKey = items.indices.contains(index) ? items[index] : nil
        }
        .onChange(of: focusItems) { _, items in
            if items.isEmpty {
                focusedKey = nil
            } else if navContext.focusIndex >= items.count {
                navContext.focusIndex = items.count - 1
                focusedKey = items[items.count - 1]
            } else if focusedKey == nil || !items.contains(focusedKey ?? "") {
                focusedKey = items[min(navContext.focusIndex, items.count - 1)]
            }
        }
        .gamepadNavContext(navContext)
        .sheet(isPresented: $showSaveDialog) {
            VStack(spacing: 16) {
                Text(loc.localized("shader.saveShaderPreset"))
                    .font(.headline)
                TextField(loc.localized("shader.presetName"), text: $savePresetName)
                    .textFieldStyle(.plain)
                    .padding(8)
                    .background(AppColors.cardBackgroundSubtle(colorScheme))
                    .cornerRadius(6)
                    .frame(width: 240)
                HStack(spacing: 12) {
                    Button(loc.localized("shader.cancel")) { showSaveDialog = false }
                        .overlay {
                            if saveDialogContext.focusIndex == 0 {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(AppColors.brandAccent, lineWidth: 2)
                                    .padding(-3)
                            }
                        }
                    Button(loc.localized("shader.save")) {
                        savePreset()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppColors.brandAccentSecondary)
                    .disabled(savePresetName.trimmingCharacters(in: .whitespaces).isEmpty)
                    .overlay {
                        if saveDialogContext.focusIndex == 1 {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(-3)
                        }
                    }
                }
            }
            .padding(24)
            .frame(width: 300)
            .background {
                AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled)
                    .ignoresSafeArea()
            }
            .gamepadNavContext(saveDialogContext)
        }
    }

    // MARK: - Status bar (always present at the bottom)

    private var shaderName: String {
        ShaderManager.displayName(for: settings.shaderPresetID)
    }

    private var statusBar: some View {
        let shaderChanged = settings.shaderPresetID != settings.originalPresetID
        let paramsChanged = uniformsDifferFromDefaults
        let hasChanges = shaderChanged || paramsChanged
        let leftTitle = hasChanges ? loc.localized("shader.cancel") : loc.localized("app.close")
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Shader")
                    .font(.caption2)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                Text(shaderName)
                    .font(.caption.bold())
                    .lineLimit(1)
            }

            Spacer()

            Button(leftTitle) {
                requestDismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .overlay {
                if isFocused(FocusKey.statusCancel) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-3)
                }
            }

            Button {
                performStatusApply()
            } label: {
                Label(
                    paramsChanged ? loc.localized("shader.saveAs") :
                    shaderChanged ? loc.localized("shader.apply") :
                    loc.localized("shader.applyAndSave"),
                    systemImage: paramsChanged ? "square.and.arrow.up" :
                                 shaderChanged ? "checkmark" : "checkmark"
                )
                .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(AppColors.brandAccentSecondary)
            .disabled(!hasChanges)
            .overlay {
                if isFocused(FocusKey.statusApply) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-3)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppColors.cardBackgroundSubtle(colorScheme))
    }

    private func applyAndSave() {
        onApply(settings.shaderPresetID, settings.uniformValues)
        settings.markApplied()
    }

    private func performStatusApply() {
        let shaderChanged = settings.shaderPresetID != settings.originalPresetID
        let paramsChanged = uniformsDifferFromDefaults
        if paramsChanged {
            savePresetName = "\(shaderName) Custom"
            presentSaveDialog()
        } else if shaderChanged {
            onApply(settings.shaderPresetID, settings.uniformValues)
            settings.markApplied()
        } else {
            applyAndSave()
        }
    }

    private func savePreset() {
        let name = savePresetName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let saved = SavedShaderPreset(
            name: name,
            basePresetID: settings.shaderPresetID,
            uniformValues: settings.uniformValues
        )
        ShaderPresetStorageService.shared.save(preset: saved)
        savedPresets = ShaderPresetStorageService.shared.savedPresets
        settings.shaderPresetID = saved.id.uuidString
        settings.markApplied()
        savePresetName = ""
        showSaveDialog = false
    }

    private func presentSaveDialog() {
        saveDialogContext.focusIndex = 1
        saveDialogContext.onDismiss = { showSaveDialog = false }
        saveDialogContext.onAction = { action, index in
            switch action {
            case .navigateLeft, .navigateRight:
                saveDialogContext.focusIndex = index == 0 ? 1 : 0
                return true
            case .select:
                if index == 0 {
                    showSaveDialog = false
                } else {
                    savePreset()
                }
                return true
            default:
                return false
            }
        }
        showSaveDialog = true
    }

    // MARK: - Step 2: Adjust parameters

    private var adjustView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: {
                    returnToPicker()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.backward")
                            .font(.caption.weight(.bold))
                        Text(loc.localized("shader.shaders"))
                            .font(.caption.weight(.semibold))
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
                .overlay {
                    if isFocused(FocusKey.adjustBack) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-3)
                    }
                }

                Spacer()

                Button(action: requestDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.plain)
                .overlay {
                    if isFocused(FocusKey.adjustClose) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-3)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            let name = ShaderManager.displayName(for: settings.shaderPresetID)
            Text(name)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 4)

            Divider()

            if let compileErrorMessage {
                Text(verbatim: compileErrorMessage)
                    .font(.caption)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }

            if hasSelectedUniforms && settings.shaderPresetID.isEmpty == false {
                ScrollView {
                    ShaderParameterSliders(
                        uniforms: activeUniforms,
                        uniformValues: $settings.uniformValues,
                        onUpdate: { name, value in
                            applyUniformLive(name, value)
                        },
                        focusedUniform: focusedUniformName
                    )
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }
            } else if isSlangPresetSelected && isReflectingParameters {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(loc.localized("shader.parameters.loading"))
                        .font(.caption)
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
                Text("No adjustable parameters for this shader.")
                    .font(.caption)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Step 1: Pick shader

    private var pickerView: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(loc.localized("shader.currentShader"))
                            .font(.caption2)
                            .foregroundColor(AppColors.textSecondary(colorScheme))
                        Text(shaderName)
                            .font(.caption.bold())
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        performReset()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.plain)
                    .controlSize(.small)
                    .help(loc.localized("shader.reset"))
                    .disabled(settings.shaderPresetID.isEmpty || settings.shaderPresetID == ShaderPreset.defaultPreset.id)
                    .overlay {
                        if isFocused(FocusKey.reset) {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(-3)
                        }
                    }
                }

                Button(action: advanceToAdjust) {
                    Label(loc.localized("shader.parameterConfiguration"), systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(AppColors.brandAccentSecondary)
                .disabled(settings.shaderPresetID.isEmpty)
                .overlay {
                    if isFocused(FocusKey.parameters) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-3)
                    }
                }
            }
            .padding(8)

            searchBar
            categoryTabs
            Divider()

            ScrollView {
                ScrollViewReader { proxy in
                    LazyVStack(spacing: 2) {
                        switch selectedCategory {
                        case .saved:
                            savedRows
                        case .slang:
                            slangRows
                        case .all:
                            allRows
                        default:
                            builtinRows
                        }
                    }
                    .padding(8)
                    .onAppear {
                        // Restore scroll position to the selected row when
                        // returning to the picker (e.g. after the user
                        // tapped Parameter Configuration, then went back).
                        // Without this, SwiftUI recreates this ScrollView
                        // from scratch every time `step` flips back to
                        // `.pick`, so the user always lands at the top and
                        // has to scroll through ~1000 slang shaders to find
                        // their selection. A short delay is used so the lazy
                        // rows (and any newly-expanded slang group) actually
                        // join the view tree before we ask to scroll to one.
                        guard let id = selectedRowID else { return }
                        if let group = selectedSlangGroup {
                            expandedSlangGroups.insert(group)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            withAnimation(nil) { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                    .onChange(of: focusedKey) { _, _ in
                        scrollToFocused(proxy)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
            TextField(loc.localized("shader.searchShaders"), text: $searchText)
                .textFieldStyle(.plain)
            if !searchText.isEmpty {
                Button(loc.localized("shader.clear"), systemImage: "xmark.circle.fill") {
                    searchText = ""
                }
                .buttonStyle(.plain)
                .overlay {
                    if isFocused(FocusKey.clearSearch) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
        }
        .padding(6)
        .background(AppColors.cardBackgroundSubtle(colorScheme))
        .cornerRadius(6)
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
    }

    private var categoryTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                categoryChip(title: loc.localized("shader.all"), filter: .all, isActive: selectedCategory == .all, isFocused: isFocused(FocusKey.category(FocusKey.categoryToken(for: .all))))
                ForEach(ShaderType.allCases, id: \.self) { type in
                    if !builtinPresets(for: type).isEmpty {
                        categoryChip(title: type.displayName, filter: .builtin(type), isActive: selectedCategory == .builtin(type), isFocused: isFocused(FocusKey.category(FocusKey.categoryToken(for: .builtin(type)))))
                    }
                }
                categoryChip(title: loc.localized("shader.saved"), filter: .saved, isActive: selectedCategory == .saved, isFocused: isFocused(FocusKey.category(FocusKey.categoryToken(for: .saved))))
                if !slangDiscovery.presets.isEmpty {
                    categoryChip(title: "Slang", filter: .slang, isActive: selectedCategory == .slang, isFocused: isFocused(FocusKey.category(FocusKey.categoryToken(for: .slang))))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private func categoryChip(title: String, filter: CategoryFilter, isActive: Bool, isFocused: Bool = false) -> some View {
        Button {
            withAnimation { selectedCategory = filter }
        } label: {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isActive ? AppColors.brandAccent : AppColors.cardBackgroundSubtle(colorScheme))
                .foregroundColor(isActive ? AppColors.textOnAccent(colorScheme) : .primary)
                .cornerRadius(12)
        }
        .buttonStyle(.plain)
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(AppColors.brandAccent, lineWidth: 2)
                    .padding(-2)
            }
        }
    }

    private var allRows: some View {
        VStack(spacing: 0) {
            if !visibleSavedPresets.isEmpty {
                sectionHeader(loc.localized("shader.saved"))
                ForEach(visibleSavedPresets, id: \.id) { savedPresetRow(preset: $0).id($0.id.uuidString) }
            }
            if !visibleBuiltinPresets.isEmpty {
                if !visibleSavedPresets.isEmpty { Divider().padding(.vertical, 4) }
                sectionHeader(loc.localized("shader.builtIn"))
                ForEach(visibleBuiltinPresets, id: \.id) { presetRow(preset: $0).id($0.id) }
            }
            if !visibleSlangPresets.isEmpty {
                if !visibleSavedPresets.isEmpty || !visibleBuiltinPresets.isEmpty { Divider().padding(.vertical, 4) }
                sectionHeader("Slang")
                ForEach(visibleSlangPresets, id: \.id) { slangPresetRow(preset: $0).id($0.path.path) }
            }
            if visibleSavedPresets.isEmpty && visibleBuiltinPresets.isEmpty && visibleSlangPresets.isEmpty {
                Text(loc.localized("shader.noShadersFound"))
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .padding()
            }
        }
    }

    private var builtinRows: some View {
        VStack(spacing: 0) {
            if visibleBuiltinPresets.isEmpty {
                Text(loc.localized("shader.noShadersFound"))
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .padding()
            } else {
                ForEach(visibleBuiltinPresets, id: \.id) { presetRow(preset: $0).id($0.id) }
            }
        }
    }

    private var savedRows: some View {
        Group {
            if visibleSavedPresets.isEmpty {
                VStack(spacing: 8) {
                    Text(loc.localized("shader.noSavedPresets"))
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                }
                .padding()
            } else {
                ForEach(visibleSavedPresets, id: \.id) { savedPresetRow(preset: $0).id($0.id.uuidString) }
            }
        }
    }

    private var slangRows: some View {
        Group {
            if visibleSlangPresets.isEmpty {
                Text("No slang shaders found")
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .padding()
            } else if searchText.isEmpty {
                groupedSlangPresetsListContent
            } else {
                ForEach(visibleSlangPresets, id: \.id) { slangPresetRow(preset: $0).id($0.path.path) }
            }
        }
    }

    /// Collapsible grouped slang list — mirrors the picker's
    /// `groupedSlangPresetsListContent` so the live editor and the
    /// standalone picker present slang presets identically.
    private var groupedSlangPresetsListContent: some View {
        VStack(spacing: 0) {
            let curated = slangDiscovery.curatedPresets
            if !curated.isEmpty {
                slangGroupHeader(group: "curated", count: curated.count)
                if expandedSlangGroups.contains("curated") {
                    ForEach(curated, id: \.id) { slangPresetRow(preset: $0).id($0.path.path) }
                }
                Divider()
                    .padding(.vertical, 8)
            }

            let grouped = slangDiscovery.presetsByGroup()
            ForEach(grouped, id: \.group) { section in
                if !curated.contains(where: { $0.group == section.group }) {
                    slangGroupHeader(group: section.group, count: section.presets.count)
                    if expandedSlangGroups.contains(section.group) {
                        ForEach(section.presets, id: \.id) { slangPresetRow(preset: $0).id($0.path.path) }
                    }
                }
            }
        }
    }

    private func slangGroupHeader(group: String, count: Int) -> some View {
        let isExpanded = expandedSlangGroups.contains(group)
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                if isExpanded {
                    expandedSlangGroups.remove(group)
                } else {
                    expandedSlangGroups.insert(group)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption2)
                Text(groupDisplayName(group))
                    .font(.caption.bold())
                Text("(\(count))")
                    .font(.caption2)
                    .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(AppColors.textPrimary(colorScheme))
        .id(FocusKey.group(group))
        .overlay {
            if isFocused(FocusKey.group(group)) {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(AppColors.brandAccent, lineWidth: 2)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
            }
        }
    }

    private func groupDisplayName(_ group: String) -> String {
        if group == "curated" || group == "presets" { return loc.localized("shader.curated") }
        return group.replacingOccurrences(of: "/", with: " / ").capitalized
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption)
            .foregroundColor(AppColors.textSecondary(colorScheme))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 8)
    }

    private func presetRow(preset: ShaderPreset) -> some View {
        VStack(spacing: 0) {
            ShaderPresetRowView(
                preset: preset,
                isSelected: preset.id == settings.shaderPresetID
            ) {
                selectBuiltin(preset)
            }
            .overlay {
                if isFocused(FocusKey.builtin(preset.id)) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                }
            }
            Divider()
                .padding(.leading, 40)
                .opacity(0.5)
        }
    }

    private func savedPresetRow(preset: SavedShaderPreset) -> some View {
        VStack(spacing: 0) {
            SavedPresetRowView(
                preset: preset,
                isSelected: preset.id.uuidString == settings.shaderPresetID,
                onSelect: { selectSaved(preset) },
                onRename: {},
                onExport: {},
                onDelete: {
                    ShaderPresetStorageService.shared.delete(preset: preset)
                    savedPresets = ShaderPresetStorageService.shared.savedPresets
                }
            )
            .overlay {
                if isFocused(FocusKey.saved(preset.id)) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                }
            }
            Divider()
                .padding(.leading, 40)
                .opacity(0.5)
        }
    }

    private func slangPresetRow(preset: SlangPreset) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.body)
                    .frame(width: 24)
                    .foregroundColor(preset.path.path == settings.shaderPresetID ? AppColors.brandAccent : .secondary)

                VStack(alignment: .leading, spacing: 4) {
                    Text(preset.displayName)
                        .font(.subheadline.weight(preset.path.path == settings.shaderPresetID ? .semibold : .regular))
                        .lineLimit(1)
                        .foregroundColor(preset.path.path == settings.shaderPresetID ? AppColors.brandAccent : .primary)
                    Text(preset.rawFileName)
                        .font(.caption2)
                        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                        .lineLimit(1)
                }
                Spacer()
                if !preset.parameters.isEmpty {
                    Text("⚙️ \(preset.parameters.count)")
                        .font(.caption)
                        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                }
                if preset.path.path == settings.shaderPresetID {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(AppColors.brandAccent)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if preset.path.path == settings.shaderPresetID {
                    AppColors.brandAccent.opacity(0.2).cornerRadius(6)
                }
            }
            .contentShape(Rectangle())
            .help(preset.rawFileName)
            .onTapGesture { selectSlang(preset) }
            .overlay {
                if isFocused(FocusKey.slang(preset.path.path)) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                }
            }

            Divider()
                .padding(.leading, 40)
                .opacity(0.5)
        }
    }

    // MARK: - Selection + live apply

    private func selectBuiltin(_ preset: ShaderPreset) {
        if preset.id == settings.shaderPresetID {
            advanceToAdjust()
            return
        }
        settings.shaderPresetID = preset.id
        settings.uniformValues.removeAll()
        for uniform in preset.globalUniforms {
            settings.uniformValues[uniform.name] = uniform.defaultValue
        }
        ShaderManager.shared.activatePreset(preset)
    }

    private func selectSaved(_ preset: SavedShaderPreset) {
        if preset.id.uuidString == settings.shaderPresetID {
            advanceToAdjust()
            return
        }
        settings.shaderPresetID = preset.id.uuidString
        settings.uniformValues = preset.uniformValues
        compileErrorMessage = nil
        if !ShaderManager.shared.activateSavedPreset(preset) {
            compileErrorMessage = String(
                format: loc.localized("shader.compileFailed"),
                preset.name
            )
            return
        }
        if let slangBase = SlangPresetDiscoveryService.shared.presets.first(where: { $0.path.path == preset.basePresetID }) {
            if let live = SlangCompilerService.shared.activePreset, live.path.path == slangBase.path.path {
                reflectedSlangParams = live.parameters
                var merged = live.parameterDefaults
                for (n, v) in preset.uniformValues { merged[n] = v }
                settings.uniformValues = merged
            } else {
                // Clear now; repopulate when the async reflection lands.
                reflectedSlangParams = []
                let path = slangBase.path
                Task {
                    let reflected = await SlangPreset.reflectParametersAsync(at: path)
                    guard let reflected = reflected else { return }
                    await MainActor.run {
                        // Stale-check: user may have selected another preset
                        // while we were parsing.
                        guard preset.id.uuidString == self.settings.shaderPresetID else { return }
                        self.reflectedSlangParams = reflected.parameters
                        var merged = reflected.defaults
                        for (n, v) in self.settings.uniformValues { merged[n] = v }
                        self.settings.uniformValues = merged
                    }
                }
            }
        } else {
            reflectedSlangParams = []
        }
    }

    private func selectSlang(_ preset: SlangPreset) {
        if preset.path.path == settings.shaderPresetID {
            advanceToAdjust()
            return
        }
        settings.shaderPresetID = preset.path.path
        // Clear immediately so the previous preset's sliders do not linger
        // while we parse; the reflect-only callback repopulates them.
        reflectedSlangParams = []
        settings.uniformValues = [:]
        compileErrorMessage = nil
        isReflectingParameters = true
        ShaderManager.shared.reflectSlangPreset(preset) { [self] reflected in
            isReflectingParameters = false
            guard let reflected = reflected else { return }
            let live = SlangCompilerService.shared.activePreset
            if live?.path.path == preset.path.path, let live {
                reflectedSlangParams = live.parameters
                settings.uniformValues = live.parameterDefaults
            } else {
                reflectedSlangParams = reflected.parameters
                settings.uniformValues = reflected.defaults
            }
        } onError: { [self] name in
            compileErrorMessage = String(
                format: loc.localized("shader.compileFailed"),
                name
            )
        }
    }

    private func advanceToAdjust() {
        withAnimation(.easeInOut(duration: 0.2)) { step = .adjust }
        if let firstUniform = activeUniforms.first(where: { !$0.disabled }) {
            syncFocus(to: FocusKey.uniform(firstUniform.name))
        } else {
            syncFocus(to: FocusKey.adjustBack)
        }
    }

    private func returnToPicker() {
        withAnimation(.easeInOut(duration: 0.2)) { step = .pick }
        if focusItems.contains(FocusKey.parameters) {
            syncFocus(to: FocusKey.parameters)
        } else {
            syncFocus(to: focusItems.first)
        }
    }

    private func performReset() {
        guard !settings.shaderPresetID.isEmpty else { return }
        ShaderManager.shared.resetToDefault()
        settings.shaderPresetID = ShaderPreset.defaultPreset.id
        settings.uniformValues.removeAll()
    }

    private func applyUniformLive(_ name: String, _ value: Float) {
        if isSlangPresetSelected {
            SlangCompilerService.shared.setParameter(name: name, value: value)
        } else {
            ShaderManager.shared.updateUniform(name, value: value)
        }
    }

    private var activeUniforms: [ShaderUniform] {
        if let preset = ShaderPreset.preset(id: settings.shaderPresetID), !preset.globalUniforms.isEmpty {
            return preset.globalUniforms
        }
        if isSlangPresetSelected {
            let params = slangService.activePreset?.parameters ?? reflectedSlangParams
            if !params.isEmpty { return params }
        }
        if let saved = savedPresets.first(where: { $0.id.uuidString == settings.shaderPresetID }),
           let base = ShaderPreset.preset(id: saved.basePresetID), !base.globalUniforms.isEmpty {
            return base.globalUniforms
        }
        return []
    }

    private var isSlangPresetSelected: Bool {
        SlangPresetDiscoveryService.shared.presets.contains { $0.path.path == settings.shaderPresetID }
    }

    /// The `ScrollViewReader` row id that matches the currently-selected
    /// preset, regardless of category. `nil` when no preset is selected.
    /// Used to restore scroll position when the picker reappears.
    private var selectedRowID: String? {
        let id = settings.shaderPresetID
        guard !id.isEmpty else { return nil }
        return id
    }

    /// Slang group containing the currently-selected preset, if any.
    /// Used to expand a collapsed group so `ScrollViewReader.scrollTo`
    /// can reach the row (rows inside a collapsed group are not in the
    /// view tree and cannot be scrolled to).
    private var selectedSlangGroup: String? {
        guard isSlangPresetSelected else { return nil }
        return SlangPresetDiscoveryService.shared.presets
            .first { $0.path.path == settings.shaderPresetID }?.group
    }

    // MARK: - Gamepad navigation

    private var statusHasChanges: Bool {
        settings.shaderPresetID != settings.originalPresetID || uniformsDifferFromDefaults
    }

    private var categoryFilters: [CategoryFilter] {
        var filters: [CategoryFilter] = [.all]
        for type in ShaderType.allCases where !builtinPresets(for: type).isEmpty {
            filters.append(.builtin(type))
        }
        filters.append(.saved)
        if !slangDiscovery.presets.isEmpty {
            filters.append(.slang)
        }
        return filters
    }

    private var focusItems: [String] {
        if step == .adjust {
            var items: [String] = [FocusKey.adjustBack, FocusKey.adjustClose]
            items += activeUniforms.filter { !$0.disabled }.map { FocusKey.uniform($0.name) }
            items.append(FocusKey.statusCancel)
            if statusHasChanges { items.append(FocusKey.statusApply) }
            return items
        }

        var items: [String] = []
        let canReset = !settings.shaderPresetID.isEmpty
            && settings.shaderPresetID != ShaderPreset.defaultPreset.id
        if canReset { items.append(FocusKey.reset) }
        if !settings.shaderPresetID.isEmpty { items.append(FocusKey.parameters) }
        items += categoryFilters.map { FocusKey.category(FocusKey.categoryToken(for: $0)) }
        if !searchText.isEmpty { items.append(FocusKey.clearSearch) }

        switch selectedCategory {
        case .saved:
            items += visibleSavedPresets.map { FocusKey.saved($0.id) }
        case .builtin:
            items += visibleBuiltinPresets.map { FocusKey.builtin($0.id) }
        case .slang:
            if searchText.isEmpty {
                let curated = slangDiscovery.curatedPresets
                if !curated.isEmpty {
                    items.append(FocusKey.group("curated"))
                    if expandedSlangGroups.contains("curated") {
                        items += curated.map { FocusKey.slang($0.path.path) }
                    }
                }
                for section in slangDiscovery.presetsByGroup()
                where !curated.contains(where: { $0.group == section.group }) {
                    items.append(FocusKey.group(section.group))
                    if expandedSlangGroups.contains(section.group) {
                        items += section.presets.map { FocusKey.slang($0.path.path) }
                    }
                }
            } else {
                items += visibleSlangPresets.map { FocusKey.slang($0.path.path) }
            }
        case .all:
            items += visibleSavedPresets.map { FocusKey.saved($0.id) }
            items += visibleBuiltinPresets.map { FocusKey.builtin($0.id) }
            items += visibleSlangPresets.map { FocusKey.slang($0.path.path) }
        }

        items.append(FocusKey.statusCancel)
        if statusHasChanges { items.append(FocusKey.statusApply) }
        return items
    }

    private var focusedUniformName: String? {
        guard let key = focusedKey, key.hasPrefix("uniform:") else { return nil }
        return String(key.dropFirst("uniform:".count))
    }

    private func isFocused(_ key: String) -> Bool {
        focusedKey == key
    }

    private func configureNavContext() {
        navContext.onAction = { action, index in
            handleNavAction(action, index: index)
        }
        navContext.onDismiss = { requestDismiss() }
        if focusedKey == nil {
            syncFocus(to: focusItems.first)
        }
    }

    private func syncFocus(to key: String?) {
        let items = focusItems
        guard !items.isEmpty else {
            focusedKey = nil
            return
        }
        let index = key.flatMap { items.firstIndex(of: $0) } ?? 0
        navContext.focusIndex = index
        focusedKey = items[index]
    }

    private func moveFocus(by delta: Int, items: [String]) {
        guard !items.isEmpty else { return }
        let next = min(max(navContext.focusIndex + delta, 0), items.count - 1)
        if next == navContext.focusIndex {
            focusedKey = items[next]
        } else {
            navContext.focusIndex = next
        }
    }

    private func handleNavAction(_ action: GamepadNavAction, index: Int) -> Bool {
        let items = focusItems
        guard items.indices.contains(index) else {
            syncFocus(to: items.first)
            return true
        }
        let key = items[index]
        switch action {
        case .navigateUp:
            moveFocus(by: -1, items: items)
            return true
        case .navigateDown:
            moveFocus(by: 1, items: items)
            return true
        case .navigateLeft:
            handleHorizontal(delta: -1, key: key)
            return true
        case .navigateRight:
            handleHorizontal(delta: 1, key: key)
            return true
        case .select:
            activate(key)
            return true
        case .cancel:
            if step == .adjust {
                returnToPicker()
            } else {
                requestDismiss()
            }
            return true
        case .focusSearch:
            if !searchText.isEmpty { searchText = "" }
            return true
        case .scrollUp:
            moveFocus(by: -3, items: items)
            return true
        case .scrollDown:
            moveFocus(by: 3, items: items)
            return true
        case .pageUp:
            moveFocus(by: -8, items: items)
            return true
        case .pageDown:
            moveFocus(by: 8, items: items)
            return true
        default:
            return false
        }
    }

    private func handleHorizontal(delta: Int, key: String) {
        if key.hasPrefix("cat:") {
            let categories = categoryFilters
            guard !categories.isEmpty,
                  let current = categories.firstIndex(where: {
                      FocusKey.category(FocusKey.categoryToken(for: $0)) == key
                  }) else { return }
            let next = (current + delta + categories.count) % categories.count
            withAnimation { selectedCategory = categories[next] }
            syncFocus(to: FocusKey.category(FocusKey.categoryToken(for: categories[next])))
            return
        }
        if key.hasPrefix("uniform:") {
            adjustUniform(String(key.dropFirst("uniform:".count)), delta: delta)
            return
        }
        if key == FocusKey.statusCancel || key == FocusKey.statusApply {
            if statusHasChanges {
                navContext.focusIndex = key == FocusKey.statusCancel
                    ? (focusItems.firstIndex(of: FocusKey.statusApply) ?? navContext.focusIndex)
                    : (focusItems.firstIndex(of: FocusKey.statusCancel) ?? navContext.focusIndex)
                focusedKey = focusItems[navContext.focusIndex]
            }
        }
    }

    private func activate(_ key: String) {
        if key == FocusKey.reset {
            performReset()
        } else if key == FocusKey.parameters {
            advanceToAdjust()
        } else if key.hasPrefix("cat:") {
            if let filter = categoryFilters.first(where: {
                FocusKey.category(FocusKey.categoryToken(for: $0)) == key
            }) {
                withAnimation { selectedCategory = filter }
            }
        } else if key == FocusKey.clearSearch {
            searchText = ""
        } else if key.hasPrefix("group:") {
            let group = String(key.dropFirst("group:".count))
            withAnimation(.easeInOut(duration: 0.15)) {
                if expandedSlangGroups.contains(group) {
                    expandedSlangGroups.remove(group)
                } else {
                    expandedSlangGroups.insert(group)
                }
            }
        } else if key.hasPrefix("builtin:") {
            let id = String(key.dropFirst("builtin:".count))
            if let preset = ShaderPreset.allPresets.first(where: { $0.id == id }) {
                selectBuiltin(preset)
            }
        } else if key.hasPrefix("saved:") {
            let raw = String(key.dropFirst("saved:".count))
            if let uuid = UUID(uuidString: raw),
               let preset = savedPresets.first(where: { $0.id == uuid }) {
                selectSaved(preset)
            }
        } else if key.hasPrefix("slang:") {
            let path = String(key.dropFirst("slang:".count))
            if let preset = SlangPresetDiscoveryService.shared.presets.first(where: { $0.path.path == path }) {
                selectSlang(preset)
            }
        } else if key == FocusKey.adjustBack {
            returnToPicker()
        } else if key == FocusKey.adjustClose {
            requestDismiss()
        } else if key.hasPrefix("uniform:") {
            activateUniform(String(key.dropFirst("uniform:".count)))
        } else if key == FocusKey.statusCancel {
            requestDismiss()
        } else if key == FocusKey.statusApply {
            performStatusApply()
        }
    }

    private func activateUniform(_ name: String) {
        guard let uniform = activeUniforms.first(where: { $0.name == name }), !uniform.disabled else { return }
        let current = settings.uniformValues[name] ?? uniform.defaultValue ?? 0
        if uniform.type == .toggle {
            let value: Float = current > 0.5 ? 0 : 1
            settings.uniformValues[name] = value
            applyUniformLive(name, value)
        } else if uniform.type == .dropdown {
            adjustUniform(name, delta: 1)
        }
    }

    private func adjustUniform(_ name: String, delta: Int) {
        guard let uniform = activeUniforms.first(where: { $0.name == name }), !uniform.disabled else { return }
        let current = settings.uniformValues[name] ?? uniform.defaultValue ?? 0
        if uniform.type == .toggle {
            let value: Float = delta > 0 ? 1 : 0
            settings.uniformValues[name] = value
            applyUniformLive(name, value)
            return
        }
        if uniform.type == .dropdown {
            let options = uniform.options ?? []
            guard !options.isEmpty else { return }
            let currentIndex = options.firstIndex(where: { abs($0.value - current) < 0.0001 }) ?? 0
            let nextIndex = (currentIndex + delta + options.count) % options.count
            let value = options[nextIndex].value
            settings.uniformValues[name] = value
            applyUniformLive(name, value)
            return
        }
        let range = uniform.maxValue - uniform.minValue
        guard range > 0 else { return }
        var value = current + Float(delta) * controllerStep(for: uniform, current: current, range: range)
        if uniform.stepMode == .integerAboveOne {
            value = value >= 1.0 ? value.rounded() : (value * 10).rounded() / 10
        } else {
            let safeStep = uniform.step > 0 ? uniform.step : range / 100
            value = (value / safeStep).rounded() * safeStep
        }
        value = min(max(value, uniform.minValue), uniform.maxValue)
        settings.uniformValues[name] = value
        applyUniformLive(name, value)
    }

    private func controllerStep(for uniform: ShaderUniform, current: Float, range: Float) -> Float {
        if uniform.stepMode == .integerAboveOne {
            return current >= 1.0 ? 1.0 : 0.1
        }
        let safeStep = uniform.step > 0 ? uniform.step : range / 100
        return max(safeStep, range / 100)
    }

    private func scrollToFocused(_ proxy: ScrollViewProxy) {
        guard let key = focusedKey else { return }
        let id: String?
        if key.hasPrefix("group:") {
            id = key
        } else if key.hasPrefix("builtin:") {
            id = String(key.dropFirst("builtin:".count))
        } else if key.hasPrefix("saved:") {
            id = String(key.dropFirst("saved:".count))
        } else if key.hasPrefix("slang:") {
            id = String(key.dropFirst("slang:".count))
        } else {
            id = nil
        }
        guard let id else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    // MARK: - Filtering

    private func builtinPresets(for type: ShaderType) -> [ShaderPreset] {
        let base = ShaderPreset.allPresets.filter { $0.shaderType == type }
        let search = searchText.lowercased()
        if search.isEmpty { return base }
        return base.filter {
            $0.name.lowercased().contains(search) || $0.description?.lowercased().contains(search) == true
        }
    }

    private var visibleBuiltinPresets: [ShaderPreset] {
        switch selectedCategory {
        case .all:
            break
        case .builtin(let type):
            return builtinPresets(for: type)
        case .saved, .slang:
            return []
        }
        let search = searchText.lowercased()
        if search.isEmpty { return ShaderPreset.allPresets }
        return ShaderPreset.allPresets.filter {
            $0.name.lowercased().contains(search) ||
            $0.description?.lowercased().contains(search) == true ||
            $0.recommendedSystems.contains { $0.lowercased().contains(search) }
        }
    }

    private var visibleSavedPresets: [SavedShaderPreset] {
        let search = searchText.lowercased()
        if search.isEmpty { return savedPresets }
        return savedPresets.filter { $0.name.lowercased().contains(search) }
    }

    private var visibleSlangPresets: [SlangPreset] {
        let source = (selectedCategory == .all && searchText.isEmpty) ? slangDiscovery.curatedPresets : slangDiscovery.presets
        if searchText.isEmpty { return source }
        return source.filter { $0.matchesSearchQuery(searchText) }
    }

    // MARK: - Reflection backfill + dismiss

    private func backfillSelectedReflection() {
        if let slangPreset = SlangPresetDiscoveryService.shared.presets.first(where: { $0.path.path == settings.shaderPresetID }) {
            if let live = SlangCompilerService.shared.activePreset, live.path.path == slangPreset.path.path {
                reflectedSlangParams = live.parameters
                var values = settings.uniformValues
                for (n, v) in live.parameterDefaults where values[n] == nil { values[n] = v }
                settings.uniformValues = values
            } else {
                // Clear now; repopulate when the async reflection lands.
                reflectedSlangParams = []
                isReflectingParameters = true
                let path = slangPreset.path
                let presetID = slangPreset.path.path
                Task {
                    let reflected = await SlangPreset.reflectParametersAsync(at: path)
                    await MainActor.run {
                        // Stale-check: user may have selected another preset
                        // while we were parsing.
                        guard presetID == self.settings.shaderPresetID else {
                            self.isReflectingParameters = false
                            return
                        }
                        if let reflected = reflected {
                            self.reflectedSlangParams = reflected.parameters
                            var values = self.settings.uniformValues
                            for (n, v) in reflected.defaults where values[n] == nil { values[n] = v }
                            self.settings.uniformValues = values
                        }
                        self.isReflectingParameters = false
                    }
                }
            }
        }
    }

    private func requestDismiss() {
        if settings.hasPendingChanges {
            settings.showUnsavedConfirmation = true
        } else {
            onDiscard()
        }
    }
}