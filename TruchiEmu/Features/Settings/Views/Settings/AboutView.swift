import SwiftUI
// MARK: - About
struct AboutView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var expandedSections: Set<String> = []
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var updateService = AppUpdateService.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @State private var showChangelog = false
    @State private var showWhatsNew = false
    @State private var isCheckingUpdates = false
    @State private var upToDateMessage: String?
    @State private var healthReport: AppUpdateService.UpdateHealthReport?
    @State private var showHealthSheet = false
    @State private var healthMessage: String?
    @Binding var focusedSectionID: String?
    @Binding var scopedSectionID: String?

    private let checkForUpdatesFromMenu = NotificationCenter.default.publisher(for: .checkForUpdatesFromMenu)
    private let showWhatsNewFromMenu = NotificationCenter.default.publisher(for: .showWhatsNewFromMenu)
    private let showChangelogFromMenu = NotificationCenter.default.publisher(for: .showChangelogFromMenu)

    init(focusedSectionID: Binding<String?> = .constant(nil),
    scopedSectionID: Binding<String?> = .constant(nil)) {
        self._focusedSectionID = focusedSectionID
        self._scopedSectionID = scopedSectionID
    }
    
    var body: some View {

        ScrollView {
    VStack(spacing: AppSpacing.xl3) {
        // App Identity
            VStack(spacing: AppSpacing.lg) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 96, height: 96)
                    Text(loc.localized("about.appName"))
                        .font(.largeTitle.weight(.bold))
    Text(loc.localized("about.tagline"))
      .foregroundStyle(AppColors.textSecondary(colorScheme))
        }
        .padding(.top, AppSpacing.xl2)

        Divider()

        // Version & Updates
        VStack(alignment: .leading, spacing: AppSpacing.lg) {
            HStack {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("TruchiEmu")
                        .font(.subheadline.weight(.semibold))
                    Text("v\(AppVersion.current) (Build \(AppVersion.build))")
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }
                Spacer()

                HStack(spacing: AppSpacing.sm) {
                    SettingsActionButton(loc.localized("update.whatsNew"), systemImage: "doc.text") {
                        showWhatsNew = true
                    }
                    .popover(isPresented: $showWhatsNew) { WhatsNewView()
                        .gamepadDismissable { showWhatsNew = false }
                    }

                    SettingsActionButton(loc.localized("update.changelog"), systemImage: "list.bullet.rectangle") {
                        showChangelog = true
                    }
                    .popover(isPresented: $showChangelog) { ChangelogView()
                        .gamepadDismissable { showChangelog = false }
                    }

        if isCheckingUpdates {
            ProgressView()
                .controlSize(.small)
        } else {
            SettingsActionButton(loc.localized("update.checkForUpdates"), systemImage: "arrow.triangle.2.circlepath") {
                Task {
                    isCheckingUpdates = true
                    upToDateMessage = nil
                    let _ = await updateService.checkForUpdates()
                    if !updateService.updateAvailable {
                        let latest = updateService.allReleases
                            .filter { !$0.isPrerelease }
                            .max(by: { AppVersion.compare($0.version, $1.version) == .orderedAscending })?
                            .version ?? AppVersion.current
                        upToDateMessage = loc.localized("update.upToDate") + " " + loc.localized("update.currentLabel") + " v\(AppVersion.current), " + loc.localized("update.latestLabel") + " v\(latest)"
                    }
                    isCheckingUpdates = false
                }
            }
        }
                }
            }

        if let release = updateService.latestRelease, updateService.updateAvailable {
            UpdateAvailableView(release: release)
        } else if let message = upToDateMessage {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(AppColors.textSecondary(colorScheme))
            }
        } else if let lastCheck = updateService.lastCheckDate, !isCheckingUpdates {
            Text(loc.localized("update.lastChecked") + " " + lastCheck.formatted(.relative(presentation: .named)))
                .font(.caption2)
                .foregroundStyle(AppColors.textTertiary(colorScheme))
        } else if !isCheckingUpdates {
            Link(destination: URL(string: "https://github.com/JuanchoGithub/truchiemu/releases")!) {
                Label(loc.localized("update.checkManually"), systemImage: "safari")
                    .font(.caption)
                    .foregroundStyle(AppColors.brandAccent)
            }
        }

        HStack(spacing: AppSpacing.sm) {
            SettingsActionButton(loc.localized("update.recovery.checkHealth"), systemImage: "wrench.and.screwdriver") {
                let report = AppUpdateService.shared.detectUpdateHealth()
                if report.needsAttention {
                    healthReport = report
                    healthMessage = nil
                    showHealthSheet = true
                } else {
                    healthMessage = loc.localized("update.recovery.healthy")
                }
            }
            if let health = healthMessage {
                HStack(spacing: AppSpacing.xs) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(health)
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }
            }
        }
        .sheet(isPresented: $showHealthSheet) {
            if let report = healthReport {
                RecoveryPromptView(report: report) {
                    showHealthSheet = false
                }
            }
        }

        HStack(spacing: AppSpacing.lg) {
            Link(destination: URL(string: "https://github.com/JuanchoGithub/truchiemu")!) {
                Label(loc.localized("about.github"), systemImage: "link")
                    .font(.caption)
            }
            Link(destination: URL(string: "https://juanchogithub.github.io/truchiemu")!) {
                Label(loc.localized("about.documentation"), systemImage: "book")
                    .font(.caption)
            }
        }
        }

        Divider()
                
                // Third-Party Dependencies
                VStack(alignment: .leading, spacing: AppSpacing.xl) {
                    Text(loc.localized("about.thirdPartySoftware"))
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    
                    // --- Core Engine ---
                    DependencySection(
                        title: loc.localized("about.emulationCores"),
                        isExpanded: Binding(
                            get: { expandedSections.contains("cores") },
                            set: { if $0 { expandedSections.insert("cores") } else { expandedSections.remove("cores") } }
                        )
                    ) {
                        DependencyGroup(
                            name: "RetroArch / libretro",
                            url: "https://libretro.com",
                            license: "GPL-3.0",
                            licenseURL: "https://github.com/libretro/RetroArch/blob/master/COPYING",
                            description: "libretro API — the universal emulation interface that enables cores to run within any compatible frontend."
                        )
                        
                        Divider()
                        
                        DependencyGroup(
                            name: "Nestopia (NES core)",
                            url: "https://github.com/libretro/nestopia-libretro",
                            license: "GPL-2.0-or-later",
                            licenseURL: "https://github.com/libretro/nestopia-libretro/blob/master/COPYING",
                            description: "Cycle-accurate NES/Famicom emulator with libretro interface. Based on the Nestopia JG fork by Rupert Carmichael."
                        )
                        
                        Divider()
                        
                        DependencyGroup(
                            name: "Snes9x (SNES core)",
                            url: "https://www.snes9x.com",
                            license: "Non-Commercial Freeware",
                            licenseURL: "https://github.com/libretro/snes9x/blob/master/LICENSE",
                            description: "Portable Super Nintendo Entertainment System emulator. Licensed for non-commercial personal use only. Commercial use requires explicit permission from the copyright holders."
                        )
                        
                        Divider()
                        
                        DependencyGroup(
                            name: "Mupen64Plus-Next (N64 core)",
                            url: "https://github.com/libretro/mupen64plus-libretro-nx",
                            license: "GPL-2.0",
                            licenseURL: "https://github.com/libretro/mupen64plus-libretro-nx/blob/develop/LICENSE",
                            description: "N64 emulation library for the libretro API, based on Mupen64Plus. Incorporates GLideN64, cxd4, parallel-rsp, and angrylion-rdp-plus."
                        )
                        
                        Divider()
                        
      Text(loc.localized("about.additionalCoresNote"))
        .foregroundStyle(AppColors.textSecondary(colorScheme))
        .font(.caption)
                    }
                    
                    // --- Databases & Content ---
                    DependencySection(
                        title: loc.localized("about.gameDatabases"),
                        isExpanded: Binding(
                            get: { expandedSections.contains("databases") },
                            set: { if $0 { expandedSections.insert("databases") } else { expandedSections.remove("databases") } }
                        )
                    ) {
                        DependencyGroup(
                            name: "libretro database",
                            url: "https://github.com/libretro/libretro-database",
                            license: "CC-BY-SA-4.0",
                            licenseURL: "https://github.com/libretro/libretro-database/blob/master/LICENSE",
                            description: "Cheat code files, game metadata (ROM scanning, naming, thumbnails), and content data files used for game identification and library management. Contains data imported from No-Intro, Redump, TOSEC, GameTDB, MAME, and community contributions."
                        )
                        
                        Divider()
                        
                        DependencyGroup(
                            name: "Game Database (No-Intro, Redump, TOSEC)",
                            url: "https://www.no-intro.org",
                            license: "Various",
                            licenseURL: nil,
                            description: "Third-party ROM databases (No-Intro, Redump, TOSEC) included in the libretro database for game identification and naming. Each maintains its own licensing terms."
                        )
                    }
                    
                    // --- Bezel Project ---
                    DependencySection(
                        title: loc.localized("about.visualOverlays"),
                        isExpanded: Binding(
                            get: { expandedSections.contains("bezels") },
                            set: { if $0 { expandedSections.insert("bezels") } else { expandedSections.remove("bezels") } }
                        )
                    ) {
                        DependencyGroup(
                            name: "The Bezel Project",
                            url: "https://github.com/thebezelproject",
                            license: "Various (per-repository)",
                            licenseURL: nil,
                            description: "Community-created PNG bezel overlays for retro gaming systems. Bezels are provided per-system and cover a vast library of games."
                        )

                        Divider()

                        DependencyGroup(
                            name: "GOROman/famicom-rf-hackrf-decoder",
                            url: "https://github.com/GOROman/famicom-rf-hackrf-decoder",
                            license: "MIT",
                            licenseURL: "https://github.com/GOROman/famicom-rf-hackrf-decoder/blob/main/LICENSE",
                            description: "Source of the DSP and visual pipeline (antenna static, off-tune interference, NTSC composite decode, RF ghosting, CRT scanlines) that powers the Famicom RF shader in TruchiEmu."
                        )

                        Divider()

                        DependencyGroup(
                            name: "CRTSim by J. Kyle Pittman (Minor Key Games)",
                            url: "https://github.com/MinorKeyGames/CRTSim",
                            license: "CC0-1.0",
                            licenseURL: "https://creativecommons.org/publicdomain/zero/1.0/",
                            description: "Reference CRT simulation from Super Win the Game and Gunmetal Arcadia (also released as SuperCRT on itch.io). Ported to Metal as the CRT Pittman shader and 3D cabinet in TruchiEmu."
                        )

                        Divider()

                        DependencyGroup(
                            name: "crt-shader by Brooklyn (OutThisLife)",
                            url: "https://crt-shader.vercel.app",
                            license: "MIT",
                            licenseURL: "https://github.com/OutThisLife/crt-shader/blob/main/LICENSE",
                            description: "Multi-pass CRT reconstruction for WebGL, using horizontal beam spread, vertical beam and phosphor mask, and optics passes. Ported to Metal as the CRT Shader presets in TruchiEmu."
                        )

                        Divider()

                        DependencyGroup(
                            name: "CRT Emulation by Mattias (Shadertoy lsB3DV)",
                            url: "https://www.shadertoy.com/view/lsB3DV",
                            license: "Not specified",
                            licenseURL: nil,
                            description: "CRT emulation with curved screen geometry, crawling scanlines, per-channel chroma blur, vignette, and film grain. Source: libretro/glsl-shaders crt-mattias.glsl. Ported to Metal as the CRT Mattias shader in TruchiEmu."
                        )
                    }
                    
                    // --- Box Art ---
                    DependencySection(
                        title: loc.localized("about.boxArtThumbnails"),
                        isExpanded: Binding(
                            get: { expandedSections.contains("boxart") },
                            set: { if $0 { expandedSections.insert("boxart") } else { expandedSections.remove("boxart") } }
                        )
                    ) {
                        DependencyGroup(
                            name: "libretro thumbnails CDN",
                            url: "https://thumbnails.libretro.com",
                            license: "Various",
                            licenseURL: nil,
                            description: "Official libretro thumbnail hosting for box art, screenshots, and game media. Thumbnail filenames derived from the libretro database naming conventions."
                        )
                        
                        Divider()
                        
                        DependencyGroup(
                            name: "ScreenScraper",
                            url: "https://www.screenscraper.fr",
                            license: "CC-BY-NC-SA-4.0",
                            licenseURL: "https://www.screenscraper.fr",
                            description: "Optional fallback box art and metadata API. Media and data contributed by the ScreenScraper community. Licensed under Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International. Requires a free account for API access."
                        )                        
                        Divider()
                        
                        DependencyGroup(
                            name: "LaunchBox GamesDB",
                            url: "https://gamesdb.launchbox-app.com",
                            license: "Various",
                            licenseURL: nil,
                            description: "Game media and boxart database powering the LaunchBox and Big Box frontends. Used as an optional third-party fallback source for game artwork."
                        )
                    }
                    
                    // --- Iconography ---
                    DependencySection(
                        title: loc.localized("about.iconography"),
                        isExpanded: Binding(
                            get: { expandedSections.contains("iconography") },
                            set: { if $0 { expandedSections.insert("iconography") } else { expandedSections.remove("iconography") } }
                        )
                    ) {
                        DependencyGroup(
                            name: "game-icons.net",
                            url: "https://game-icons.net",
                            license: "CC BY 3.0",
                            licenseURL: "https://creativecommons.org/licenses/by/3.0/",
                            description: "Category and system icon library by Lorc, Delapouite and contributors: 4180 game-themed vector icons (vampires, castles, weapons, arcade, and more), bundled with the app."
                        )
                        DependencyGroup(
                            name: "RetroArch dot-art",
                            url: "https://github.com/libretro/retroarch-assets",
                            license: "CC BY 4.0",
                            licenseURL: "https://creativecommons.org/licenses/by/4.0/",
                            description: "Monochrome system icons from the RetroArch assets project, bundled as fallbacks for systems without a full-colour icon."
                        )
                    }

                    // --- RetroAchievements ---
                    DependencySection(
                        title: loc.localized("about.achievementTracking"),
                        isExpanded: Binding(
                            get: { expandedSections.contains("achievements") },
                            set: { if $0 { expandedSections.insert("achievements") } else { expandedSections.remove("achievements") } }
                        )
                    ) {
                        DependencyGroup(
                            name: "RetroAchievements",
                            url: "https://retroachievements.org",
                            license: "Proprietary — Service",
                            licenseURL: nil,
                            description: "Community-driven platform for retro gaming achievements. TruchiEmu integrates with the RetroAchievements API to display and track achievements. All achievement data, badges, and sets are the property of RetroAchievements and their contributors."
                        )
                    }
                    
                    Divider()
                    
                    // --- General Notes ---
VStack(alignment: .leading, spacing: AppSpacing.md) {
    Text(loc.localized("about.acknowledgment"))
    .font(.headline)
      Text(loc.localized("about.acknowledgmentDescription"))
.foregroundStyle(AppColors.textSecondary(colorScheme))
        .font(.callout)
    }
    .padding(.vertical, AppSpacing.xs)
                }
            }
        }
        .padding(AppSpacing.xl3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
        .onReceive(checkForUpdatesFromMenu) { _ in
            Task {
                isCheckingUpdates = true
                upToDateMessage = nil
                let _ = await updateService.checkForUpdates()
                if !updateService.updateAvailable {
                    let latest = updateService.allReleases
                        .filter { !$0.isPrerelease }
                        .max(by: { AppVersion.compare($0.version, $1.version) == .orderedAscending })?
                        .version ?? AppVersion.current
                    upToDateMessage = loc.localized("update.upToDate") + " " + loc.localized("update.currentLabel") + " v\(AppVersion.current), " + loc.localized("update.latestLabel") + " v\(latest)"
                }
                isCheckingUpdates = false
            }
        }
        .onReceive(showWhatsNewFromMenu) { _ in
            showWhatsNew = true
        }
        .onReceive(showChangelogFromMenu) { _ in
            showChangelog = true
        }
    }
}


