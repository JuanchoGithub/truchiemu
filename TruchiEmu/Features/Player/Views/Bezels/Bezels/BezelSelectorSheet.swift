import SwiftUI

struct BezelSelectorSheet: View {
    let rom: ROM
    let systemID: String
    let onBezelSelected: ((String) -> Void)?
    let onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: ROMLibrary
    
    @StateObject private var bezelManager = BezelManager.shared
    @StateObject private var apiService = BezelAPIService.shared
    @StateObject private var storageManager = BezelStorageManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    
    @State private var searchQuery = ""
    @State private var localBezels: [BezelStorageManager.LocalBezelInfo] = []
    @State private var remoteBezels: [BezelEntry] = []
    @State private var isLoadingLocal = false
    @State private var isLoadingRemote = false
    @State private var isDownloading = false
    @State private var downloadProgress: Double = 0
    @State private var downloadingBezelID: String? = nil
    @State private var selectedLocalEntry: BezelStorageManager.LocalBezelInfo?
    @State private var selectedRemoteEntry: BezelEntry?
    @State private var errorMessage: String?
    @State private var showFilePicker = false
    @State private var activeTab: BezelTab = .local

    @StateObject private var navContext = GamepadCustomNavContext()
    @State private var focusedKey: String?
    @State private var showControllerActions = false

    private enum FocusKey {
        static let tabs = "tabs"
        static let clearSearch = "clearSearch"
        static let retry = "retry"
        static let previewAction = "previewAction"
        static let toolbarCancel = "toolbarCancel"
        static let toolbarMenu = "toolbarMenu"
        static let actionImport = "actionImport"
        static let actionClear = "actionClear"
        static let actionDisable = "actionDisable"
        static let actionCancel = "actionCancel"

        static func local(_ id: String) -> String { "local:\(id)" }
        static func remote(_ id: String) -> String { "remote:\(id)" }
    }
    
    enum BezelTab: String, Identifiable, CaseIterable, Hashable {
        case local = "Local Bezels"
        case online = "Search Online"
        
        var id: String { rawValue }
    }
    
    // Filtered local bezels based on search (fuzzy word-level matching)
    var filteredLocalBezels: [BezelStorageManager.LocalBezelInfo] {
        guard !searchQuery.isEmpty else { return localBezels }
        return localBezels.filter { entry in
            let displayName = entry.id.replacingOccurrences(of: "_", with: " ")
            return matchesFuzzy(searchQuery, against: displayName) ||
                   matchesFuzzy(searchQuery, against: entry.id)
        }
    }
    
    // Filtered remote bezels based on search (fuzzy word-level matching)
    var filteredRemoteBezels: [BezelEntry] {
        guard !searchQuery.isEmpty else { return remoteBezels }
        return remoteBezels.filter { entry in
            matchesFuzzy(searchQuery, against: entry.displayName) ||
            matchesFuzzy(searchQuery, against: entry.id)
        }
    }
    
    // Fuzzy match: all words in the query must appear somewhere in the text.
    // E.g., "mario 3" matches "Super Mario Bros. 3" because both "mario" and "3" are found.
    private func matchesFuzzy(_ query: String, against text: String) -> Bool {
        let words = query.lowercased().split(separator: " ").map { String($0) }
        let lowerText = text.lowercased()
        return words.allSatisfy { lowerText.contains($0) }
    }
    
