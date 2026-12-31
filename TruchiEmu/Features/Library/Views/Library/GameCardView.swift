import SwiftUI

// Optimized game card view for the library grid.
// Simplified image loading path for fast scroll performance.
struct GameCardView: View {
    let rom: ROM
    let isSelected: Bool
    let isMultiSelected: Bool
    let zoomLevel: Double

    // Play-button diameter follows the box art (grid zoom) size: at ≤50% zoom
    // it stays at the base size; from 50%→100% it scales up to 2× the base.
    private var playButtonDiameter: CGFloat {
        let base: CGFloat = 46
        let factor = zoomLevel <= 0.5 ? 1.0 : 1.0 + (zoomLevel - 0.5) * 2.0
        return base * factor
    }
    let filter: LibraryFilter?
    /// True when a system sort groups the library into per-system sections;
    /// the section header already names the system, so the card subtitle is
    /// hidden to avoid repeating it under every box art.
    let groupedBySystem: Bool
    let raEnabled: Bool
    let onTap: (() -> Void)?
    let onDoubleClick: (() -> Void)?
    var contextMenu: (() -> AnyView)?
    var selectedIDsProvider: (() -> Set<UUID>)?

    @State private var isHovered = false
    @State private var isPressed = false
    @State private var isLaunching = false
    @State private var image: NSImage?
    @State private var blurredFillImage: NSImage?
    @State private var zoomReloadToken: UUID = UUID()
    @State private var artworkFrameInCard: CGRect = .zero
    // 3D pivoting effect state (like HoloGameCardView but without holo/foil/glare)
    @State private var mousePosition: CGPoint?
    @State private var tiltRotationX: Double = 0
    @State private var tiltRotationY: Double = 0
    @State private var pointerUpdateCoalescer = PointerUpdateCoalescer()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var prefs = SystemPreferences.shared
    @ObservedObject private var dragState = GameDragState.shared
    @ObservedObject private var boxArtService = BoxArtService.shared
    @EnvironmentObject private var library: ROMLibrary
    @EnvironmentObject private var categoryManager: CategoryManager

    init(
        rom: ROM,
        isSelected: Bool,
        isMultiSelected: Bool,
        zoomLevel: Double,
        filter: LibraryFilter?,
        groupedBySystem: Bool,
        raEnabled: Bool,
        onTap: (() -> Void)?,
        onDoubleClick: (() -> Void)?,
        contextMenu: (() -> AnyView)?,
        selectedIDsProvider: (() -> Set<UUID>)?
    ) {
        self.rom = rom
        self.isSelected = isSelected
        self.isMultiSelected = isMultiSelected
        self.zoomLevel = zoomLevel
        self.filter = filter
        self.groupedBySystem = groupedBySystem
        self.raEnabled = raEnabled
        self.onTap = onTap
        self.onDoubleClick = onDoubleClick
        self.contextMenu = contextMenu
        self.selectedIDsProvider = selectedIDsProvider

        // Pre-populate from the in-memory cache only so recycled
        // NSCollectionViewItems paint immediately on configure() instead of
        // flickering the placeholder while awaiting the async load. On a cache
        // miss this returns nil WITHOUT disk I/O — the old `thumbnailSync`
        // call fell back to a synchronous disk read + decode on the main
        // thread, which measured as the boxart grid's biggest cold-scroll
        // stall (~110-133ms of main-thread blocking per scroll burst). The
        // async `.task` below fills the miss.
        let preferredSize = BoxArtThumbnailSize.forGridZoom(zoomLevel)
        let initialImage: NSImage? = rom.hasBoxArt
            ? ImageCache.shared.thumbnailCachedOrPregen(for: rom.boxArtLocalPath, preferredSize: preferredSize)
            : nil
        _image = State(initialValue: initialImage)

        // Same fast-path for the pre-rasterized blurred-fill bitmap used by the
        // fillBlurred display mode. Cache miss returns nil without touching disk;
        // the on-the-fly `.blur` covers the one frame before the async task below
        // warms the cache. Only relevant when displayMode is .fillBlurred and the
        // current view is a group view (system views keep using the legacy path).
        let isGroup = filter.map { !$0.isSystemView } ?? false
        let isAdaptiveSystem = !isGroup && prefs.boxType(for: rom.systemID ?? "") == .adaptive
        let initialBlur: NSImage? = {
            guard rom.hasBoxArt,
                  (isGroup && prefs.boxArtDisplayMode() == .fillBlurred) || isAdaptiveSystem else { return nil }
            return ImageCache.shared.blurredFillImageSync(for: rom.boxArtLocalPath, size: preferredSize)
        }()
        _blurredFillImage = State(initialValue: initialBlur)
    }

