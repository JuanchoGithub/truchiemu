import SwiftUI
import WebKit

struct BoxArtPickerView: View {
    @EnvironmentObject var library: ROMLibrary
    @State var rom: ROM
    @Environment(\.dismiss) private var dismiss

    @State private var searchText: String = ""
    @State private var searchEngine: SearchEngine = .duckduckgo
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var themeManager = ThemeManager.shared

    @State private var appliedSearchText: String = ""
    @State private var coachDismissed: Bool = AppSettings.getBool("boxArtPickerCoachDismissed", defaultValue: false)
    @State private var showLocalFilePicker = false

    enum SearchEngine: String, CaseIterable {
        case duckduckgo = "DuckDuckGo"
        case google = "Google"
        case launchbox = "LaunchBox"
        case steamGridDB = "SteamGridDB"
        case theGamesDB = "TheGamesDB"

        // The generic image search engines need the platform and "BoxArt" in the
        // query. The box art databases match better on the bare title.
        var appendsSystemAndBoxArt: Bool {
            switch self {
            case .duckduckgo, .google:
                return true
            case .launchbox, .steamGridDB, .theGamesDB:
                return false
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            if !coachDismissed {
                coachmark
            }

            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    TextField(loc.localized("boxArt.searchQuery"), text: $searchText)
                        .textFieldStyle(.plain)
                        .padding(8)
                        .background(AppColors.cardBackgroundSubtle(colorScheme))
                        .cornerRadius(6)
                        .onSubmit { updateSearch() }

                    Button(action: updateSearch) {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent)

                    HStack(spacing: 8) {
                        Text(loc.localized("boxArt.engine"))
                            .fixedSize()
                        
                        Picker("", selection: $searchEngine) {
                            ForEach(SearchEngine.allCases, id: \.self) { engine in
                                Text(engine.rawValue).tag(engine)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 180) 
                    }
                }
            }
            .padding()

            WebSearchView(query: appliedSearchText, systemLabel: systemLabel, engine: searchEngine, onImagePicked: applyURL)
        }
        .background(AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
        .frame(width: 800, height: 600)
        .fileImporter(isPresented: $showLocalFilePicker, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    importLocalFile(url)
                }
            case .failure:
                break
            }
        }
        .onAppear {
            searchText = searchableTitle
            appliedSearchText = searchableTitle
        }
    }
    
    private func updateSearch() {
        appliedSearchText = searchText
    }

    // The library display name is already clean. Fall back to the file name and
    // strip the region/language tags when the derived fields are not ready.
    private var searchableTitle: String {
        let base = rom.displayName.isEmpty ? rom.name : rom.displayName
        return GameNameFormatter.stripTags(base.replacingOccurrences(of: "_", with: " "))
    }

    private var systemLabel: String {
        rom.systemID?.uppercased() ?? ""
    }

    private var coachmark: some View {
        HStack(spacing: 10) {
            Image(systemName: "lightbulb.fill")
                .foregroundColor(AppColors.brandAccent)
            Text(loc.localized("boxArt.pickTip"))
                .font(.callout)
                .foregroundColor(AppColors.textPrimary(colorScheme))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            AppIconButton(icon: "xmark.circle.fill", help: loc.localized("library.cancel")) {
                coachDismissed = true
                AppSettings.setBool("boxArtPickerCoachDismissed", value: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppColors.brandAccentSecondary.opacity(0.12))
    }
        

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(loc.localized("boxArt.pickerTitle"))
                    .font(.headline)
        Text(rom.displayName)
                .font(.subheadline)
                .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
            }
            Spacer()
            SettingsActionButton(loc.localized("boxArt.pickLocalFile")) { showLocalFilePicker = true }
            SettingsActionButton(loc.localized("core.cancel")) { dismiss() }
            Button(loc.localized("boxArt.close")) { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(AppColors.brandAccentSecondary)
        }
        .padding()
    }


    private func applyURL(_ url: URL) {
        Task {
            if let savedURL = await BoxArtService.shared.downloadAndCache(artURL: url, for: rom, forceReplace: true) {
                // Clear the resolve cache before refreshDerivedFields() runs,
                // so non-standard file names re-scan and not read stale nil.
                BoxArtService.shared.invalidateResolvedBoxArtCache(for: rom.id)
                // refreshDerivedFields() inside updateROM recomputes hasBoxArt
                // from disk truth, so just persist the ROM with its existing
                // fields — the new file is already on disk by the time we
                // reach this line.
                library.updateROM(rom)

                // Evict caches before signaling, so the grid reload reads
                // fresh bytes and not stale NSCache entries.
                await ImageCache.shared.removeImage(for: savedURL)
                await ImageCache.shared.removeThumbnail(for: savedURL)

                // Signal the grid view to refresh (this also regenerates thumbnails)
                BoxArtService.shared.signalBoxArtUpdated(for: rom.id, boxArtURL: savedURL)

                dismiss()
            }
        }
    }

    private func importLocalFile(_ url: URL) {
        Task {
            if let savedURL = await BoxArtService.shared.importLocalImage(from: url, for: rom) {
                BoxArtService.shared.invalidateResolvedBoxArtCache(for: rom.id)
                library.updateROM(rom)

                await ImageCache.shared.removeImage(for: savedURL)
                await ImageCache.shared.removeThumbnail(for: savedURL)

                BoxArtService.shared.signalBoxArtUpdated(for: rom.id, boxArtURL: savedURL)

                dismiss()
            }
        }
    }
}