// MARK: - Collapsible Dependency Section
struct DependencySection<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            }) {
                HStack {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption)
.foregroundStyle(AppColors.textSecondary(colorScheme))
                        .frame(width: AppSpacing.xl)
                    Text(title)
                        .font(.headline)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            
            if isExpanded {
        VStack(alignment: .leading, spacing: AppSpacing.lg) {
            content
        }
        .padding(.top, AppSpacing.md)
        .padding(.leading, AppSpacing.xl2)
                .transition(.opacity)
            }
        }
    }
}

// MARK: - Dependency Group (name + license + link)
struct DependencyGroup: View {
    let name: String
    let url: String
    let license: String
    let licenseURL: String?
    let description: String
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
                Text(name)
                    .font(.subheadline.weight(.medium))
                if let validURL = URL(string: url) {
                    Link(destination: validURL) {
                        Image(systemName: "link")
                            .font(.caption)
                    }
                }
            }
        HStack(spacing: AppSpacing.xs) {
            Text(loc.localized("about.license"))
                .foregroundStyle(AppColors.textSecondary(colorScheme))
                .font(.caption)
            Text(license)
                .font(.caption)
                .foregroundStyle(AppColors.brandAccent)
                if let licenseURL = licenseURL, let url = URL(string: licenseURL) {
                    Link(destination: url) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.caption)
                    }
                    .help(loc.localized("about.viewFullLicense"))
                }
            }
        Text(description)
            .foregroundStyle(AppColors.textSecondary(colorScheme))
            .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