    var body: some View {
        NavigationStack {
            HSplitView {
                // Left: List of bezels
                VStack(spacing: 0) {
                    // Tab picker
                    Picker(loc.localized("bezel.view"), selection: $activeTab) {
                        Text("\(loc.localized("bezel.localBezelsCount")) (\(localBezels.count))")
                            .tag(BezelTab.local)
                        Text("\(loc.localized("bezel.searchOnlineCount")) (\(remoteBezels.count))")
                            .tag(BezelTab.online)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.top, 8)
                    .overlay {
                        if isFocused(FocusKey.tabs) {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(.horizontal, 12)
                                .padding(.top, 4)
                        }
                    }
                    
                    HStack {
            Image(systemName: "magnifyingglass")
                .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                        TextField(loc.localized("bezel.searchBezels"), text: $searchQuery)
                            .textFieldStyle(.plain)
                        if !searchQuery.isEmpty {
                            AppIconButton(icon: "xmark.circle.fill") { searchQuery = "" }
                                .overlay {
                                    if isFocused(FocusKey.clearSearch) {
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(AppColors.brandAccent, lineWidth: 2)
                                            .padding(-2)
                                    }
                                }
                        }
                    }
                    .padding(8)
                    .background(AppColors.cardBackgroundSubtle(colorScheme))
                    .cornerRadius(8)
                    .padding(.horizontal)
                    .padding(.vertical, 4)
                    
                    // Content
                    switch activeTab {
                    case .local:
                        if isLoadingLocal {
                            localLoadingView
                        } else if filteredLocalBezels.isEmpty {
                            localEmptyView
                        } else {
                            localBezelListView
                        }
                    case .online:
                        if isLoadingRemote {
                            remoteLoadingView
                        } else if let error = errorMessage {
                            errorView(message: error)
                        } else if filteredRemoteBezels.isEmpty {
                            remoteEmptyView
                        } else {
                            remoteBezelListView
                        }
                    }
                }
                .frame(minWidth: 250, idealWidth: 300)
                
                // Right: Preview panel
                if let selected = selectedEntry {
                    bezelPreviewPanel(selected)
                } else {
        Text(loc.localized("bezel.selectBezelToPreview"))
            .foregroundColor(AppColors.textSecondary(colorScheme))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("\(loc.localized("bezel.selectBezelFor")) \(rom.displayName)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(loc.localized("bezel.cancel")) { closeSheet() }
                        .overlay {
                            if isFocused(FocusKey.toolbarCancel) {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(AppColors.brandAccent, lineWidth: 2)
                                    .padding(-3)
                            }
                        }
                }
                
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Group {
                        Button(action: { showFilePicker = true }) {
                            Label(loc.localized("bezel.importCustomBezel"), systemImage: "plus")
                        }
                        Button(role: .destructive) {
                            clearBezel()
                            closeSheet()
                        } label: {
                            Label(loc.localized("bezel.clearBezel"), systemImage: "trash")
                        }
                        Button(role: .destructive) {
                            disableBezel()
                            closeSheet()
                        } label: {
                            Label(loc.localized("bezel.disableBezels"), systemImage: "eye.slash")
                        }
                        }
                        .menuIconsAlwaysVisible()
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .overlay {
                        if isFocused(FocusKey.toolbarMenu) {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(-3)
                        }
                    }
                }
                
                if selectedEntry != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action: { applySelectedBezel(); closeSheet() }) {
                            Label(loc.localized("bezel.apply"), systemImage: "checkmark")
                        }
                        .disabled(isDownloading)
                        .overlay {
                            if isFocused(FocusKey.previewAction) {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(AppColors.brandAccent, lineWidth: 2)
                                    .padding(-3)
                            }
                        }
                    }
                }
            }
            .task {
                await loadLocalBezels()
                await loadRemoteBezels()
            }
            .fileImporter(
                isPresented: $showFilePicker,
                allowedContentTypes: [.png],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        importCustomBezel(from: url)
                    }
                case .failure(let error):
                    #if LOG_DEBUG
                    LoggerService.debug(category: "Bezel", "File import failed: \(error)")
                    #endif
                }
            }
        }
        .overlay {
            if showControllerActions {
                controllerActionsOverlay
            }
        }
        .background(AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
        .frame(width: 800, height: 550)
        .onAppear {
            configureNavContext()
        }
        .onReceive(navContext.$focusIndex) { index in
            let items = focusItems
            let key = items.indices.contains(index) ? items[index] : nil
            focusedKey = key
            if let key { focusDidChange(to: key) }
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
        .gamepadNavWindowOwner(navContext)
    }
    
    // MARK: - Gamepad navigation

    private func closeSheet() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private func isFocused(_ key: String) -> Bool {
        focusedKey == key
    }

    private var focusItems: [String] {
        if showControllerActions {
            return [
                FocusKey.actionImport,
                FocusKey.actionClear,
                FocusKey.actionDisable,
                FocusKey.actionCancel
            ]
        }

        var items: [String] = [FocusKey.tabs]
        if !searchQuery.isEmpty { items.append(FocusKey.clearSearch) }

        switch activeTab {
        case .local:
            if !isLoadingLocal {
                items += filteredLocalBezels.map { FocusKey.local($0.id) }
            }
        case .online:
            if isLoadingRemote {
                break
            } else if errorMessage != nil {
                items.append(FocusKey.retry)
            } else {
                items += filteredRemoteBezels.map { FocusKey.remote($0.id) }
            }
        }

        if selectedEntry != nil {
            items.append(FocusKey.previewAction)
        }
        items.append(FocusKey.toolbarCancel)
        items.append(FocusKey.toolbarMenu)
        return items
    }

    private func configureNavContext() {
        navContext.onAction = { action, index in
            handleNavAction(action, index: index)
        }
        navContext.onDismiss = { closeSheet() }
        if focusedKey == nil {
            syncFocus(to: FocusKey.tabs)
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
        focusDidChange(to: focusedKey ?? key ?? "")
    }

    private func focusDidChange(to key: String) {
        if key.hasPrefix("local:") {
            let id = String(key.dropFirst("local:".count))
            guard let entry = filteredLocalBezels.first(where: { $0.id == id }) else { return }
            if selectedLocalEntry?.id != entry.id {
                selectedLocalEntry = entry
                selectedRemoteEntry = nil
            }
        } else if key.hasPrefix("remote:") {
            let id = String(key.dropFirst("remote:".count))
            guard let entry = filteredRemoteBezels.first(where: { $0.id == id }) else { return }
            if selectedRemoteEntry?.id != entry.id {
                selectedRemoteEntry = entry
                selectedLocalEntry = nil
            }
            if !entry.isDownloaded && downloadingBezelID != entry.id {
                downloadRemoteBezel(entry)
            }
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
            if key == FocusKey.tabs {
                switchTab(to: activeTab == .local ? .online : .local)
            }
            return true
        case .navigateRight:
            if key == FocusKey.tabs {
                switchTab(to: activeTab == .local ? .online : .local)
            }
            return true
        case .select:
            activate(key)
            return true
        case .cancel:
            if showControllerActions {
                closeControllerActions()
            } else {
                closeSheet()
            }
            return true
        case .contextMenu:
            if showControllerActions {
                closeControllerActions()
            } else {
                showControllerActions = true
                syncFocus(to: FocusKey.actionImport)
            }
            return true
        case .focusSearch:
            if !searchQuery.isEmpty { searchQuery = "" }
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

    private func moveFocus(by delta: Int, items: [String]) {
        guard !items.isEmpty else { return }
        let next = min(max(navContext.focusIndex + delta, 0), items.count - 1)
        if next == navContext.focusIndex {
            focusedKey = items[next]
        } else {
            navContext.focusIndex = next
        }
    }

    private func activate(_ key: String) {
        switch key {
        case FocusKey.tabs:
            switchTab(to: activeTab == .local ? .online : .local)
        case FocusKey.clearSearch:
            searchQuery = ""
        case FocusKey.retry:
            Task { await loadRemoteBezels() }
        case FocusKey.previewAction:
            if let entry = selectedEntry {
                switch entry {
                case .local(let local):
                    saveBezelFileName(local.id)
                    closeSheet()
                case .remote(let remote):
                    if remote.isDownloaded {
                        applyRemoteBezel(remote)
                        closeSheet()
                    } else {
                        downloadAndApply(remote)
                    }
                }
            }
        case FocusKey.toolbarCancel:
            closeSheet()
        case FocusKey.toolbarMenu:
            showControllerActions = true
            syncFocus(to: FocusKey.actionImport)
        case FocusKey.actionImport:
            showControllerActions = false
            showFilePicker = true
        case FocusKey.actionClear:
            clearBezel()
            closeSheet()
        case FocusKey.actionDisable:
            disableBezel()
            closeSheet()
        case FocusKey.actionCancel:
            closeControllerActions()
        default:
            if key.hasPrefix("local:") {
                let id = String(key.dropFirst("local:".count))
                if filteredLocalBezels.contains(where: { $0.id == id }) {
                    saveBezelFileName(id)
                    closeSheet()
                }
            } else if key.hasPrefix("remote:") {
                let id = String(key.dropFirst("remote:".count))
                guard let entry = filteredRemoteBezels.first(where: { $0.id == id }) else { return }
                if entry.isDownloaded {
                    applyRemoteBezel(entry)
                    closeSheet()
                } else {
                    downloadAndApply(entry)
                }
            }
        }
    }

    private func switchTab(to tab: BezelTab) {
        withAnimation {
            activeTab = tab
        }
        syncFocus(to: FocusKey.tabs)
    }

    private func closeControllerActions() {
        showControllerActions = false
        syncFocus(to: FocusKey.toolbarMenu)
    }

    private var controllerActionsOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { closeControllerActions() }

            VStack(spacing: 8) {
                controllerActionRow(
                    title: loc.localized("bezel.importCustomBezel"),
                    icon: "plus",
                    key: FocusKey.actionImport
                )
                controllerActionRow(
                    title: loc.localized("bezel.clearBezel"),
                    icon: "trash",
                    key: FocusKey.actionClear
                )
                controllerActionRow(
                    title: loc.localized("bezel.disableBezels"),
                    icon: "eye.slash",
                    key: FocusKey.actionDisable
                )
                controllerActionRow(
                    title: loc.localized("bezel.cancel"),
                    icon: "xmark",
                    key: FocusKey.actionCancel
                )
            }
            .padding(16)
            .frame(width: 300)
            .background(AppColors.cardBackground(colorScheme))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.25), radius: 20)
        }
    }

    private func controllerActionRow(title: String, icon: String, key: String) -> some View {
        Button {
            activate(key)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundColor(AppColors.brandAccent)
                Text(title)
                    .font(.subheadline)
                    .foregroundColor(AppColors.textPrimary(colorScheme))
                Spacer()
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isFocused(key) ? AppColors.brandAccent.opacity(0.15) : AppColors.cardBackgroundSubtle(colorScheme))
            )
            .overlay {
                if isFocused(key) {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Selection helpers
    
    // Unified selected entry (either local or remote).
    private var selectedEntry: BezelPreviewEntry? {
        if activeTab == .local, let local = selectedLocalEntry {
            return .local(local)
        } else if let remote = selectedRemoteEntry {
            return .remote(remote)
        }
        return nil
    }
    
    enum BezelPreviewEntry: Identifiable {
        case local(BezelStorageManager.LocalBezelInfo)
        case remote(BezelEntry)
        
        var id: String {
            switch self {
            case .local(let local): return local.id
            case .remote(let remote): return remote.id
            }
        }
        
        var displayName: String {
            switch self {
            case .local(let local):
                return local.id.replacingOccurrences(of: "_", with: " ")
            case .remote(let remote):
                return remote.displayName
            }
        }
    }
    
    // MARK: - Loading Views
    
    private var localLoadingView: some View {
        VStack(spacing: 16) {
            ProgressView(loc.localized("bezel.scanningLocalBezels"))
        Text(loc.localized("bezel.lookingForBezels"))
            .font(.caption)
            .foregroundColor(AppColors.textSecondary(colorScheme))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private var remoteLoadingView: some View {
        VStack(spacing: 16) {
            ProgressView(loc.localized("bezel.loadingBezels"))
        Text(loc.localized("bezel.fetchingFromBezelProject"))
            .font(.caption)
            .foregroundColor(AppColors.textSecondary(colorScheme))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private var localEmptyView: some View {
        VStack(spacing: 12) {
        Image(systemName: "tray")
            .font(.system(size: 36))
            .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
            Text(loc.localized("bezel.noLocalBezelsFound"))
                .font(.headline)
        Text(loc.localized("bezel.browseOnlineTab"))
            .font(.caption)
            .foregroundColor(AppColors.textSecondary(colorScheme))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private var remoteEmptyView: some View {
        VStack(spacing: 12) {
        Image(systemName: "photo")
            .font(.system(size: 36))
            .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
            Text(loc.localized("bezel.noBezelsAvailable"))
                .font(.headline)
        Text(loc.localized("bezel.tryDownloadingFromSettings"))
            .font(.caption)
            .foregroundColor(AppColors.textSecondary(colorScheme))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private func errorView(message: String) -> some View {
        VStack(spacing: 12) {
        Image(systemName: "exclamationmark.triangle")
            .font(.system(size: 36))
            .foregroundColor(AppColors.warning(colorScheme))
            Text(loc.localized("bezel.unableToLoadBezels"))
                .font(.headline)
        Text(message)
            .font(.caption)
            .foregroundColor(AppColors.textSecondary(colorScheme))
                .multilineTextAlignment(.center)
            Button(loc.localized("bezel.retry")) {
                Task { await loadRemoteBezels() }
            }
            .buttonStyle(.borderedProminent)
            .tint(AppColors.brandAccentSecondary)
            .overlay {
                if isFocused(FocusKey.retry) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-3)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    // MARK: - List Views
    
    private var localBezelListView: some View {
        ScrollViewReader { proxy in
            List(selection: $selectedLocalEntry) {
                ForEach(filteredLocalBezels) { entry in
                    LocalBezelListRow(entry: entry, isSelected: selectedLocalEntry?.id == entry.id)
                        .tag(entry)
                        .id(FocusKey.local(entry.id))
                        .overlay {
                            if isFocused(FocusKey.local(entry.id)) {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(AppColors.brandAccent, lineWidth: 2)
                            }
                        }
                        .onTapGesture {
                            selectedLocalEntry = entry
                            selectedRemoteEntry = nil
                            syncFocus(to: FocusKey.local(entry.id))
                        }
                        .onDoubleClick {
                            selectedLocalEntry = entry
                            selectedRemoteEntry = nil
                            saveBezelFileName(entry.id)
                            closeSheet()
                        }
                }
            }
            .listStyle(.inset)
            .onChange(of: focusedKey) { _, key in
                guard let key, key.hasPrefix("local:") else { return }
                withAnimation(.easeInOut(duration: 0.15)) {
                    proxy.scrollTo(key, anchor: .center)
                }
            }
        }
    }
    
    private var remoteBezelListView: some View {
        ScrollViewReader { proxy in
            List(selection: $selectedRemoteEntry) {
                ForEach(filteredRemoteBezels, id: \.id) { entry in
                    RemoteBezelListRow(entry: entry, isSelected: selectedRemoteEntry?.id == entry.id)
                        .tag(entry)
                        .id(FocusKey.remote(entry.id))
                        .overlay {
                            if isFocused(FocusKey.remote(entry.id)) {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(AppColors.brandAccent, lineWidth: 2)
                            }
                        }
                        .onTapGesture {
                            selectedRemoteEntry = entry
                            selectedLocalEntry = nil
                            // Auto-download bezel when tapped in online tab
                            if !entry.isDownloaded {
                                downloadRemoteBezel(entry)
                            }
                            syncFocus(to: FocusKey.remote(entry.id))
                        }
                        .onDoubleClick {
                            selectedRemoteEntry = entry
                            selectedLocalEntry = nil
                            applyRemoteBezel(entry)
                            closeSheet()
                        }
                }
            }
            .listStyle(.inset)
            .onChange(of: focusedKey) { _, key in
                guard let key, key.hasPrefix("remote:") else { return }
                withAnimation(.easeInOut(duration: 0.15)) {
                    proxy.scrollTo(key, anchor: .center)
                }
            }
        }
    }
    
    // MARK: - Preview Panel
    
    @ViewBuilder
    private func bezelPreviewPanel(_ entry: BezelPreviewEntry) -> some View {
        VStack(spacing: 16) {
            // Preview image
            ZStack {
                switch entry {
                case .local(let local):
                    if let image = NSImage(contentsOf: local.fileURL) {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 350, maxHeight: 250)
                    }
                case .remote(let remote):
                    if remote.isDownloaded, let localURL = remote.localURL,
                       let image = NSImage(contentsOf: localURL) {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 350, maxHeight: 250)
                    } else if downloadingBezelID == remote.id {
                        // Show download progress
                        VStack(spacing: 12) {
                            ProgressView(value: downloadProgress)
                                .progressViewStyle(.linear)
                                .tint(AppColors.brandAccentSecondary)
                                .frame(width: 200)
                    Text("\(loc.localized("bezel.downloadingProgress")) \(Int(downloadProgress * 100))%")
                        .font(.caption)
                        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                        }
                        .frame(maxWidth: 350, maxHeight: 250)
                    } else {
                        Rectangle()
                            .fill(Color.gray.opacity(0.1))
                            .frame(maxWidth: 350, maxHeight: 250)
                            .overlay {
                                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 48))
                        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                    Text(loc.localized("bezel.previewNotDownloaded"))
                        .font(.caption)
                        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                                }
                            }
                    }
                }
            }
            .cornerRadius(8)
            
            VStack(spacing: 8) {
                Text(entry.displayName)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                
                switch entry {
                case .local:
            Label(loc.localized("bezel.localFile"), systemImage: "checkmark.circle.fill")
                .foregroundColor(AppColors.success(colorScheme))
                        .font(.caption)
                case .remote(let remote):
                    if remote.isDownloaded {
                Label(loc.localized("bezel.downloadedCount").replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces), systemImage: "checkmark.circle.fill")
                    .foregroundColor(AppColors.success(colorScheme))
                            .font(.caption)
                    } else {
                Label(loc.localized("bezel.notDownloaded"), systemImage: "arrow.down.circle")
                    .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                            .font(.caption)
                    }
                }
            }
            
            Spacer()
            
            VStack(spacing: 8) {
                switch entry {
                case .local:
                    Button(action: { saveBezelFileName(entry.id); closeSheet() }) {
                        Label(loc.localized("bezel.apply"), systemImage: "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppColors.brandAccentSecondary)
                    .controlSize(.large)
                    .overlay {
                        if isFocused(FocusKey.previewAction) {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(-3)
                        }
                    }
                case .remote(let remote):
                    if remote.isDownloaded {
                        Button(action: { applyRemoteBezel(remote); closeSheet() }) {
                            Label(loc.localized("bezel.apply"), systemImage: "checkmark")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppColors.brandAccentSecondary)
                        .controlSize(.large)
                        .overlay {
                            if isFocused(FocusKey.previewAction) {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(AppColors.brandAccent, lineWidth: 2)
                                    .padding(-3)
                            }
                        }
                    } else {
                        Button(action: { downloadAndApply(remote) }) {
                            if isDownloading {
                                ProgressView()
                            } else {
                                Label(loc.localized("bezel.downloadAndApply"), systemImage: "arrow.down.circle.fill")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppColors.brandAccentSecondary)
                        .controlSize(.large)
                        .disabled(isDownloading)
                        .overlay {
                            if isFocused(FocusKey.previewAction) {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(AppColors.brandAccent, lineWidth: 2)
                                    .padding(-3)
                            }
                        }
                    }
                }
            }
        }
        .padding()
        .frame(minWidth: 250, idealWidth: 300)
    }
    
    // MARK: - Actions
    
    @MainActor
    private func loadLocalBezels() async {
        isLoadingLocal = true
        localBezels = storageManager.listLocalBezels(for: systemID)
        isLoadingLocal = false
    }
    
    @MainActor
    private func loadRemoteBezels() async {
        isLoadingRemote = true
        errorMessage = nil
        
        LoggerService.info(category: "Bezel", "Loading online bezels for system: \(systemID)")
        do {
            let entries = try await bezelManager.getBezels(systemID: systemID)
            LoggerService.info(category: "Bezel", "Loaded \(entries.count) bezel(s) for \(systemID) from The Bezel Project")
            // Update local URLs and download status
            remoteBezels = entries.map { entry in
                let localURL = storageManager.bezelFilePath(systemID: systemID, gameName: entry.id)
                if FileManager.default.fileExists(atPath: localURL.path) {
                    return BezelEntry(
                        id: entry.id,
                        filename: entry.filename,
                        rawURL: entry.rawURL,
                        localURL: localURL
                    )
                }
                return entry
            }
        } catch {
            LoggerService.error(category: "Bezel", "Failed to load bezels for \(systemID): \(error.localizedDescription) (\(error))")
            errorMessage = error.localizedDescription
        }
        
        isLoadingRemote = false
    }
    
    // Download a remote bezel with progress indicator and refresh the preview image
    @MainActor
    private func downloadRemoteBezel(_ entry: BezelEntry) {
        downloadingBezelID = entry.id
        downloadProgress = 0
        
        Task {
            do {
                // Simulate progress (since URLSession.download doesn't provide progress for small files)
                let progressTask = Task {
                    while !Task.isCancelled && downloadProgress < 0.9 {
                        try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
                        await MainActor.run {
                            downloadProgress = min(downloadProgress + 0.1, 0.9)
                        }
                    }
                }
                
                let localURL = try await apiService.downloadBezel(systemID: systemID, entry: entry)
                progressTask.cancel()
                
                await MainActor.run {
                    downloadProgress = 1.0
                    
                    // Update the entry's local status
                    let updatedEntry = BezelEntry(
                        id: entry.id,
                        filename: entry.filename,
                        rawURL: entry.rawURL,
                        localURL: localURL
                    )
                    if let index = remoteBezels.firstIndex(where: { $0.id == entry.id }) {
                        remoteBezels[index] = updatedEntry
                        // If this is the selected entry, update it too
                        if selectedRemoteEntry?.id == entry.id {
                            selectedRemoteEntry = updatedEntry
                        }
                    }
                    
                    // Also refresh local bezels since this one is now local
                    Task { await loadLocalBezels() }
                    
                    // Clear downloading state after a brief delay
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        self.downloadingBezelID = nil
                        self.downloadProgress = 0
                    }
                }
            } catch {
                await MainActor.run {
                    errorMessage = "Failed to download: \(error.localizedDescription)"
                    downloadingBezelID = nil
                    downloadProgress = 0
                }
            }
        }
    }
    
    private func applyRemoteBezel(_ entry: BezelEntry) {
        saveBezelFileName(entry.id)
    }
    
    private func downloadAndApply(_ entry: BezelEntry) {
        isDownloading = true
        Task {
            do {
                _ = try await apiService.downloadBezel(systemID: systemID, entry: entry)
                // Update the entry's local status
                let localURL = storageManager.bezelFilePath(systemID: systemID, gameName: entry.id)
                let updatedEntry = BezelEntry(
                    id: entry.id,
                    filename: entry.filename,
                    rawURL: entry.rawURL,
                    localURL: localURL
                )
                if let index = remoteBezels.firstIndex(where: { $0.id == entry.id }) {
                    remoteBezels[index] = updatedEntry
                    selectedRemoteEntry = updatedEntry
                }
                // Also refresh local bezels since this one is now local
                await loadLocalBezels()
                saveBezelFileName(entry.id)
                closeSheet()
            } catch {
                errorMessage = error.localizedDescription
            }
            isDownloading = false
        }
    }
    
    private func saveBezelFileName(_ filename: String) {
        var updated = rom
        updated.settings.bezelFileName = filename
        library.updateROM(updated)
        onBezelSelected?(filename)
    }
    
    private func clearBezel() {
        var updated = rom
        updated.settings.bezelFileName = ""
        library.updateROM(updated)
        onBezelSelected?("")
    }
    
    private func disableBezel() {
        var updated = rom
        updated.settings.bezelFileName = "none"
        library.updateROM(updated)
        onBezelSelected?("none")
    }
    
    private func importCustomBezel(from url: URL) {
        do {
            let destURL = try bezelManager.importCustomBezel(
                from: url,
                systemID: systemID,
                gameName: rom.displayName
            )
            var updated = rom
            updated.settings.bezelFileName = destURL.deletingPathExtension().lastPathComponent
            library.updateROM(updated)
            onBezelSelected?(destURL.deletingPathExtension().lastPathComponent)
            // Refresh local bezels
            Task { await loadLocalBezels() }
        } catch {
            errorMessage = "Failed to import: \(error.localizedDescription)"
        }
    }
    
    private func applySelectedBezel() {
        switch selectedEntry {
        case .local(let local):
            saveBezelFileName(local.id)
        case .remote(let remote):
            applyRemoteBezel(remote)
        case .none:
            break
        }
    }
}

// MARK: - Local Bezel List Row

struct LocalBezelListRow: View {
    let entry: BezelStorageManager.LocalBezelInfo
    let isSelected: Bool
    @Environment(\.colorScheme) private var colorScheme
    
    private var displayName: String {
        entry.id.replacingOccurrences(of: "_", with: " ")
    }
    
    var body: some View {
        HStack(spacing: 8) {
        Image(systemName: "checkmark.circle.fill")
            .foregroundColor(AppColors.success(colorScheme))
            
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.body)
                    .lineLimit(1)
            Text(entry.fileURL.lastPathComponent)
                .font(.caption)
                .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                    .lineLimit(1)
            }
            
            Spacer()
            
            if isSelected {
                Image(systemName: "checkmark")
                    .foregroundColor(AppColors.brandAccent)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - View+onDoubleClick

extension View {
    func onDoubleClick(perform action: @escaping () -> Void) -> some View {
        self.simultaneousGesture(
            TapGesture(count: 2).onEnded { _ in action() }
        )
    }
}