    private var zoomBucket: BoxArtThumbnailSize {
        BoxArtThumbnailSize.forGridZoom(zoomLevel)
    }

    private var boxType: BoxType {
        prefs.boxType(for: rom.systemID ?? "")
    }

    private var displayMode: BoxArtDisplayMode {
        prefs.boxArtDisplayMode()
    }

    private var isGroupView: Bool {
        !isSingleBoxTypeView
    }

    // The frame aspect the artwork container is locked to. For system views
    // this is the user-selected BoxType. For group views (All Games, Favorites,
    // Categories, ...) it follows the BoxArtDisplayMode the user picked in the
    // toolbar: cropSquare = 1:1, fillBlurred = portrait (matches the legacy
    // All Games height so Method 1 is visually neutral vs. the old behaviour).
    private var effectiveFrameAspectRatio: CGFloat {
        if isGroupView {
            switch displayMode {
            case .fillBlurred: return 3.0 / 4.0
            case .cropSquare: return 1.0
            }
        }
        if boxType == .adaptive {
            return SystemDatabase.system(forID: rom.systemID ?? "")?.defaultBoxType.aspectRatio ?? boxType.aspectRatio
        }
        return boxType.aspectRatio
    }

    // Fill-blurred (fit, no trim) rendering applies in group views when the
    // display mode is .fillBlurred, and in system views when the box type is
    // .adaptive (mixed-orientation art must not be cropped by the frame).
    private var useFillBlurredRendering: Bool {
        if isGroupView {
            return displayMode == .fillBlurred
        }
        return boxType == .adaptive
    }

    private var titleFontSize: CGFloat {
        10 + zoomLevel * 6
    }

    private var titleLineHeight: CGFloat {
        titleFontSize * 1.2
    }

    private var textRowHeight: CGFloat {
        ceil(titleFontSize * 1.3)
    }

    private var subtitleFontSize: CGFloat {
        max(8, titleFontSize - 3)
    }

    private var subtitleLineHeight: CGFloat {
        ceil(subtitleFontSize * 1.3)
    }

    private var textBlockFixedPadding: CGFloat {
        switch boxType {
        case .vertical: return 8
        case .box: return 4
        case .landscape: return 4
        case .adaptive: return 8
        }
    }

    private var isSingleBoxTypeView: Bool {
        if case .system = filter { return true }
        return false
    }

    private var systemSubtitle: String? {
        guard !groupedBySystem,
              !isSingleBoxTypeView,
              let systemID = rom.systemID, systemID != "unknown",
              let sys = SystemDatabase.system(forID: systemID) else { return nil }
        return sys.sidebarDisplayName
    }

    private var categoryBadges: [GameCategory] {
        categoryManager.categories.filter { $0.gameIDs.contains(rom.id) }
    }

    private var isHiddenItem: Bool {
        rom.isHidden
    }

    // MARK: - Computed styling helpers

    private var artworkGrayscale: Double {
        isHiddenItem ? 0.85 : (isHovered ? 0.05 : 0)
    }

    private var artworkOpacity: Double {
        isHiddenItem ? 0.55 : 1
    }

    private var cardBackground: Color {
        if isHiddenItem { return Color.gray.opacity(0.06) }
        if isSelected || isMultiSelected { return AppColors.brandAccent.opacity(0.045) }
        return .clear
    }

