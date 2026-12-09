import SwiftUI
import AppKit
import GameController

struct SetupWizardView: View {
    @ObservedObject var wizard: SetupWizardState
    @ObservedObject private var themeManager = ThemeManager.shared
    @EnvironmentObject var library: ROMLibrary
    @EnvironmentObject var coreManager: CoreManager
    @EnvironmentObject var controllerService: ControllerService
    @EnvironmentObject var categoryManager: CategoryManager
    @EnvironmentObject var loc: LocalizationManager

    @Environment(\.colorScheme) private var colorScheme
    @State private var raLoginError: RAError?
    @State private var isRALoggingIn: Bool = false
    @State private var raLoginSuccess: Bool = false
    @State private var themeHover: AccentColorTheme? = nil
    @State private var regionHover: EmulatorLanguage? = nil

    var body: some View {
        ZStack {
            AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar

                ScrollView {
                    ZStack {
                        switch wizard.currentStep {
                        case .getStarted: stepGetStarted
                        case .lookAndFeel: stepLookAndFeel
                        case .featureCatalog: stepFeatureCatalog
                        case .achievementsSetup: stepAchievementsSetup
                        case .streamingSetup: stepStreamingSetup
                        case .metadataSources: stepMetadataSources
                        case .completion: stepCompletion
                        }
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                bottomNavigation
            }
            .padding()
            .frame(maxWidth: 720)
            .onAppear { wizard.loadExistingLibraryFolders(library.libraryFolders) }
            .background(Color(nsColor: .controlBackgroundColor))
            .cornerRadius(12)
            .shadow(color: Color(nsColor: .shadowColor).opacity(0.15), radius: 20, y: 4)
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        VStack(spacing: 12) {
            HStack {
                Label("TruchiEmu", systemImage: "arcade.stick")
                    .font(.headline)
                    .foregroundColor(.primary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            HStack(spacing: 0) {
                ForEach(Array(wizard.visibleSteps.enumerated()), id: \.element.id) { idx, step in
                    Circle()
                        .fill(idx <= wizard.currentStepIndex ? AppColors.brandAccent : AppColors.cardBackground(colorScheme))
                        .frame(width: 8, height: 8)
                    if idx < wizard.visibleSteps.count - 1 {
                        Rectangle()
                            .fill(idx < wizard.currentStepIndex ? AppColors.brandAccent : AppColors.cardBackground(colorScheme))
                            .frame(height: 1)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal, 24)

        Text(loc.localized(wizard.currentStep.localizationKey))
            .font(.title2)
            .fontWeight(.semibold)
            .foregroundColor(.primary)
        }
        .padding(.bottom, 8)
    }

    // MARK: - Bottom Navigation

    private var bottomNavigation: some View {
        HStack {
            if wizard.currentStepIndex > 0 {
                Button(loc.localized("wizard.back")) {
                    wizard.previousStep()
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.leftArrow, modifiers: [])
            } else {
                Spacer()
            }

            Spacer()

            if wizard.currentStep.canSkip {
SettingsActionButton(loc.localized("wizard.skip")) {
                wizard.nextStep()
            }
            }

            if wizard.currentStep == .completion {
                Button(loc.localized("wizard.enterLibrary")) {
                    finishSetup()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
            } else {
                Button(loc.localized("wizard.continue")) {
                    wizard.nextStep()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding(.top, 16)
    }

    private func finishSetup() {
        library.hasCompletedOnboarding = true
        AppSettings.setBool("has_completed_onboarding", value: true)

        SystemPreferences.shared.systemLanguage = wizard.selectedRegion

        // Persist theme (only if different from current — no restart here, user is prompted at Settings if they want one)
        if wizard.selectedTheme != themeManager.currentTheme {
            AppSettings.set("accentTheme", value: wizard.selectedTheme)
            ThemeManager.shared.applyTheme(wizard.selectedTheme)
        }

        // Reconcile library folders: remove any DB folders the user dropped from
        // the list in the wizard, then add the ones still present.
        let wizardFolderPaths = Set(wizard.libraryFolders.map { $0.path })
        let dbFolders = library.repository.loadLibraryFolders()
            .filter { $0.parentPath == nil }
            .map { $0.urlPath }
        for urlPath in dbFolders where !wizardFolderPaths.contains(urlPath) {
            library.removePrimaryFolder(url: URL(fileURLWithPath: urlPath))
        }
        for folder in wizard.libraryFolders {
            library.addLibraryFolder(url: folder)
        }

        // LaunchBox metadata
        if wizard.featureLaunchBox {
            AppSettings.setBool("launchbox_use_for_boxart", value: true)
            AppSettings.setBool("launchbox_download_after_scan", value: true)
        }

        // Holo masks (visual box art preference; always write so the wizard choice takes effect)
        AppSettings.setBool("auto_generate_holo_masks", value: wizard.generateHoloMasks)

        // Metadata sources and their keys
        wizard.saveMetadataSources()

        // Cheats master toggle (download handled separately)
        if wizard.featureCheats {
            AppSettings.setBool("cheats_enabled", value: true)
        }

        // Time Machine (always write, even if false, so the wizard's choice takes effect)
        AppSettings.setBool("timeMachine_enabled", value: wizard.featureTimeMachine)

        // Streaming
        if wizard.featureStreaming {
            AppSettings.setBool("streaming_enabled", value: wizard.streamingEnabled)
            AppSettings.setString("streaming_quality", value: wizard.streamingQuality.rawValue)

            // Persist the per-destination keys we have, even ones that aren't currently selected,
            // so the user doesn't lose their other destinations by tweaking one in the wizard.
            AppSettings.setString("streaming_twitch_key", value: wizard.streamingTwitchKey)
            AppSettings.setString("streaming_youtube_key", value: wizard.streamingYouTubeKey)
            AppSettings.setString("streaming_custom_key", value: wizard.streamingCustomKey)

            if wizard.streamingEnabled {
                AppSettings.setString("streaming_mode", value: wizard.streamingDestination.rawValue)
            }
        }

        let downloadBezels = wizard.downloadBezels
        let downloadCheats = wizard.featureCheatsDownload
        let achievementsUsername = wizard.achievementsUsername
        let achievementsPassword = wizard.achievementsPassword
        let achievementsWebApiKey = wizard.achievementsWebApiKey
        let achievementsEnabled = wizard.featureRetroAchievements
        let achievementsHardcore = wizard.achievementsHardcore

        Task.detached(priority: .utility) {
            if downloadBezels || downloadCheats {
                await withTaskGroup(of: Void.self) { group in
                    if downloadBezels {
                        group.addTask { _ = await BezelAPIService.shared.downloadAllSystems() }
                    }
                    if downloadCheats {
                        group.addTask { _ = await CheatDownloadService.shared.downloadAllCheats() }
                    }
                }
            }

            if achievementsEnabled && !achievementsUsername.isEmpty && !achievementsWebApiKey.isEmpty {
                do {
                    try await RetroAchievementsService.shared.loginWithWebApiKey(
                        username: achievementsUsername,
                        webApiKey: achievementsWebApiKey,
                        password: achievementsPassword
                    )
                    await RetroAchievementsService.shared.setEnabled(true)
                    if achievementsHardcore {
                        await RetroAchievementsService.shared.setHardcoreMode(true)
                    }
                } catch {
                    LoggerService.info(category: "Wizard", "Achievements login failed: \(error.localizedDescription)")
                }
            }
        }
    }
}

// MARK: - Step 1: Get Started (Welcome + Add Games)

extension SetupWizardView {
    private var stepGetStarted: some View {
            VStack(spacing: 24) {
            VStack(spacing: 8) {
                Text("wizard.welcomeTitle")
                    .font(.title)
                    .fontWeight(.bold)
                Text("wizard.welcomeDescription")
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .multilineTextAlignment(.center)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(loc.localized("wizard.selectLanguage"), systemImage: "globe")
                        .font(.headline)
                    Spacer()
                    Picker(loc.localized("settings.selectLanguage"), selection: Binding<String>(
                        get: { loc.currentLanguage },
                        set: { newLang in
                            loc.setLanguage(newLang)
                            autoSelectRegion(for: newLang)
                        })
                    ) {
                        ForEach(loc.availableLanguages, id: \.self) { lang in
                            Text("\(languageFlag(for: lang)) \(languageDisplayName(for: lang))")
                                .tag(lang)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .id(loc.currentLanguage)
                    .frame(maxWidth: 220, alignment: .trailing)
                }

                Text("wizard.languageDescription")
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .font(.callout)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(loc.localized("wizard.gameRegion"), systemImage: "map")
                        .font(.headline)
                    Spacer()
                    Picker(loc.localized("wizard.selectRegion"), selection: $wizard.selectedRegion) {
                        ForEach(EmulatorLanguage.allCases) { lang in
                            Text("\(lang.flagEmoji) \(lang.localizedName)")
                                .tag(lang)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .id(loc.currentLanguage)
                    .frame(maxWidth: 220, alignment: .trailing)
                }

                Text("wizard.regionDescription")
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .font(.callout)

                VStack(alignment: .leading, spacing: 6) {
                    Text("wizard.regionExamples")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(AppColors.textTertiary(colorScheme))

                    HStack(spacing: 6) {
                        ForEach([EmulatorLanguage.northAmerica, .japan, .europe], id: \.self) { region in
                            Button {
                                wizard.selectedRegion = region
                            } label: {
                                VStack(spacing: 2) {
                                    if let img = boxArtSample(for: region) {
                                        Image(nsImage: img)
                                            .resizable()
                                            .aspectRatio(contentMode: .fit)
                                            .frame(height: 80)
                                            .clipShape(RoundedRectangle(cornerRadius: 4))
                                    }
                                    Text(region.flagEmoji)
                                        .font(.caption2)
                                    Text("wizard.region.\(region.name.lowercased().replacingOccurrences(of: " ", with: ""))")
                                        .font(.system(size: 9))
                                        .foregroundColor(wizard.selectedRegion == region || regionHover == region ? AppColors.brandAccent : AppColors.textPrimary(colorScheme))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(wizard.selectedRegion == region ? AppColors.accentBackground(colorScheme) : (regionHover == region ? AppColors.accentBackground(colorScheme).opacity(0.5) : AppColors.cardBackgroundSubtle(colorScheme)))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(wizard.selectedRegion == region ? AppColors.brandAccent : Color.clear, lineWidth: 1.5)
                                )
                            }
                            .buttonStyle(.plain)
                            .onHover { regionHover = $0 ? region : nil }
                        }
                    }
                }
                .padding(.leading, 4)
            }

            if !wizard.libraryFolders.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(wizard.libraryFolders.indices, id: \.self) { idx in
                            HStack {
                                Image(systemName: "folder.fill")
                                    .foregroundColor(AppColors.brandAccent)
                                VStack(alignment: .leading) {
                                    Text(wizard.libraryFolders[idx].lastPathComponent)
                                        .lineLimit(1)
                                    Text(wizard.libraryFolders[idx].path)
                                        .font(.caption)
                                        .monospaced()
                                        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                                        .lineLimit(1)
                                }
                                Spacer()
                                AppIconButton(icon: "trash") {
                                    wizard.removeLibraryFolder(at: idx)
                                }
                            }
                            .padding(8)
                            .background(AppColors.cardBackgroundSubtle(colorScheme))
                            .cornerRadius(8)
                        }
                    }
                    .padding(4)
                }
                .frame(minHeight: 52, maxHeight: 300)
            }

            Button {
                pickFolder()
            } label: {
                Label(loc.localized("wizard.addFolder"), systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            if wizard.libraryFolders.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                    Text("wizard.addFolderLater")
                        .font(.callout)
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                }
            }
        }
    }

    private func autoSelectRegion(for language: String) {
        switch language.lowercased() {
        case "en": wizard.selectedRegion = .northAmerica
        case "es": wizard.selectedRegion = .spain
        case "pt": wizard.selectedRegion = .brazil
        default: wizard.selectedRegion = .northAmerica
        }
    }

    private func boxArtSample(for region: EmulatorLanguage) -> NSImage? {
        let name: String
        switch region {
        case .northAmerica, .world: name = "zelda_oot_usa"
        case .japan: name = "zelda_oot_japan"
        case .europe: name = "zelda_oot_europe"
        case .brazil: name = "zelda_oot_europe"
        case .spain: name = "zelda_oot_europe"
        }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }

    /// Pre-bundled per-region masks (alpha channel: opaque where the region is)
    /// for the sample box art, generated offline via the BoxArtLayers
    /// decomposer and shipped in `Resources/BoxArtSamples/`. The wizard never
    /// generates masks at runtime — it loads these built-in assets so the live
    /// preview matches how a real card foils (sky foils heavily, title/chrome
    /// subtly, hero stays crisp).
    private func maskSet(for region: EmulatorLanguage) -> HoloMaskSet? {
        let name: String
        switch region {
        case .northAmerica, .world: name = "zelda_oot_usa"
        case .japan: name = "zelda_oot_japan"
        case .europe, .brazil, .spain: name = "zelda_oot_europe"
        }
        func load(_ role: String) -> NSImage? {
            guard let url = Bundle.main.url(forResource: "\(name)_\(role)", withExtension: "png") else {
                return nil
            }
            return NSImage(contentsOf: url)
        }
        let set = HoloMaskSet(
            hero: load("hero"),
            title: load("title"),
            chrome: load("chrome"),
            background: load("background")
        )
        // Return nil only if nothing at all was bundled for this region, so the
        // caller can fall back to another region's set.
        if set.hero == nil, set.title == nil, set.chrome == nil, set.background == nil {
            return nil
        }
        return set
    }

    /// Returns a container size that matches the sample image's aspect ratio.
    /// US/EU are landscape (~1.4:1), Japan is portrait (~0.73:1).
    private func previewContainerSize(for region: EmulatorLanguage, image: NSImage) -> CGSize {
        let aspect = image.size.width / image.size.height
        let baseHeight: CGFloat = 200
        if aspect > 1.0 {
            // Landscape (US, EU, Brazil, Spain) — wider container
            return CGSize(width: baseHeight * aspect, height: baseHeight)
        } else {
            // Portrait (Japan) — taller container
            return CGSize(width: baseHeight, height: baseHeight / aspect)
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = loc.localized("library.selectFolders")
        panel.prompt = loc.localized("wizard.addFoldersPrompt")
        if panel.runModal() == .OK {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let internalPrefix = appSupport.appendingPathComponent("TruchiEmu").path
            for url in panel.urls {
                if url.path.hasPrefix(internalPrefix) { continue }
                wizard.addLibraryFolder(url)
            }
        }
    }
}

// MARK: - Step 2: Look & Feel (Theme + Holo Masks)

extension SetupWizardView {
    private var stepLookAndFeel: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Theme
            VStack(alignment: .leading, spacing: 12) {
                Label(loc.localized("wizard.theme"), systemImage: "paintpalette")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 8) {
                    Text("wizard.themeDescription")
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                        .font(.callout)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(AccentColorTheme.allCases, id: \.self) { theme in
                                themeButton(theme)
                            }
                        }
                    }
                }
                .padding(.leading, 4)
            }

            Divider()

            // Holo Masks
            VStack(alignment: .leading, spacing: 12) {
                Label(loc.localized("wizard.holoMasks"), systemImage: "sparkles")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 8) {
                    Text("wizard.holoMasksDescription")
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                        .font(.callout)

                    Toggle(loc.localized("wizard.holoMasksToggle"), isOn: $wizard.generateHoloMasks)
                        .toggleStyle(.switch)
                        .tint(AppColors.brandAccentSecondary)

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundColor(AppColors.textTertiary(colorScheme))
                            .font(.callout)
                        Text("wizard.holoMasksWarning")
                            .foregroundColor(AppColors.textSecondary(colorScheme))
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background(AppColors.cardBackgroundSubtle(colorScheme))
                    .cornerRadius(8)

                    // Live preview using the box art for the user's chosen region.
                    if let previewImage = boxArtSample(for: wizard.selectedRegion)
                        ?? boxArtSample(for: .northAmerica) {
                        let previewSize = previewContainerSize(for: wizard.selectedRegion, image: previewImage)
                        HoloPreviewCard(
                            image: previewImage,
                            masks: maskSet(for: wizard.selectedRegion)
                                ?? maskSet(for: .northAmerica)
                        )
                        .frame(width: previewSize.width, height: previewSize.height)
                        .cornerRadius(8)
                        .shadow(color: Color.black.opacity(0.2), radius: 6, y: 3)
                    }
                }
                .padding(.leading, 4)
            }
        }
    }

    private func themeButton(_ theme: AccentColorTheme) -> some View {
        let isSelected = wizard.selectedTheme == theme
        return Button {
            wizard.selectedTheme = theme
        } label: {
            VStack(spacing: 4) {
                Image(theme.iconAssetName)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 40, height: 40)
                Text(theme.displayName)
                    .font(.system(size: 9))
                    .lineLimit(1)
                    .foregroundColor(isSelected ? AppColors.brandAccent : (themeHover == theme ? AppColors.brandAccent : .primary))
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? AppColors.accentBackground(colorScheme) : (themeHover == theme ? AppColors.accentBackground(colorScheme).opacity(0.5) : AppColors.cardBackgroundSubtle(colorScheme)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? AppColors.brandAccent : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .onHover { themeHover = $0 ? theme : nil }
    }

}

// MARK: - Step 3: Feature Catalog (checklist of optional features)

extension SetupWizardView {
    private var stepFeatureCatalog: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Text("wizard.featureCatalog.title")
                    .font(.title3)
                    .fontWeight(.semibold)
                Text("wizard.featureCatalog.description")
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .font(.callout)
            }

            VStack(alignment: .leading, spacing: 16) {
                featureRow(
                    icon: "trophy",
                    title: loc.localized("wizard.feature.achievements"),
                    description: loc.localized("wizard.feature.achievementsDesc"),
                    isOn: $wizard.featureRetroAchievements
                )

                Divider()

                featureRow(
                    icon: "antenna.radiowaves.left.and.right",
                    title: loc.localized("wizard.feature.streaming"),
                    description: loc.localized("wizard.feature.streamingDesc"),
                    isOn: $wizard.featureStreaming
                )

                Divider()

                featureRow(
                    icon: "wand.and.stars",
                    title: loc.localized("wizard.feature.cheats"),
                    description: loc.localized("wizard.feature.cheatsDesc"),
                    isOn: $wizard.featureCheats
                )

                if wizard.featureCheats {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle")
                            .frame(width: 24)
                            .foregroundColor(AppColors.textSecondary(colorScheme))
                        Toggle(isOn: $wizard.featureCheatsDownload) {
                            Text(loc.localized("wizard.cheatsDetail"))
                                .font(.caption)
                        }
                        .toggleStyle(.switch)
                        .tint(AppColors.brandAccentSecondary)
                        Spacer()
                    }
                    .padding(.leading, 8)
                }

                Divider()

                featureRow(
                    icon: "rectangle.on.rectangle",
                    title: loc.localized("wizard.feature.bezels"),
                    description: loc.localized("wizard.feature.bezelsDesc"),
                    isOn: $wizard.downloadBezels
                )

                if wizard.downloadBezels {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle")
                            .frame(width: 24)
                            .foregroundColor(AppColors.textSecondary(colorScheme))
                        Text(loc.localized("wizard.downloadBezelsToggle"))
                            .font(.caption)
                        Spacer()
                    }
                    .padding(.leading, 8)
                }

                Divider()

                featureRow(
                    icon: "books.vertical",
                    title: loc.localized("wizard.feature.launchbox"),
                    description: loc.localized("wizard.feature.launchboxDesc"),
                    isOn: $wizard.featureLaunchBox
                )

                Divider()

                featureRow(
                    icon: "clock.arrow.circlepath",
                    title: loc.localized("wizard.feature.timeMachine"),
                    description: loc.localized("wizard.feature.timeMachineDesc"),
                    isOn: $wizard.featureTimeMachine
                )

                Divider()

                // Accessibility row with inline action button instead of a toggle
                HStack(spacing: 12) {
                    Image(systemName: "keyboard")
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loc.localized("wizard.feature.accessibility"))
                            .fontWeight(.medium)
                        Text(loc.localized("wizard.feature.accessibilityDesc"))
                            .foregroundColor(AppColors.textSecondary(colorScheme))
                            .font(.callout)
                    }
                    Spacer()
                    if wizard.hasAccessibilityPermissions {
                        Label(loc.localized("wizard.accessibility.granted"), systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundColor(AppColors.success(colorScheme))
                    } else {
                        Button(loc.localized("wizard.accessibility.prompt")) {
                            wizard.requestAccessibilityPermission()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    /// Each feature row uses the same horizontal layout: fixed-width icon + (title, description) +
    /// spacer + trailing toggle. The toggle's `.labelsHidden()`-style placement on the right of an
    /// `HStack` keeps every toggle switch vertically aligned.
    private func featureRow(icon: String, title: String, description: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .frame(width: 24)
                .foregroundColor(.primary)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .fontWeight(.medium)
                Text(description)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(AppColors.brandAccentSecondary)
        }
        .padding(.leading, 8)
    }
}


// MARK: - Step 4: RetroAchievements Setup (conditional)

extension SetupWizardView {
    private var stepAchievementsSetup: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Label(loc.localized("retroAchievements.title"), systemImage: "trophy")
                    .font(.headline)

                Text("wizard.retroAchievementsDescription")
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .font(.callout)
            }

            VStack(spacing: 8) {
                TextField(loc.localized("retroAchievements.username"), text: $wizard.achievementsUsername)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()

                SecureField(loc.localized("retroAchievements.password"), text: $wizard.achievementsPassword)
                    .textFieldStyle(.roundedBorder)

                SecureField(loc.localized("retroAchievements.webApiKey"), text: $wizard.achievementsWebApiKey)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }
            .padding(12)
            .background(AppColors.cardBackgroundSubtle(colorScheme))
            .cornerRadius(8)

            HStack(spacing: 12) {
                Button(action: testRAConnection) {
                    if isRALoggingIn {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(loc.localized("wizard.ra.testConnection"))
                    }
                }
                .buttonStyle(.bordered)
                .disabled(wizard.achievementsUsername.isEmpty || wizard.achievementsWebApiKey.isEmpty || isRALoggingIn)

                Link(loc.localized("retroAchievements.findYourKeyAt"), destination: URL(string: "https://retroachievements.org/controlpanel.php")!)
                    .font(.callout)
                    .foregroundColor(AppColors.brandAccent)

                Spacer()

                if raLoginSuccess {
                    Label(loc.localized("wizard.ra.connected"), systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(AppColors.success(colorScheme))
                }
            }

            if let error = raLoginError {
                Label(raErrorMessage(error), systemImage: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(AppColors.error(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                if let url = error.helpURL {
                    SettingsActionButton(loc.localized("ra.error.openSettings")) {
                        NSWorkspace.shared.open(url)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Label(loc.localized("retroAchievements.hardcoreMode"), systemImage: "shield.lefthalf.filled")
                    .font(.headline)

                Toggle(loc.localized("retroAchievements.hardcoreMode"), isOn: $wizard.achievementsHardcore)
                    .toggleStyle(.switch)
                    .tint(AppColors.brandAccentSecondary)

                Text(loc.localized("retroAchievements.hardcoreModeDescription"))
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .font(.callout)
            }
        }
    }

    private func testRAConnection() {
        Task {
            isRALoggingIn = true
            raLoginError = nil
            raLoginSuccess = false
            do {
                try await RetroAchievementsService.shared.loginWithWebApiKey(
                    username: wizard.achievementsUsername,
                    webApiKey: wizard.achievementsWebApiKey,
                    password: wizard.achievementsPassword
                )
                raLoginSuccess = true
            } catch {
                if let raError = error as? RAError {
                    raLoginError = raError
                } else {
                    raLoginError = .loginFailed(error.localizedDescription)
                }
            }
            isRALoggingIn = false
        }
    }

    private func raErrorMessage(_ error: RAError) -> String {
        let key: String
        switch error {
        case .apiKeyMissing: key = "ra.error.apiKeyMissing"
        case .networkUnreachable: key = "ra.error.networkUnreachable"
        case .networkTimeout: key = "ra.error.networkTimeout"
        case .serverError: key = "ra.error.serverError"
        case .unknownUser: key = "ra.error.unknownUser"
        case .invalidApiKey: key = "ra.error.invalidApiKey"
        case .wrongPassword: key = "ra.error.wrongPassword"
        case .accountLocked: key = "ra.error.accountLocked"
        case .loginFailed: key = "ra.error.loginFailed"
        case .gameNotFound: key = "ra.error.gameNotFound"
        case .invalidHash: key = "ra.error.invalidHash"
        }
        let translated = loc.localized(key)
        if translated == key, case .loginFailed(let msg) = error {
            return loc.localized("ra.error.loginFailedWithMessage", msg)
        }
        if translated == key, case .serverError(let code) = error {
            return String(format: loc.localized("ra.error.serverErrorWithCode"), code)
        }
        return translated
    }
}

// MARK: - Step 5: Streaming Setup (conditional)

extension SetupWizardView {
    private var stepStreamingSetup: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Label(loc.localized("wizard.stream.title"), systemImage: "antenna.radiowaves.left.and.right")
                    .font(.headline)

                Text("wizard.stream.description")
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .font(.callout)
            }

            Toggle(loc.localized("wizard.stream.enable"), isOn: $wizard.streamingEnabled)
                .toggleStyle(.switch)
                .tint(AppColors.brandAccentSecondary)

            if wizard.streamingEnabled {
                VStack(alignment: .leading, spacing: 16) {
                    // Destination
                    VStack(alignment: .leading, spacing: 8) {
                        Text(loc.localized("wizard.stream.destination"))
                            .font(.callout)
                            .fontWeight(.medium)
                        Picker(loc.localized("wizard.stream.destination"), selection: $wizard.streamingDestination) {
                            ForEach([StreamingMode.twitch, .youtube, .custom], id: \.self) { mode in
                                Text(streamingModeLabel(for: mode))
                                    .tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    // Stream key
                    VStack(alignment: .leading, spacing: 8) {
                        Text(loc.localized("wizard.stream.streamKey"))
                            .font(.callout)
                            .fontWeight(.medium)
                        SecureField(loc.localized("wizard.stream.streamKeyPlaceholder"),
                                    text: Binding<String>(
                                        get: { wizard.streamingStreamKey },
                                        set: { wizard.streamingStreamKey = $0 }
                                    ))
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                        HStack(spacing: 6) {
                            Text(streamKeyHint)
                                .font(.caption)
                                .foregroundColor(AppColors.textSecondary(colorScheme))
                            if let url = streamKeyLinkURL {
                                Link(streamKeyLinkLabel, destination: url)
                                    .font(.caption)
                                    .foregroundColor(AppColors.brandAccent)
                            }
                        }
                    }

                    // Quality
                    VStack(alignment: .leading, spacing: 8) {
                        Text(loc.localized("wizard.stream.quality"))
                            .font(.callout)
                            .fontWeight(.medium)
                        Picker(loc.localized("wizard.stream.quality"), selection: $wizard.streamingQuality) {
                            ForEach([RecordingQuality.low, .medium, .high], id: \.self) { q in
                                Text(recordingQualityLabel(for: q))
                                    .tag(q)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }
                .padding(12)
                .background(AppColors.cardBackgroundSubtle(colorScheme))
                .cornerRadius(8)
            }
        }
    }

    private func streamingModeLabel(for mode: StreamingMode) -> String {
        switch mode {
        case .twitch: return "Twitch"
        case .youtube: return "YouTube"
        case .custom: return loc.localized("wizard.stream.custom")
        case .localFile: return loc.localized("settings.streaming.localFile")
        }
    }

    private var streamKeyHint: String {
        switch wizard.streamingDestination {
        case .twitch: return loc.localized("wizard.stream.keyHint.twitch")
        case .youtube: return loc.localized("wizard.stream.keyHint.youtube")
        case .custom: return loc.localized("wizard.stream.keyHint.custom")
        case .localFile: return ""
        }
    }

    private var streamKeyLinkURL: URL? {
        switch wizard.streamingDestination {
        case .twitch:  return URL(string: "https://dashboard.twitch.tv/u/__username__/settings/stream")
        case .youtube: return URL(string: "https://studio.youtube.com/channel/UC/live_streaming")
        case .custom:  return nil
        case .localFile: return nil
        }
    }

    private var streamKeyLinkLabel: String {
        switch wizard.streamingDestination {
        case .twitch:  return loc.localized("wizard.stream.openDashboard")
        case .youtube: return loc.localized("wizard.stream.openStudio")
        case .custom, .localFile: return ""
        }
    }

    private func recordingQualityLabel(for q: RecordingQuality) -> String {
        switch q {
        case .low: return loc.localized("wizard.stream.quality.low")
        case .medium: return loc.localized("wizard.stream.quality.medium")
        case .high: return loc.localized("wizard.stream.quality.high")
        case .lossless: return loc.localized("wizard.stream.quality.lossless")
        }
    }
}

// MARK: - Step 6: Metadata Sources

extension SetupWizardView {
    private var stepMetadataSources: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Label(loc.localized("wizard.metadataSources.title"), systemImage: "server.rack")
                    .font(.headline)

                Text("wizard.metadataSources.description")
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .font(.callout)
            }

            VStack(alignment: .leading, spacing: 16) {
                MetadataSourceRowView(
                    source: .screenScraper,
                    title: loc.localized("metadata.source.screenScraper"),
                    icon: "antenna.radiowaves.left.and.right",
                    isOn: $wizard.metadataScreenScraperEnabled,
                    input: MetadataKeyTestInput(screenScraperAccount: wizard.metadataScreenScraperAccount,
                                               screenScraperPassword: wizard.metadataScreenScraperPassword),
                    save: { wizard.saveMetadataKeys() }
                ) {
                    TextField(loc.localized("metadata.source.screenScraperAccount"),
                              text: $wizard.metadataScreenScraperAccount)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                    SecureField(loc.localized("metadata.source.screenScraperPassword"),
                                text: $wizard.metadataScreenScraperPassword)
                        .textFieldStyle(.roundedBorder)
                }

                Divider()

                MetadataSourceRowView(
                    source: .igdb,
                    title: loc.localized("metadata.source.igdb"),
                    icon: "gamecontroller",
                    isOn: $wizard.metadataIGDBEnabled,
                    input: MetadataKeyTestInput(igdbClientID: wizard.metadataIGDBClientID,
                                               igdbClientSecret: wizard.metadataIGDBClientSecret),
                    save: { wizard.saveMetadataKeys() }
                ) {
                    TextField(loc.localized("metadata.source.igdbClientID"),
                              text: $wizard.metadataIGDBClientID)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                    SecureField(loc.localized("metadata.source.igdbClientSecret"),
                                text: $wizard.metadataIGDBClientSecret)
                        .textFieldStyle(.roundedBorder)
                }

                Divider()

                MetadataSourceRowView(
                    source: .theGamesDB,
                    title: loc.localized("metadata.source.theGamesDB"),
                    icon: "square.grid.2x2",
                    isOn: $wizard.metadataTheGamesDBEnabled,
                    input: MetadataKeyTestInput(theGamesDBKey: wizard.metadataTheGamesDBKey),
                    save: { wizard.saveMetadataKeys() }
                ) {
                    SecureField(loc.localized("metadata.source.theGamesDBKey"),
                                text: $wizard.metadataTheGamesDBKey)
                        .textFieldStyle(.roundedBorder)
                }

                Divider()

                MetadataSourceRowView(
                    source: .mobyGames,
                    title: loc.localized("metadata.source.mobyGames"),
                    icon: "shippingbox",
                    isOn: $wizard.metadataMobyGamesEnabled,
                    input: MetadataKeyTestInput(mobyGamesKey: wizard.metadataMobyGamesKey),
                    save: { wizard.saveMetadataKeys() }
                ) {
                    SecureField(loc.localized("metadata.source.mobyGamesKey"),
                                text: $wizard.metadataMobyGamesKey)
                        .textFieldStyle(.roundedBorder)
                }

                Divider()

                MetadataSourceRowView(
                    source: .wikidata,
                    title: loc.localized("metadata.source.wikidata"),
                    icon: "globe",
                    isOn: $wizard.metadataWikidataEnabled
                ) {
                    Text(loc.localized("metadata.source.wikidataNote"))
                        .font(.caption)
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                }

                Divider()

                MetadataSourceRowView(
                    source: .retroAchievements,
                    title: loc.localized("metadata.source.retroAchievements"),
                    icon: "trophy",
                    input: MetadataKeyTestInput(retroAchievementsUsername: wizard.achievementsUsername,
                                               retroAchievementsWebAPIKey: wizard.achievementsWebApiKey)
                ) {
                    Text(loc.localized("metadata.source.retroAchievementsNote"))
                        .font(.caption)
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                }

                Divider()

                MetadataSourceRowView(
                    source: .launchbox,
                    title: loc.localized("metadata.source.launchbox"),
                    icon: "archivebox"
                ) {
                    EmptyView()
                }

                Divider()

                MetadataSourceRowView(
                    source: .libretro,
                    title: loc.localized("metadata.source.libretro"),
                    icon: "cylinder.split.1x2"
                ) {
                    EmptyView()
                }

                Divider()

                MetadataSourceRowView(
                    source: .mame,
                    title: loc.localized("metadata.source.mame"),
                    icon: "arcade"
                ) {
                    EmptyView()
                }
            }
            .padding(12)
            .background(AppColors.cardBackgroundSubtle(colorScheme))
            .cornerRadius(8)

            Text("wizard.metadataSources.note")
                .font(.caption)
                .foregroundColor(AppColors.textSecondary(colorScheme))
        }
    }
}

// MARK: - Step 7: Completion

extension SetupWizardView {
    private var stepCompletion: some View {
        VStack(spacing: 24) {
Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 56))
            .foregroundColor(AppColors.success(colorScheme))

            Text("wizard.allSet")
                .font(.title)
                .fontWeight(.bold)

Text("wizard.completionDescription")
            .multilineTextAlignment(.center)
            .foregroundColor(AppColors.textSecondary(colorScheme))

            // Summary of configured features
            if !wizard.enabledFeaturesSummary.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(loc.localized("wizard.summary.title"))
                        .font(.callout)
                        .fontWeight(.semibold)
                    ForEach(wizard.enabledFeaturesSummary, id: \.self) { key in
                        Label(loc.localized(key), systemImage: "checkmark")
                            .font(.callout)
                            .foregroundColor(AppColors.brandAccent)
                    }
                }
                .padding(12)
                .background(AppColors.cardBackgroundSubtle(colorScheme))
                .cornerRadius(8)
            }

            if !wizard.allDetectedGames.isEmpty && library.roms.isEmpty {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
Text(String(format: loc.localized("wizard.scanningFolders"), wizard.libraryFolders.count))
                    .font(.callout)
                    .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                }
            } else if library.roms.isEmpty && !wizard.libraryFolders.isEmpty {
                ProgressView()
                    .controlSize(.small)
                Text("wizard.scanningForGames")
                    .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
            } else if library.roms.isEmpty {
                VStack(spacing: 8) {
Image(systemName: "tray")
                    .font(.system(size: 32))
                    .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                Text("wizard.noGamesDetected")
                    .font(.callout)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                Text("wizard.addFolderLater")
                    .font(.caption)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                }
            } else {
                VStack(spacing: 8) {
                    HStack {
                        Label(String(format: loc.localized("wizard.gamesDetected"), library.roms.count), systemImage: "gamecontroller")
                            .font(.callout)
                        Spacer()
                    }
                }
            }
        }
        .task {
            if !library.roms.isEmpty {
                wizard.updateDetectedGames(from: library.roms)
            }
        }
        .onChange(of: library.lastChangeDate) { _, _ in
            if !library.roms.isEmpty {
                Task { wizard.updateDetectedGames(from: library.roms) }
            }
        }
    }
}

// MARK: - Language Helpers

extension SetupWizardView {
    private func languageDisplayName(for lang: String) -> String {
        switch lang.lowercased() {
        case "en": return "English"
        case "es": return "Español"
        case "pt": return "Português"
        default: return lang.uppercased()
        }
    }

    private func languageFlag(for lang: String) -> String {
        switch lang.lowercased() {
        case "en": return "🇺🇸"
        case "es": return "🇦🇷"
        case "pt": return "🇧🇷"
        default: return "🌐"
        }
    }
}