// MARK: - Web Search (WKWebView)

struct WebSearchView: NSViewRepresentable {
    let query: String
    let systemLabel: String
    let engine: BoxArtPickerView.SearchEngine
    let onImagePicked: (URL) -> Void

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "imagePicker")

        let js = """
        document.addEventListener('contextmenu', function(e) {
            let target = e.target;
            while (target && target.tagName !== 'IMG') {
                target = target.parentElement;
            }
            if (!target) return;
            // Lazy-loaded images often keep the real URL in currentSrc or
            // data-src, not src. Read all of them before giving up.
            let src = target.currentSrc || target.src || target.getAttribute('data-src');
            if (!src) {
                const srcset = target.getAttribute('srcset') || target.getAttribute('data-srcset');
                if (srcset) src = srcset.split(',').pop().trim().split(' ')[0];
            }
            if (!src) return;
            try { src = new URL(src, document.baseURI).href; } catch (e) {}
            window.webkit.messageHandlers.imagePicker.postMessage(src);
            e.preventDefault();
        });
        """
        let script = WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        config.userContentController.addUserScript(script)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        
        let target = targetURLString
        context.coordinator.lastLoadedURL = target
        loadSearch(in: webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        // Only reload if the target URL has actually changed since last load
        let target = targetURLString
        if context.coordinator.lastLoadedURL != target {
            context.coordinator.lastLoadedURL = target
            loadSearch(in: nsView)
        }
    }

    private static let urlQueryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+")
        return allowed
    }()

    // The query the selected engine receives. The generic image search engines
    // get the platform and "BoxArt" so the results are game covers. The box art
    // databases get the bare title because they match on the title and offer
    // their own platform filter.
    private var engineQuery: String {
        guard engine.appendsSystemAndBoxArt, !systemLabel.isEmpty else { return query }
        return "\(query) \(systemLabel) BoxArt"
    }

    private var targetURLString: String {
        let encodedQuery = engineQuery.addingPercentEncoding(withAllowedCharacters: Self.urlQueryValueAllowed) ?? ""
        switch engine {
        case .duckduckgo:
            return "https://duckduckgo.com/?q=\(encodedQuery)&iax=images&ia=images"
        case .google:
            return "https://www.google.com/search?tbm=isch&q=\(encodedQuery)"
        case .launchbox:
            return "https://gamesdb.launchbox-app.com/games/results/?id=\(encodedQuery)"
        case .steamGridDB:
            return "https://www.steamgriddb.com/search/grids?term=\(encodedQuery)"
        case .theGamesDB:
            return "https://thegamesdb.net/search.php?name=\(encodedQuery)"
        }
    }

    private func loadSearch(in webView: WKWebView) {
        if let url = URL(string: targetURLString) {
            webView.load(URLRequest(url: url))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onImagePicked: onImagePicked)
    }

    class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let onImagePicked: (URL) -> Void
        var lastLoadedURL: String = ""

        init(onImagePicked: @escaping (URL) -> Void) {
            self.onImagePicked = onImagePicked
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "imagePicker",
                  let urlString = message.body as? String,
                  let url = URL(string: urlString) else { return }
            DispatchQueue.main.async { self.onImagePicked(url) }
        }
    }
}