    private var cardStrokeColor: Color {
        if isHiddenItem { return Color.gray.opacity(0.3) }
        if isSelected || isMultiSelected { return AppColors.brandAccent.opacity(0.55) }
        if isHovered { return AppColors.brandAccent.opacity(0.20) }
        return .clear
    }

    private var cardStrokeWidth: CGFloat {
        1.5
    }

    private var titleColor: Color {
        isHiddenItem ? .gray : AppColors.textPrimary(colorScheme)
    }

    // MARK: - 3D Pivoting Effect (mirrors HoloGameCardView but without holo/foil/glare)

    // `ScrollActivity.isScrolling` is read LIVE (not observed) — the same
    // pattern the list rows use. Observing an ObservableObject publish at each
    // gesture boundary re-rendered every visible card (~70ms hitch per flip);
    // the plain flag costs nothing and the `.libraryScrollActivityChanged`
    // notification resets transient hover/tilt state once per transition.
    private var pivotingEnabled: Bool {
        prefs.boxArtPivotingEnabled() && !ScrollActivity.isScrolling && !reduceMotion
    }

    // Normalized cursor position (0...1) within the artwork frame.
    // Only valid while hovering — falls back to center (0.5, 0.5) which is
    // fine since the rotation is gated by `pivotingEnabled && isHovered`.
    private var normalizedMouseX: CGFloat {
        guard let mp = mousePosition, artworkFrameInCard.width > 0 else { return 0.5 }
        return min(max((mp.x - artworkFrameInCard.minX) / artworkFrameInCard.width, 0), 1)
    }

    private var normalizedMouseY: CGFloat {
        guard let mp = mousePosition, artworkFrameInCard.height > 0 else { return 0.5 }
        return min(max((mp.y - artworkFrameInCard.minY) / artworkFrameInCard.height, 0), 1)
    }

    // 3D tilt toward the cursor. The card pivots around its own center so the
    // edge nearest the cursor lifts toward the viewer. Angles are 0 at the
    // artwork center and reach ±maxTiltAngle at the edges.
    //
    // Sign convention (SwiftUI +X right, +Y down, +Z toward viewer; right-hand
    // rule): positive rotX about (1,0,0) tilts the top AWAY (drops away from
    // cursor at top); positive rotY about (0,1,0) tilts the LEFT toward the
    // viewer (rises toward cursor at left). Therefore, to RAISE the edge
    // toward the cursor:
    //   rotX = (ny - 0.5) * 2 * maxTiltAngle  (top rises when ny < 0.5)
    //   rotY = (0.5 - nx) * 2 * maxTiltAngle  (left rises when nx < 0.5)
    private let maxTiltAngle: Double = 9

    private var tiltTargetRotationX: Double {
        (normalizedMouseY - 0.5) * 2 * maxTiltAngle
    }

    private var tiltTargetRotationY: Double {
        (0.5 - normalizedMouseX) * 2 * maxTiltAngle
    }

    private func applyPointerPosition(_ location: CGPoint?) {
        mousePosition = location
        withAnimation(AppMotion.tilt) {
            tiltRotationX = location == nil ? 0 : tiltTargetRotationX
            tiltRotationY = location == nil ? 0 : tiltTargetRotationY
        }
    }

    // SwiftUI `rotation3DEffect`'s `perspective` parameter is the reciprocal of
    // CSS's: SMALLER = flatter, LARGER = more dramatic. 0.5 gives a subtle,
    // clean pivot like simeydotme's `perspective: 600px` does in CSS.
    private let tiltPerspective: CGFloat = 0.5

    // Compose the two rotations (Rx then Ry) into a single axis-angle rotation
    // via quaternion multiplication so the perspective is applied exactly once.
    private var tiltCombinedAngle: Double {
        let ax = tiltRotationX * .pi / 180
        let ay = tiltRotationY * .pi / 180
        let qw = cos(ay / 2) * cos(ax / 2)
        return 2 * acos(min(max(qw, -1), 1)) * 180 / .pi
    }

    private var tiltCombinedAxis: (x: CGFloat, y: CGFloat, z: CGFloat) {
        let ax = tiltRotationX * .pi / 180
        let ay = tiltRotationY * .pi / 180
        let x = cos(ay / 2) * sin(ax / 2)
        let y = sin(ay / 2) * cos(ax / 2)
        let z = -sin(ay / 2) * sin(ax / 2)
        let len = sqrt(x * x + y * y + z * z)
        if len < 1e-6 { return (1, 0, 0) }
        return (x / len, y / len, z / len)
    }

    var body: some View {
        cardContent
        .coordinateSpace(name: "gameCard")
        // Hover + pointer tracking attached BEFORE the scale transform
        // so the hit region stays stable. The 3D tilt is applied to the
        // artwork view inside cardContent, so it doesn't move the hit region.
        .onHover { hovering in
            // Never engage hover while the grid scrolls — a stationary cursor
            // would otherwise flip hover for every card passing beneath it.
            if ScrollActivity.isScrolling {
                if !hovering { isHovered = false }
            } else {
                isHovered = hovering
                if !hovering {
                    pointerUpdateCoalescer.cancel()
                    mousePosition = nil
                    // Ease the card back to flat on exit.
                    if pivotingEnabled {
                        withAnimation(AppMotion.tilt) {
                            tiltRotationX = 0
                            tiltRotationY = 0
                        }
                    }
                }
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                // `onHover` only reports entering and leaving. Scrolling clears
                // the hover state, and SwiftUI does not send another enter event
                // when the pointer remains over the card. Restore the state from
                // the continuous event so the next mouse movement works.
                guard !ScrollActivity.isScrolling else { return }
                if !isHovered {
                    isHovered = true
                }
                guard pivotingEnabled else { return }
                pointerUpdateCoalescer.submit(location) { location in
                    applyPointerPosition(location)
                }
            case .ended:
                isHovered = false
                guard pivotingEnabled else { return }
                pointerUpdateCoalescer.submit(nil) { location in
                    applyPointerPosition(location)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryScrollActivityChanged)) { _ in
            // While the grid scrolls, drop all hover-driven state so the
            // pivoting effect doesn't fire mid-scroll. Only cards that HAD
            // active state re-render (the rest write nothing).
            if ScrollActivity.isScrolling {
                pointerUpdateCoalescer.cancel()
                isHovered = false
                mousePosition = nil
                tiltRotationX = 0
                tiltRotationY = 0
            }
        }
        .scaleEffect(isPressed ? 0.97 : (isLaunching ? 1.05 : (isHovered && !reduceMotion ? 1.02 : 1.0)))
        .animation(AppMotion.micro, value: isHovered)
        .animation(AppMotion.feedback, value: isPressed)
        .animation(nil, value: isLaunching)
    .onDrag {
            let draggedIDs: [UUID]
            if isSelected, let provider = selectedIDsProvider {
                draggedIDs = Array(provider())
            } else {
                draggedIDs = [rom.id]
            }
            GameDragState.shared.startDrag(gameIDs: draggedIDs)
            let uuidString = draggedIDs.map(\.uuidString).joined(separator: ",")
            return NSItemProvider(object: uuidString as NSString)
        }
        .onTapGesture {
            onTap?()
        }
        .simultaneousGesture(
            TapGesture(count: 2)
                .onEnded {
                    isLaunching = true
                    onDoubleClick?()
                }
        )
        .contextMenu {
            // Deferred: SwiftUI evaluates `.contextMenu`'s builder eagerly on
            // every card re-eval, which rebuilt the full menu tree per visible
            // cell mid-scroll. The wrapper stores only a cheap closure (same
            // fix the list rows use).
            LibraryGridView.LazyContextMenuContent(build: {
                contextMenu?() ?? AnyView(EmptyView())
            })
        }
        .accessibilityLabel(rom.displayName)
        .accessibilityHint(Text("Double-click or press Enter to launch"))
        .accessibilityAddTraits(.isButton)
        .task(id: "\(rom.id)-\(rom.hasBoxArt)-\(zoomReloadToken)-\(boxArtService.boxArtUpdated)") {
            // A recycled item can run a task from its previous ROM after the
            // view has been reconfigured. Never let that stale task write into
            // the current card.
            guard !Task.isCancelled else { return }
            // rom.boxArtLocalPath is now authoritative (resolved during the
            // off-scroll pipeline), so this is zero main-thread I/O. Art-less
            // ROMs bail immediately to the placeholder with no await.
            guard rom.hasBoxArt else {
                if self.image != nil { self.image = nil }
                if self.blurredFillImage != nil { self.blurredFillImage = nil }
                return
            }
            let artPath = rom.boxArtLocalPath

            let thumbSize = zoomBucket

            // Fast path: if the thumbnail is already in the in-memory cache,
            // paint it synchronously and return without any await — keeps
            // recycling cells flicker-free and avoids yielding to the actor.
            // NSCache-only, never disk: the old `thumbnailSync` here decoded
            // cold art on the main thread mid-scroll.
            if let cached = ImageCache.shared.thumbnailCachedOrPregen(for: artPath, preferredSize: thumbSize) {
                self.image = cached
                if useFillBlurredRendering {
                    if let blurCached = ImageCache.shared.blurredFillImageSync(for: artPath, size: thumbSize) {
                        self.blurredFillImage = blurCached
                    } else {
                        // Fire-and-forget: rasterize the blurred fill off the
                        // main thread and update state when ready. The next
                        // recycle will hit the cache and skip this hop.
                        Task { @MainActor in
                            if let blurred = await ImageCache.shared.blurredFillImage(for: artPath, size: thumbSize) {
                                self.blurredFillImage = blurred
                            }
                        }
                    }
                }
                return
            }

            if thumbSize != .tiny {
                if let tiny = await ImageCache.shared.thumbnail(for: artPath, preferredSize: .tiny) {
                    guard !Task.isCancelled else { return }
                    self.image = tiny
                }
            }

            if let img = await ImageCache.shared.thumbnail(for: artPath, preferredSize: thumbSize) {
                guard !Task.isCancelled else { return }
                self.image = img
                // After the base thumbnail lands, kick off the blurred-fill
                // rasterization in the background. The cell renders with the
                // sharp thumbnail + on-the-fly SwiftUI blur for a few frames,
                // then swaps to the cached blurred bitmap once ready.
                if useFillBlurredRendering,
                   blurredFillImage == nil {
                    Task { @MainActor in
                        if let blurred = await ImageCache.shared.blurredFillImage(for: artPath, size: thumbSize) {
                            self.blurredFillImage = blurred
                        }
                    }
                }
            }
        }
        .onChange(of: zoomBucket) { _, _ in
            // Debounce zoom-driven image reloads so scrubbing the zoom slider
            // doesn't queue a decode for every step. The .task re-fires on token
            // change, picking up the latest bucket when this fires.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                zoomReloadToken = UUID()
            }
        }
        .onReceive(RunningGamesTracker.shared.$runningGames) { games in
            if isLaunching && games[rom.runningKey] != nil {
                isLaunching = false
            }
        }
        .task(id: isLaunching) {
            guard isLaunching else { return }
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            isLaunching = false
        }
    }

    @ViewBuilder
    private var cardContent: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                ZStack(alignment: .topTrailing) {
                    artworkView
                        .background(
                            // The frame tracker feeds the cursor spotlight and
                            // play-button pointer offset. Its `.onChange` fires
                            // every frame as the card moves during a scroll —
                            // writing state there re-rendered the whole card
                            // per visible cell per frame (pegging the main
                            // thread). The tracker stays MOUNTED (unmounting it
                            // per gesture boundary caused structural churn for
                            // every visible card); the onChange just refuses to
                            // write while the grid is scrolling.
                            GeometryReader { geo in
                                Color.clear
                                    .onAppear { artworkFrameInCard = geo.frame(in: .named("gameCard")) }
                                    .onChange(of: geo.frame(in: .named("gameCard"))) { _, new in
                                        guard !ScrollActivity.isScrolling else { return }
                                        artworkFrameInCard = new
                                    }
                            }
                        )
                    .clipped()
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.black.opacity(isHovered ? 0.06 : 0))
                    )
                    .overlay {
                        // Pointer spotlight: the art catches the cursor like a
                        // glossy print. Uses the existing normalized cursor
                        // position, so it costs nothing extra.
                        if isHovered, pivotingEnabled, mousePosition != nil {
                            RadialGradient(
                                colors: [.white.opacity(0.20), .clear],
                                center: UnitPoint(x: normalizedMouseX, y: normalizedMouseY),
                                startRadius: 0,
                                endRadius: 150
                            )
                            .blendMode(.softLight)
                            .allowsHitTesting(false)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(
                                .white.opacity(isHovered ? 0.16 : 0),
                                lineWidth: 0.8
                            )
                    )
                    .grayscale(artworkGrayscale)
                    .opacity(artworkOpacity)
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
                    // 3D pivoting effect — only the artwork pivots, title stays flat
                    .rotation3DEffect(
                        .degrees(pivotingEnabled && isHovered ? tiltCombinedAngle : 0),
                        axis: tiltCombinedAxis,
                        anchor: .center,
                        perspective: tiltPerspective
                    )

                    if raEnabled && rom.raMatchStatus == "matched" {
                        Image(systemName: "trophy.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(AppColors.textOnAccent(for: AppColors.brandAccent.opacity(0.85), colorScheme: colorScheme))
                        .padding(4)
                        .background(AppColors.brandAccent.opacity(0.85))
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.3), radius: 2)
                        .padding(4)
                        .transition(.scale.combined(with: .opacity))
                    }

                    if isMultiSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundColor(AppColors.brandAccent)
                            .shadow(color: .black.opacity(0.3), radius: 2)
                            .padding(4)
                            .transition(.scale.combined(with: .opacity))
                    }
                }

                if isHovered, let menuContent = contextMenu {
                    ZStack {
                        Circle()
                            .fill(
                                AngularGradient(
                                    colors: [
                                        AppColors.brandAccent.opacity(0.85),
                                        AppColors.brandAccent,
                                        AppColors.brandAccent.opacity(0.85)
                                    ],
                                    center: .center
                                )
                            )
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .heavy))
                            .foregroundColor(.white)
                            .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                    }
                    .frame(width: 24, height: 24)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5)
                    )
                    .shadow(color: AppColors.brandAccent.opacity(0.4), radius: 4, y: 2)
                    .overlay(
                        Menu {
                            LibraryGridView.LazyContextMenuContent(build: { menuContent() })
                        } label: {
                            Circle()
                                .fill(Color.clear)
                                .contentShape(Circle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                    )
                    .opacity(0.7)
                    .padding(8)
                    .transition(.opacity.combined(with: .scale))
                }
            }
            .overlay(alignment: .bottom) {
                if !categoryBadges.isEmpty {
                    CategoryBadgesRow(badges: categoryBadges)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 4)
                }
            }
            .overlay(alignment: .topLeading) {
                if NewGamesPolicy.isNew(rom) {
                    NewBadgeView()
                        .padding(8)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .aspectRatio(effectiveFrameAspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity)

            Spacer()
                .frame(height: textBlockFixedPadding)

            VStack(alignment: .leading, spacing: 2) {
                Text(rom.displayName)
                    .font(.system(size: titleFontSize, weight: .semibold, design: .rounded))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundColor(titleColor)
                    .frame(maxWidth: .infinity, alignment: .center)

                if let systemName = systemSubtitle {
                    Text(systemName)
                        .font(.system(size: subtitleFontSize, weight: .regular, design: .rounded))
                        .foregroundColor(AppColors.textMuted(colorScheme))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .center)
                }

                if isHiddenItem, let mameType = rom.mameRomType {
                    HStack(spacing: 4) {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 9))
                            .foregroundColor(AppColors.textMuted(colorScheme))
                        Text(mameType.capitalized)
                            .font(.system(size: 9))
                            .foregroundColor(AppColors.textMuted(colorScheme))
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)

            if isSingleBoxTypeView {
                Spacer(minLength: 0)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isSingleBoxTypeView ? .top : .center)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(cardBackground)
        )
        .overlay(
            Group {
                if isLaunching {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(AppColors.brandAccent, lineWidth: 3)
                        .shadow(color: AppColors.brandAccent.opacity(0.5), radius: 8)
                } else {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(cardStrokeColor, lineWidth: cardStrokeWidth)
                }
            }
        )
        .overlay(alignment: .center) {
            if isLaunching {
                ProgressView()
                    .scaleEffect(0.8)
                    .tint(AppColors.brandAccent)
            }
        }
            .overlay(alignment: .center) {
                if isHovered, !isLaunching {
                GlassOrbPlayButton(
                    content: {
                        if let nsImage = image {
                            Image(nsImage: nsImage)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.secondary.opacity(0.3)
                        }
                    },
                    accent: AppColors.brandAccent,
                    action: {
                        guard !isLaunching else { return }
                        isLaunching = true
                        onDoubleClick?()
                    },
                    diameter: playButtonDiameter,
                    externalPointer: artworkFrameInCard.width > 0 ? CGSize(
                        width: ((mousePosition?.x ?? artworkFrameInCard.midX) - artworkFrameInCard.midX) / (artworkFrameInCard.width / 2),
                        height: ((mousePosition?.y ?? artworkFrameInCard.midY) - artworkFrameInCard.midY) / (artworkFrameInCard.height / 2)
                    ) : nil,
                    artworkFrame: artworkFrameInCard,
                    coordinateSpaceName: "gameCard"
                )
                .transition(.opacity)
                .accessibilityLabel(Text("Launch " + rom.displayName))
            }
        }
        .shadow(
            color: isLaunching
                ? AppColors.brandAccent.opacity(0.4)
                : isSelected
                ? AppColors.brandAccentSecondary.opacity(0.30)
                : isHovered
                ? AppColors.brandAccentSecondary.opacity(0.28)
                : Color.black.opacity(0.14),
            radius: isLaunching ? 14 : isSelected ? 9 : isHovered ? 12 : 7,
            y: isLaunching ? 0 : isHovered ? 6 : 3
        )
        .offset(y: isPressed ? -4 : 0)
    }

    @ViewBuilder
    private var artworkView: some View {
        if let nsImage = image, useFillBlurredRendering {
            artworkFillBlurred(nsImage)
        } else if isGroupView, let nsImage = image {
            artworkCropSquare(nsImage)
        } else {
            artworkDefault
        }
    }

    private var artworkDefault: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Color.clear
                if let nsImage = image {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .scaleEffect(isPressed ? 1.05 : 1)
                } else {
                    placeholderArt
                         .scaleEffect(isPressed ? 1.02 : 1)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            // Artwork lands asynchronously after the placeholder is already on
            // screen. Cross-fade the swap so a recycled or freshly loaded cell
            // settles instead of snapping from the system plate to the cover.
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: image != nil)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.10), lineWidth: 1))
        .shadow(color: Color.black.opacity(isPressed ? 0.35 : 0.20), radius: isPressed ? 9 : 5, x: 0, y: isPressed ? 5 : 3)
    }

    // Method 1: blurred fill. A blurred, oversized copy of the cover fills the
    // portrait frame, the sharp cover is drawn on top centered. Hides the dead
    // space around landscape covers without changing row height.
    //
    // Two background paths:
    //   - blurredFillImage set → display the pre-rasterized CoreImage blur.
    //     This is the steady-state case: a single GPU blit, no per-frame filter.
    //   - blurredFillImage nil   → fall back to SwiftUI `.blur` on the live
    //     thumbnail for the brief window before the async raster completes.
    private func artworkFillBlurred(_ nsImage: NSImage) -> some View {
        GeometryReader { geometry in
            let w = geometry.size.width
            let h = geometry.size.height
            ZStack {
                Color.black
                if let blurred = blurredFillImage {
                    Image(nsImage: blurred)
                        .resizable()
                        .scaledToFill()
                        .frame(width: w, height: h)
                        .clipped()
                        .opacity(0.85)
                } else {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: w, height: h)
                        .clipped()
                        .blur(radius: max(10, min(h, 280) * 0.08))
                        .opacity(0.85)
                }
                Color.black.opacity(0.25)
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: w, height: h)
                    .scaleEffect(isPressed ? 1.05 : 1)
            }
            .frame(width: w, height: h)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.10), lineWidth: 1))
        .shadow(color: Color.black.opacity(isPressed ? 0.35 : 0.20), radius: isPressed ? 9 : 5, x: 0, y: isPressed ? 5 : 3)
    }

    // Method 2: crop to square. fit-to-fill a square frame, center-cropping
    // any overflow. Portrait covers slice top/bottom, landscape slice
    // left/right. Box covers are unaffected.
    private func artworkCropSquare(_ nsImage: NSImage) -> some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            ZStack {
                Color.black
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipped()
                    .scaleEffect(isPressed ? 1.05 : 1)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.10), lineWidth: 1))
        .shadow(color: Color.black.opacity(isPressed ? 0.35 : 0.20), radius: isPressed ? 9 : 5, x: 0, y: isPressed ? 5 : 3)
    }

    private var placeholderArt: some View {
        ZStack {
            systemArtGradient
            VStack(spacing: 8) {
                if let sys = SystemDatabase.system(forID: rom.systemID ?? ""),
                   let img = sys.emuImage(size: 600) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 80, height: 80)
                } else {
                    Image(systemName: systemIcon)
                        .font(.system(size: 32))
                        .foregroundColor(.white.opacity(0.8))
                }

                Text(rom.displayName)
                    .font(.system(size: titleFontSize * 0.8))
                    .foregroundColor(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var systemIcon: String {
        SystemDatabase.system(forID: rom.systemID ?? "")?.iconName ?? "gamecontroller"
    }

    private var systemArtGradient: LinearGradient {
        let palette: [(Color, Color)] = [
            (Color(hue: 0.08, saturation: 0.55, brightness: 0.75), Color(hue: 0.06, saturation: 0.40, brightness: 0.55)),
            (Color(hue: 0.04, saturation: 0.50, brightness: 0.70), Color(hue: 0.03, saturation: 0.35, brightness: 0.50)),
            (Color(hue: 0.12, saturation: 0.50, brightness: 0.80), Color(hue: 0.10, saturation: 0.35, brightness: 0.60)),
            (Color(hue: 0.02, saturation: 0.55, brightness: 0.65), Color(hue: 0.01, saturation: 0.40, brightness: 0.45)),
            (Color(hue: 0.14, saturation: 0.45, brightness: 0.85), Color(hue: 0.12, saturation: 0.30, brightness: 0.65)),
            (Color(hue: 0.06, saturation: 0.55, brightness: 0.72), Color(hue: 0.05, saturation: 0.40, brightness: 0.52)),
            (Color(hue: 0.10, saturation: 0.45, brightness: 0.78), Color(hue: 0.08, saturation: 0.30, brightness: 0.58)),
            (Color(hue: 0.11, saturation: 0.50, brightness: 0.82), Color(hue: 0.09, saturation: 0.35, brightness: 0.62)),
        ]
        let hash = abs((rom.systemID ?? "x").hashValue)
        let colors = palette[hash % palette.count]
        return LinearGradient(colors: [colors.0.opacity(0.7), colors.1.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - On-Demand Box Art Resolution

extension GameCardView {
    nonisolated static func resolveBoxArtOnDemand(for rom: ROM) async -> URL? {
        let artPath = rom.boxArtLocalPath
        if FileManager.default.fileExists(atPath: artPath.path) {
            return artPath
        }
        return nil
    }
}

// MARK: - Support Views



struct CategoryBadgesRow: View {
  let badges: [GameCategory]

  var body: some View {
    HStack(spacing: 4) {
      ForEach(badges) { category in
        CategoryBadgeView(category: category, isCompact: badges.count > 1)
      }
    }
  }
}