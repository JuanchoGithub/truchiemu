import Foundation
import IOSurface
import Metal

/// Heap-allocated result holder for the synchronous XPC helpers. The reply
/// block must be able to write its value even if it arrives after the caller's
/// semaphore timed out and the caller returned — a stack local would then be
/// written past its lifetime. The box is retained by the closure, so the write
/// is always valid; the lock makes the timeout-race read safe.
private final class ResultBox<T> {
    private let lock = NSLock()
    private var _value: T?
    var value: T? {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); defer { lock.unlock() }; _value = newValue }
    }
}

/// Performs a synchronous XPC round-trip that replies with a single value,
/// blocking until the reply arrives or `timeout` elapses. Returns the reply
/// value, or nil on timeout / missing proxy. The generic `T` matches both
/// non-optional reply handlers (`Bool`, `Int`, …) and optional ones
/// (`Data?`, `String?`, …) via the boxed `T?` param.
private func xpcReplySync<T>(timeout: DispatchTimeInterval = .seconds(2),
                             _ call: (@escaping (T?) -> Void) -> Void) -> T? {
    let box = ResultBox<T>()
    let sem = DispatchSemaphore(value: 0)
    call { value in
        box.value = value
        sem.signal()
    }
    _ = sem.wait(timeout: .now() + timeout)
    return box.value
}

/// Performs a synchronous XPC round-trip that replies with no value (pure
/// acknowledgment). Returns true if the reply arrived before the timeout.
private func xpcReplySync(timeout: DispatchTimeInterval = .seconds(2),
                          _ call: (@escaping () -> Void) -> Void) -> Bool {
    let sem = DispatchSemaphore(value: 0)
    var replied = false
    call {
        replied = true
        sem.signal()
    }
    _ = sem.wait(timeout: .now() + timeout)
    return replied
}

final class XPCBridgeAdapter {
    static let shared = XPCBridgeAdapter()

    private let shmManager = SharedMemoryManager.shared
    private let videoManager = IOSurfaceVideoManager()
    private var sessionID: String = ""
    private var useXPC: Bool = true {
        didSet { g_xpcModeActive = ObjCBool(useXPC) }
    }
    private var useSharedMemory: Bool = false
    private var hasLoggedPoll = false

    // Cached `retro_system_av_info.aspect_ratio` for the XPC path.
    // The core updates this only via the `onGeometryChanged` delegate path
    // (level load, resolution switch); never during normal per-frame play.
    // Without this cache, `aspectRatio()` performs a synchronous XPC round
    // trip (DispatchSemaphore + 2s timeout) on every call — and the main
    // render thread calls it 2-3 times per frame. The cache is invalidated
    // both on `onGeometryChanged` (which delivers the new value directly as
    // its third parameter — no extra XPC fetch needed) and on `stop()` (so
    // a relaunch with a different ROM doesn't reuse the prior cache).
    // Lock-guarded because `aspectRatio()` is read from the main render
    // thread (`MetalCoordinator.draw()`, `BaseRunner.captureSize`) while
    // `onGeometryChanged` is dispatched on the XPC connection's target
    // queue. The non-XPC (`LibretroBridgeSwift`) branch skips the cache —
    // the in-process call is a plain pointer dereference with no XPC cost.
    private let aspectRatioCacheLock = NSLock()
    private var cachedAspectRatio: Float?
    private var cachedFPS: Double = 0

    private init() {
        g_xpcModeActive = ObjCBool(useXPC)
    }

    var isActive: Bool { useXPC }

    private var gameLoadedHandler: ((String, Bool) -> Void)?

    func registerGameLoadedCallback(handler: @escaping (String, Bool) -> Void) {
        guard useXPC else {
            LibretroBridgeSwift.registerGameLoadedCallback(handler: handler)
            return
        }
        gameLoadedHandler = handler
    }

    func createResizedSurface(width: Int, height: Int) -> IOSurface? {
        videoManager.createSurface(width: width, height: height, format: 1)
    }

    func enableXPCMode() {
        useXPC = true
        XPCConnectionManager.shared.connect()
    }

    func disableXPCMode() {
        useXPC = false
        shmManager.cleanup()
        videoManager.cleanup()
        XPCConnectionManager.shared.disconnect()
    }

    // MARK: - Launch & Lifecycle

    func launch(dylibPath: String, romPath: String, coreID: String, systemID: String?, romFilename: String?,
                 shaderDir: String?, videoCallback: @escaping (UnsafeRawPointer?, Int, Int, Int, Int) -> Void,
                 wiiControllerType: Int = 0,
                 dosDeviceType: UInt32 = 0,
                 initialState: Data? = nil,
                 initialSRAM: Data? = nil,
                 onFailure: ((String) -> Void)? = nil) {
        guard useXPC else {
            LoggerService.warning(category: "XPCBridgeAdapter", "launch() — XPC DISABLED, launching in-process (useXPC=false)")
            LibretroBridgeSwift.launch(
                dylibPath: dylibPath, romPath: romPath, coreID: coreID,
                systemID: systemID, romFilename: romFilename, shaderDir: shaderDir,
                wiiControllerType: wiiControllerType,
                dosDeviceType: dosDeviceType,
                initialState: initialState,
                initialSRAM: initialSRAM,
                videoCallback: videoCallback, onFailure: onFailure
            )
            return
        }

        if !XPCConnectionManager.shared.isConnected {
            XPCConnectionManager.shared.connect()
        }

        sessionID = String(Int(Date().timeIntervalSince1970) % 999999)
        let shmCreated = shmManager.createSharedMemory(sessionID: sessionID)
        useSharedMemory = shmCreated

        let saveDir = SaveDirectoryBridge.libretroSaveDirectoryPath()
        let sysDir = SaveDirectoryBridge.libretroSystemDirectoryPath()
        let lang = SystemPreferences.shared.systemLanguage.libretroRawValue
        let logLevel = Int(LoggerService.shared.currentLevel.coreLogLevelValue)

        guard let proxy = XPCConnectionManager.shared.remoteProxy else {
            onFailure?("XPC service not connected")
            return
        }

        if useSharedMemory {
            proxy.setSharedMemoryName(shmManager.sharedName) {}
        }

        let defaultSurface = videoManager.createSurface(width: 1024, height: 1024, format: 1)
        if let surface = defaultSurface {
            proxy.setIOSurfaceForVideo(surface) {}
        }

        let delegate = CoreClientDelegate.shared
        delegate.onGameLoaded = { [weak self] romPath, initialStateLoaded in
            self?.gameLoadedHandler?(romPath, initialStateLoaded)
        }
        delegate.onCoreFailed = { message in
            onFailure?(message)
        }
        delegate.onGeometryChanged = { [weak self] width, height, aspectRatio in
            // Cache the fresh aspect ratio so the main render thread's
            // frequent `aspectRatio()` reads don't need a sync XPC round
            // trip — the value is delivered directly here as the third
            // parameter, no extra fetch needed.
            self?.aspectRatioCacheLock.lock()
            self?.cachedAspectRatio = aspectRatio
            self?.aspectRatioCacheLock.unlock()
            guard let surface = self?.videoManager.createSurface(width: width, height: height, format: 1) else { return }
            XPCConnectionManager.shared.remoteProxy?.setIOSurfaceForVideo(surface) {}
        }
        delegate.onRcheevosAchievementTriggered = { [weak self] id in
            self?.onRcheevosAchievementTriggered?(id)
        }
        delegate.onRcheevosAchievementProgress = { [weak self] id, value in
            self?.onRcheevosAchievementProgress?(id, value)
        }
        delegate.onRcheevosChallengeStarted = { [weak self] id in
            self?.onRcheevosChallengeStarted?(id)
        }
        delegate.onRcheevosChallengeCancelled = { [weak self] id in
            self?.onRcheevosChallengeCancelled?(id)
        }
        delegate.onRcheevosRichPresence = { [weak self] message in
            self?.onRcheevosRichPresence?(message)
        }

        proxy.launch(
        dylibPath: dylibPath, romPath: romPath, coreID: coreID,
        systemID: systemID, romFilename: romFilename, shaderDir: shaderDir,
        saveDirectory: saveDir, systemDirectory: sysDir,
        language: lang, logLevel: logLevel, wiiControllerType: wiiControllerType, dosDeviceType: Int(dosDeviceType),
        initialState: initialState, initialSRAM: initialSRAM
        ) { success, errorMessage in
            if !success {
                onFailure?(errorMessage ?? "Unknown error")
            }
        }

        if let pending = pendingRcheevosTriggers {
            sendRcheevosTriggers(pending, richPresenceScript: pendingRichPresenceScript, proxy: proxy)
            pendingRcheevosTriggers = nil
            pendingRichPresenceScript = nil
        }

        if useSharedMemory {
            startFramePolling(videoCallback: videoCallback)
        }
    }

    private var framePollingTimer: DispatchSourceTimer?

    private func startFramePolling(videoCallback: @escaping (UnsafeRawPointer?, Int, Int, Int, Int) -> Void) {
        let queue = DispatchQueue(label: "truchiemu.framepoll", qos: .userInteractive)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(4))
        timer.setEventHandler { [weak self] in
            self?.pollSharedMemoryForFrame(videoCallback: videoCallback)
        }
        timer.resume()
        framePollingTimer = timer
    }

    private func pollSharedMemoryForFrame(videoCallback: @escaping (UnsafeRawPointer?, Int, Int, Int, Int) -> Void) {
        guard let shm = shmManager.sharedMemory else { return }
        guard xpc_shm_load_frameReady(shm) == 1 else { return }
        xpc_shm_store_frameReady(shm, 0)

        let width = Int(shm.pointee.videoWidth)
        let height = Int(shm.pointee.videoHeight)
        let format = Int(shm.pointee.videoFormat)
        let pitch = Int(shm.pointee.videoPitch)

        if !hasLoggedPoll {
            hasLoggedPoll = true
            LoggerService.info(category: "XPC", "poll: \(width)x\(height) pitch=\(pitch) format=\(format)")
        }

        if let surface = videoManager.getCurrentSurface() {
            surface.lock(options: [], seed: nil)
            let baseAddress = surface.baseAddress
            let surfacePitch = surface.bytesPerRow
            videoCallback(baseAddress.assumingMemoryBound(to: UInt8.self), width, height, surfacePitch, format)
            surface.unlock(options: [], seed: nil)
        }
    }

    func stop() {
        guard useXPC else {
            LibretroBridgeSwift.stop()
            return
        }
        framePollingTimer?.cancel()
        framePollingTimer = nil
        XPCConnectionManager.shared.remoteProxy?.stop {}
        XPCConnectionManager.shared.disconnect()
        shmManager.cleanup()
        videoManager.cleanup()

        let delegate = CoreClientDelegate.shared
        delegate.onVideoFrame = nil
        delegate.onAudioAvailable = nil
        delegate.onGameLoaded = nil
        delegate.onCoreFailed = nil
        delegate.onGeometryChanged = nil
        delegate.onRotationChanged = nil
        delegate.onCoreOptionsV1 = nil
        delegate.onCoreOptionsV2 = nil
        delegate.onRcheevosAchievementTriggered = nil
        delegate.onRcheevosAchievementProgress = nil
        delegate.onRcheevosChallengeStarted = nil
        delegate.onRcheevosChallengeCancelled = nil
        gameLoadedHandler = nil

        // Drop prior session's aspect cache so the next launch's stale
        // value isn't returned before the new core fires its first
        // `onGeometryChanged` callback.
        aspectRatioCacheLock.lock()
        cachedAspectRatio = nil
        cachedFPS = 0
        aspectRatioCacheLock.unlock()
        hasLoggedPoll = false
    }

    func waitForCompletion() {
        guard !useXPC else { return }
        LibretroBridgeSwift.waitForCompletion()
    }

    // MARK: - Input (hot path — uses shared memory when available)

    func setKeyState(retroID: Int, player: Int = 0, pressed: Bool) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            xpc_shm_set_input_state(shm, Int32(player), Int32(retroID), pressed ? 1 : 0)
            return
        }
        guard useXPC else { LibretroBridgeSwift.setKeyState(retroID: retroID, player: player, pressed: pressed); return }
        XPCConnectionManager.shared.remoteProxy?.setKeyState(Int32(retroID), player: Int32(player), pressed: pressed) {}
    }

    func setAnalogState(_ index: Int, id: Int, value: Int32, player: Int = 0) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            xpc_shm_set_analog_state(shm, Int32(player), Int32(index), Int32(id), Int16(value))
            return
        }
        guard useXPC else { LibretroBridgeSwift.setAnalogState(index, id: id, value: value); return }
        XPCConnectionManager.shared.remoteProxy?.setAnalogState(player: Int32(player), stick: Int32(index), axis: Int32(id), value: value) {}
    }

    func setAnalogButtonState(retroID: Int, value: Int32, player: Int = 0) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            xpc_shm_set_analog_button(shm, Int32(player), Int32(retroID), Int16(clamping: value))
            return
        }
        guard useXPC else { LibretroBridgeSwift.setAnalogButtonState(retroID: retroID, player: player, value: value); return }
        XPCConnectionManager.shared.remoteProxy?.setAnalogButtonState(Int32(retroID), player: Int32(player), value: value) {}
    }

    /// Releases every joypad button and zeroes sticks for all players.
    /// The gamepad value handlers drop releases while the gamepad toolbar is
    /// open. Start+Select stay pressed in the core. Pressing A+B next then
    /// looks like a soft reset in many games. Call on toolbar open and close.
    func clearAllJoypadInputs() {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            for player in 0..<4 {
                for id in 0..<32 {
                    xpc_shm_set_input_state(shm, Int32(player), Int32(id), 0)
                    xpc_shm_set_analog_button(shm, Int32(player), Int32(id), 0)
                }
                for stick in 0..<2 {
                    for axis in 0..<2 {
                        xpc_shm_set_analog_state(shm, Int32(player), Int32(stick), Int32(axis), 0)
                    }
                }
            }
            return
        }
        guard useXPC else {
            for player in 0..<4 {
                for id in 0..<32 {
                    LibretroBridgeSwift.setKeyState(retroID: id, player: player, pressed: false)
                    LibretroBridgeSwift.setAnalogButtonState(retroID: id, player: player, value: 0)
                }
                for stick in 0..<2 {
                    for axis in 0..<2 {
                        LibretroBridgeSwift.setAnalogState(player: player, stick: stick, axis: axis, value: 0)
                    }
                }
            }
            return
        }
        for player in 0..<4 {
            for id in 0..<32 {
                XPCConnectionManager.shared.remoteProxy?.setKeyState(Int32(id), player: Int32(player), pressed: false) {}
                XPCConnectionManager.shared.remoteProxy?.setAnalogButtonState(Int32(id), player: Int32(player), value: 0) {}
            }
            for stick in 0..<2 {
                for axis in 0..<2 {
                    XPCConnectionManager.shared.remoteProxy?.setAnalogState(player: Int32(player), stick: Int32(stick), axis: Int32(axis), value: 0) {}
                }
            }
        }
    }

    func setTurboState(turboIdx: Int, active: Bool, targetButton: Int, player: Int = 0) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            xpc_shm_set_turbo_active(shm, Int32(player), Int32(turboIdx), active)
            xpc_shm_set_turbo_fireButton(shm, Int32(player), Int32(turboIdx), Int32(targetButton))
            return
        }
        guard useXPC else { LibretroBridgeSwift.setTurboState(turboIdx: turboIdx, active: active, targetButton: targetButton); return }
        XPCConnectionManager.shared.remoteProxy?.setTurboState([Int32(turboIdx), active ? 1 : 0, Int32(targetButton)]) {}
    }

    // MARK: - Keyboard / Mouse / Pointer (shared memory when available)

    func dispatchKeyboardEvent(keycode: UInt32, character: UInt32, modifiers: UInt32, down: Bool) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            xpc_shm_set_keyboard_state(shm, Int32(keycode), down)
        }
        guard useXPC else { LibretroBridgeSwift.dispatchKeyboardEvent(keycode: keycode, character: character, modifiers: modifiers, down: down); return }
        XPCConnectionManager.shared.remoteProxy?.dispatchKeyboardEvent(keycode: keycode, character: character, modifiers: modifiers, down: down) {}
    }

    func setMouseDeltaX(_ dx: Int16, y dy: Int16) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            shm.pointee.mouse.delta_x = dx
            shm.pointee.mouse.delta_y = dy
            return
        }
        guard useXPC else { LibretroBridgeSwift.setMouseDeltaX(dx, y: dy); return }
        LoggerService.warning(category: "XPCBridgeAdapter", "setMouseDeltaX without shared memory — XPC proxy path not implemented for mouse input")
    }

    func addMouseDelta(_ dx: Int16, y dy: Int16) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            let newX = Int32(shm.pointee.mouse.delta_x) + Int32(dx)
            let newY = Int32(shm.pointee.mouse.delta_y) + Int32(dy)
            shm.pointee.mouse.delta_x = Int16(max(-32767, min(32767, newX)))
            shm.pointee.mouse.delta_y = Int16(max(-32767, min(32767, newY)))
            return
        }
        guard useXPC else { LibretroBridgeSwift.addMouseDelta(dx, y: dy); return }
        LoggerService.warning(category: "XPCBridgeAdapter", "addMouseDelta without shared memory — XPC proxy path not implemented for mouse input")
    }

    func setMouseButton(_ button: Int, pressed: Bool) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            if button == 0 {
                if pressed { shm.pointee.mouse.buttons |= 1 } else { shm.pointee.mouse.buttons &= ~1 }
            } else if button == 1 {
                if pressed { shm.pointee.mouse.buttons |= 2 } else { shm.pointee.mouse.buttons &= ~2 }
            } else if button == 2 {
                if pressed { shm.pointee.mouse.buttons |= 4 } else { shm.pointee.mouse.buttons &= ~4 }
            }
            return
        }
        guard useXPC else { LibretroBridgeSwift.setMouseButton(button, pressed: pressed); return }
        LoggerService.warning(category: "XPCBridgeAdapter", "setMouseButton without shared memory — XPC proxy path not implemented for mouse input")
    }

    func addMouseWheelDelta(_ delta: Int16) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            shm.pointee.mouse.wheel_delta += delta
            return
        }
        guard useXPC else { LibretroBridgeSwift.addMouseWheelDelta(delta); return }
        LoggerService.warning(category: "XPCBridgeAdapter", "addMouseWheelDelta without shared memory — XPC proxy path not implemented for mouse input")
    }

    func resetMouseDeltas() {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            shm.pointee.mouse.delta_x = 0
            shm.pointee.mouse.delta_y = 0
            shm.pointee.mouse.wheel_delta = 0
            return
        }
        guard useXPC else { LibretroBridgeSwift.resetMouseDeltas(); return }
        LoggerService.warning(category: "XPCBridgeAdapter", "resetMouseDeltas without shared memory — XPC proxy path not implemented for mouse input")
    }

    func setAbsoluteMousePosition(_ x: Int16, y: Int16, override: Bool) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            shm.pointee.mouse.absolute_position_override = override
            shm.pointee.mouse.absolute_x = x
            shm.pointee.mouse.absolute_y = y
            return
        }
        guard useXPC else { LibretroBridgeSwift.setAbsoluteMousePosition(x, y: y, override: override); return }
        LoggerService.warning(category: "XPCBridgeAdapter", "setAbsoluteMousePosition without shared memory — XPC proxy path not implemented")
    }

    func setPointerPosition(_ x: Int16, y: Int16, pressed: Bool) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            shm.pointee.pointer.pointer_x = x
            shm.pointee.pointer.pointer_y = y
            shm.pointee.pointer.pointer_pressed = pressed
            return
        }
        guard useXPC else { LibretroBridgeSwift.setPointerPosition(x, y: y, pressed: pressed); return }
        LoggerService.warning(category: "XPCBridgeAdapter", "setPointerPosition without shared memory — XPC proxy path not implemented for pointer input")
    }

    func setAnalogMouseConfig(player: Int, enabled: Bool, sensitivity: Float, deadzone: Float, stickIndex: Int) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            xpc_shm_set_analog_mouse_config(shm, Int32(player), enabled, sensitivity, deadzone, Int32(stickIndex))
            return
        }
        guard useXPC else {
            LibretroBridgeSwift.setAnalogAsMouseEnabled(enabled, forPlayer: player)
            LibretroBridgeSwift.setAnalogAsMouseSensitivity(sensitivity, forPlayer: player)
            LibretroBridgeSwift.setAnalogAsMouseDeadzone(deadzone, forPlayer: player)
            LibretroBridgeSwift.setAnalogAsMouseStick(stickIndex, forPlayer: player)
            return
        }
        LoggerService.warning(category: "XPCBridgeAdapter", "setAnalogMouseConfig without shared memory — unsupported")
    }

    func setAnalogMouseDeltaX(_ dx: Int16, y dy: Int16) {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            shm.pointee.mouse.analog_mouse_delta_x = dx
            shm.pointee.mouse.analog_mouse_delta_y = dy
            return
        }
        guard useXPC else { LibretroBridgeSwift.setAnalogMouseDeltaX(dx, y: dy); return }
        LoggerService.warning(category: "XPCBridgeAdapter", "setAnalogMouseDelta without shared memory — unsupported")
    }

    // MARK: - State / Settings (XPC async)

    func setPaused(_ paused: Bool) {
        guard useXPC else {
            LibretroBridgeSwift.setPaused(paused)
            return
        }
        if useSharedMemory, let shm = shmManager.sharedMemory {
            shm.pointee.isPaused = paused
        }
        XPCConnectionManager.shared.remoteProxy?.setPaused(paused) {}
    }

    func setSpeedMultiplier(_ multiplier: Float) {
        guard useXPC else {
            LibretroBridgeSwift.setSpeedMultiplier(multiplier)
            return
        }
        ensureXPCConnection()
        let replied = xpcReplySync(timeout: .milliseconds(500)) {
            XPCConnectionManager.shared.remoteProxy?.setSpeedMultiplier(multiplier, reply: $0)
        }
        if replied {
            #if LOG_DEBUG
            LoggerService.debug(category: "TimeMachine", "setSpeedMultiplier reply ok")
            #endif
        } else {
            LoggerService.warning(category: "TimeMachine", "setSpeedMultiplier XPC reply timed out")
        }
    }

    func resetGame() {
        guard useXPC else {
            LibretroBridgeSwift.resetGame()
            return
        }
        XPCConnectionManager.shared.remoteProxy?.resetGame {}
    }

    func setRewindEnabled(_ enabled: Bool, captureInterval: UInt32) {
        guard useXPC else {
            LibretroBridgeSwift.setRewindEnabled(enabled, captureInterval: captureInterval)
            return
        }
        ensureXPCConnection()
        XPCConnectionManager.shared.remoteProxy?.setRewindEnabled(enabled, captureInterval: captureInterval) {}
    }

    func setStateCaptureCallback(_ callback: ((Data, UInt64) -> Void)?) {
        if !useXPC {
            if let callback {
                LibretroBridgeSwift.setStateCaptureCallback(callback)
            }
            return
        }

        capturedStatePollTimer?.invalidate()
        capturedStatePollTimer = nil
        capturedStateLastFrame = 0

        if let callback {
            capturedStateCallback = callback
            ensureXPCConnection()
            // Poll the XPC service at ~40Hz for newly captured states. The
            // run loop produces ~20 captures/sec (every 3 frames at 60fps);
            // polling faster than the production rate gives jitter margin so
            // the service's pending-queue cap (CoreHostService.maxPendingStates)
            // doesn't drop snapshots when the UI is briefly busy. Each poll
            // drains every queued state via drainCapturedState — both the
            // trigger timer here and the self-reentrancy keep the queue
            // empty in steady state.
            let timer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
                self?.pollCapturedState()
            }
            RunLoop.main.add(timer, forMode: .common)
            capturedStatePollTimer = timer
        } else {
            capturedStateCallback = nil
            XPCConnectionManager.shared.remoteProxy?.setRewindEnabled(false, captureInterval: 3) {}
        }
    }

    private var capturedStatePollTimer: Timer?
    private var capturedStateCallback: ((Data, UInt64) -> Void)?
    private var capturedStateLastFrame: UInt64 = 0
    // Prevents interleaved drain strands. The default NSXPCConnection
    // dispatch queue is concurrent, so two 25 ms timer ticks could fire
    // two drainCapturedState rounds that issue concurrent
    // consumeCapturedState XPC calls — whose replies may then interleave
    // (out-of-order) and cause a captured state to be skipped between
    // them. Serialize drains: a second tick is a no-op if one is in
    // flight. Mutated only on the main RunLoop (timer) and on the XPC
    // reply queue (closure), so access is guarded by this lock.
    private let drainInFlightLock = NSLock()
    private var drainInFlight = false

    /// Kick a drain round. The 25 ms poll timer fires this; each round pulls
    /// every currently-queued state out of the XPC service via re-entrant
    /// consumeCapturedState calls, so we don't maintain the old 1-per-tick
    /// limiter (which dropped captures whenever the service's queue
    /// momentarily held more than the timer could consume). Only one drain
    /// strand may run at a time to keep reply ordering deterministic.
    private func pollCapturedState() {
        drainInFlightLock.lock()
        if drainInFlight {
            drainInFlightLock.unlock()
            return
        }
        drainInFlight = true
        drainInFlightLock.unlock()
        drainCapturedState()
    }

    private func drainCapturedState() {
        guard capturedStateCallback != nil else {
            endDrain()
            return
        }
        guard let proxy = XPCConnectionManager.shared.remoteProxy else {
            endDrain()
            return
        }
        proxy.consumeCapturedState { [weak self] state, frameIndex in
            guard let self else { return }
            if let state {
                // The watermark filter keeps us from re-pushing the same
                // state if captures cycle around the buffer. setFrameCount
                // rewinds this watermark in lock-step with the engine clock
                // (see setFrameCount), so a legit post-rewind capture with
                // frameIndex > watermark always passes. A rejection here is
                // a real anomaly worth logging — not the expected post-rewind
                // behavior (that prior silent rejection was the root cause of
                // the "double rewind loses the 30..45 region" bug).
                if frameIndex > self.capturedStateLastFrame {
                    self.capturedStateLastFrame = frameIndex
                    self.capturedStateCallback?(state, frameIndex)
                } else {
                    #if LOG_DEBUG
                    LoggerService.debug(category: "TimeMachine", "pollCapturedState: rejected stale capture frameIndex=\(frameIndex) lastFrame=\(self.capturedStateLastFrame)")
                    #endif
                }
                // Keep draining — there may be more queued states. Re-entry
                // happens on the XPC reply queue, not on the call stack, so
                // no risk of unbounded recursion; the chain terminates when
                // the service returns nil (empty queue).
                self.drainCapturedState()
            } else {
                self.endDrain()
            }
        }
    }

    private func endDrain() {
        drainInFlightLock.lock()
        drainInFlight = false
        drainInFlightLock.unlock()
    }

    func flushAudio() {
        guard useXPC else {
            LibretroBridgeSwift.flushAudio()
            return
        }
        ensureXPCConnection()
        XPCConnectionManager.shared.remoteProxy?.flushAudio() {}
    }

    func runSingleFrame() {
        guard useXPC else {
            LibretroBridgeSwift.runSingleFrame()
            return
        }
        ensureXPCConnection()
        XPCConnectionManager.shared.remoteProxy?.runSingleFrame() {}
    }

    func setFrameCount(_ frameCount: UInt64) {
        guard useXPC else {
            LibretroBridgeSwift.setFrameCount(frameCount)
            return
        }
        ensureXPCConnection()
        // setFrameCount rewinds the engine's _frameCount backward (e.g. on
        // exit from Time Machine scrub at an earlier frame). The drain-
        // CapturedState watermark filter drops captures with frameIndex <=
        // lastFrame, so the watermark must be lowered in lock-step with the
        // engine clock — otherwise every post-rewind capture gets silently
        // filtered. This was the root cause of "double rewind loses the
        // 30..45 region": resume play pushed captures at frame 902, 905, …
        // but capturedStateLastFrame stayed at the pre-rewind ~1799.
        //
        // setFrameCount runs on @MainActor (exitTimeMachineMode) and
        // drainCapturedState runs on the main RunLoop — both serialized on
        // the main thread, so no synchronization needed.
        capturedStateLastFrame = frameCount
        XPCConnectionManager.shared.remoteProxy?.setFrameCount(frameCount) {}
    }

    private func ensureXPCConnection() {
        if !XPCConnectionManager.shared.isConnected {
            XPCConnectionManager.shared.connect()
        }
    }

    func isPaused() -> Bool {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            return shm.pointee.isPaused
        }
        guard useXPC else { return LibretroBridgeSwift.isPaused() }
        return xpcReplySync(timeout: .milliseconds(500)) {
            XPCConnectionManager.shared.remoteProxy?.isPaused(reply: $0)
        } ?? false
    }

    func currentRotation() -> Int {
        if useSharedMemory, let shm = shmManager.sharedMemory {
            return Int(shm.pointee.currentRotation)
        }
        guard useXPC else { return LibretroBridgeSwift.currentRotation() }
        return xpcReplySync(timeout: .milliseconds(500)) {
            XPCConnectionManager.shared.remoteProxy?.getCurrentRotation(reply: $0)
        } ?? 0
    }

    func aspectRatio() -> Float {
        guard useXPC else { return LibretroBridgeSwift.aspectRatio() }
        // Fast path: read the cached value set by `onGeometryChanged`.
        // The cache is populated lazily on the first geometry-changed
        // callback and updated on subsequent ones; until the first
        // callback fires, fall through to the synchronous XPC fetch
        // (which is also what populates the cache on miss so the next
        // caller doesn't pay again).
        aspectRatioCacheLock.lock()
        let cached = cachedAspectRatio
        aspectRatioCacheLock.unlock()
        if let cached = cached { return cached }

        let result = xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.getAspectRatio(reply: $0)
        }
        if let result, result > 0.0 {
            aspectRatioCacheLock.lock()
            cachedAspectRatio = result
            aspectRatioCacheLock.unlock()
        }
        return result ?? 0
    }

    func audioSampleRate() -> Double {
        guard useXPC else { return LibretroBridgeSwift.audioSampleRate() }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.getAudioSampleRate(reply: $0)
        } ?? 44100.0
    }

    func fps() -> Double {
        guard useXPC else { return LibretroBridgeSwift.fps() }
        // FPS is fixed for the session; cache the first successful reply so
        // the render thread does not pay a synchronous XPC round trip.
        aspectRatioCacheLock.lock()
        let cached = cachedFPS
        aspectRatioCacheLock.unlock()
        if cached > 0 { return cached }

        let result = xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.getFPS(reply: $0)
        }
        if let result, result > 0 {
            aspectRatioCacheLock.lock()
            cachedFPS = result
            aspectRatioCacheLock.unlock()
        }
        return result ?? 0
    }

    // MARK: - Save States (XPC async with semaphore for sync needs)

    func serializeSize() -> Int {
        guard useXPC else { return LibretroBridgeSwift.serializeSize() }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.serializeSize(reply: $0)
        } ?? 0
    }

    func serializeState() -> Data? {
        guard useXPC else { return LibretroBridgeSwift.serializeState() }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.serializeState(reply: $0)
        }
    }

    func unserializeState(_ data: Data) -> Bool {
        guard useXPC else { return LibretroBridgeSwift.unserializeState(data) }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.unserializeState(data, reply: $0)
        } ?? false
    }

    // MARK: - SRAM

    func getSaveRAMData() -> Data? {
        guard useXPC else { return LibretroBridgeSwift.getSaveRAMData() }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.getSaveRAMData(reply: $0)
        }
    }

    func loadSaveRAMData(_ data: Data) -> Bool {
        guard useXPC else { return LibretroBridgeSwift.loadSaveRAMData(data) }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.loadSaveRAMData(data, reply: $0)
        } ?? false
    }

    // MARK: - Raw Memory (facing detection)

    /// Reads a dword from the core's system RAM at each CPU address. Returns an
    /// empty dictionary when the service is unavailable or replies with a
    /// different length. Used by `FacingMemory` at 20 Hz, never per frame.
    func readMemoryDwords(_ addresses: [UInt32], ramMask: UInt32?, ramBase: UInt32? = nil,
                          alignment: Int) -> [UInt32: UInt32] {
        guard !addresses.isEmpty else { return [:] }
        guard useXPC else { return [:] }

        let numbers = addresses.map { NSNumber(value: $0) }
        guard let data = xpcReplySync(timeout: .seconds(2), { (reply: @escaping (Data?) -> Void) in
            XPCConnectionManager.shared.remoteProxy?.readMemoryDwords(
                numbers,
                ramMask: NSNumber(value: ramMask ?? 0),
                ramBase: NSNumber(value: ramBase ?? 0),
                alignment: NSNumber(value: alignment),
                reply: reply)
        }), data.count == addresses.count * 4 else {
            return [:]
        }

        var result: [UInt32: UInt32] = [:]
        data.withUnsafeBytes { raw in
            for (index, address) in addresses.enumerated() {
                let value = raw.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
                // 0xFFFFFFFF marks an address outside the RAM block.
                if value != .max { result[address] = value }
            }
        }
        return result
    }

    func saveDirectoryPath() -> String {
        return SaveDirectoryBridge.libretroSaveDirectoryPath()
    }

    // MARK: - Core Options

    func getOptionValue(forKey key: String) -> String? {
        guard useXPC else { return LibretroBridgeSwift.getOptionValue(forKey: key) }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.getOptionValue(forKey: key, reply: $0)
        }
    }

    func setOptionValue(_ value: String, forKey key: String) {
        guard useXPC else {
            LibretroBridgeSwift.setOptionValue(value, forKey: key)
            return
        }
        XPCConnectionManager.shared.remoteProxy?.setOptionValue(value, forKey: key) {}
    }

    func setControllerPortDevice(_ port: Int, device: Int) {
        guard useXPC else {
            LibretroBridgeSwift.setControllerPortDevice(UInt32(port), device: UInt32(device))
            return
        }
        XPCConnectionManager.shared.remoteProxy?.setControllerPortDevice(port: port, device: device) {}
    }

    func setVariablesUpdated() {
        guard useXPC else {
            LibretroBridgeSwift.setVariablesUpdated()
            return
        }
        XPCConnectionManager.shared.remoteProxy?.setVariablesUpdated() {}
    }

    func setGenesisDeviceType(_ deviceType: UInt32) {
        guard useXPC else {
            LibretroBridgeSwift.setGenesisDeviceType(deviceType)
            return
        }
        XPCConnectionManager.shared.remoteProxy?.setGenesisDeviceType(Int(deviceType)) {}
    }

    func setWiiControllerType(_ deviceType: UInt32) {
        guard useXPC else {
            LibretroBridgeSwift.setWiiControllerType(deviceType)
            return
        }
        XPCConnectionManager.shared.remoteProxy?.setWiiControllerType(Int(deviceType)) {}
    }

    func setDOSDeviceType(_ deviceType: UInt32) {
        guard useXPC else {
            LibretroBridgeSwift.setDOSDeviceType(deviceType)
            return
        }
        XPCConnectionManager.shared.remoteProxy?.setDOSDeviceType(Int(deviceType)) {}
    }

    func setOptions(_ options: [String: String]) {
        guard useXPC else {
            for (key, value) in options {
                LibretroBridgeSwift.setOptionValue(value, forKey: key)
            }
            return
        }
        XPCConnectionManager.shared.remoteProxy?.setOptions(options) {}
    }

    func getOptionsDictionary() -> [String: Any]? {
        guard useXPC else { return LibretroBridgeSwift.getOptionsDictionary() }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.getOptionsDictionary(reply: $0)
        }
    }

    func getCategoriesDictionary() -> [String: Any]? {
        guard useXPC else { return LibretroBridgeSwift.getCategoriesDictionary() }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.getCategoriesDictionary(reply: $0)
        }
    }

    func getInputDescriptorsDictionary() -> [String: Any]? {
        guard useXPC else { return LibretroBridge.getInputDescriptorsDictionary() }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.getInputDescriptorsDictionary(reply: $0)
        }
    }

    func loadCoreForOptions(dylibPath: String, coreID: String, romPath: String?) {
        guard useXPC else {
            LibretroBridgeSwift.loadCoreForOptions(dylibPath, coreID: coreID, romPath: romPath)
            return
        }
        if !XPCConnectionManager.shared.isConnected {
            XPCConnectionManager.shared.connect()
        }
        _ = xpcReplySync(timeout: .seconds(5)) {
            XPCConnectionManager.shared.remoteProxy?.loadCoreForOptions(dylibPath: dylibPath, coreID: coreID, romPath: romPath, reply: $0)
        }
    }

    func isCoreLoadedForOptions() -> Bool {
        guard useXPC else { return LibretroBridgeSwift.isCoreLoadedForOptions() }
        return xpcReplySync(timeout: .seconds(2)) {
            XPCConnectionManager.shared.remoteProxy?.isCoreLoadedForOptions(reply: $0)
        } ?? false
    }

    // MARK: - Cheats

    func applyCheats(_ cheats: [[String: Any]]) {
        guard useXPC else {
            LibretroBridgeSwift.applyCheats(cheats)
            return
        }
        XPCConnectionManager.shared.remoteProxy?.applyCheats(cheats) {}
    }

    func applyDirectMemoryCheats(_ cheats: [[String: Any]]) {
        guard useXPC else {
            LibretroBridgeSwift.applyDirectMemoryCheats(cheats)
            return
        }
        XPCConnectionManager.shared.remoteProxy?.applyDirectMemoryCheats(cheats) {}
    }

    // MARK: - Language / Log Level

    func setLanguage(_ language: Int) {
        guard useXPC else {
            LibretroBridgeSwift.setLanguage(language)
            return
        }
        XPCConnectionManager.shared.remoteProxy?.setLanguage(language) {}
    }

    func setLogLevel(_ level: Int) {
        guard useXPC else {
            LibretroBridgeSwift.setLogLevel(level)
            return
        }
        XPCConnectionManager.shared.remoteProxy?.setLogLevel(level) {}
    }

    func setAppLogLevel(_ rawValue: String) {
        guard useXPC else {
            if let level = LogLevel(rawValue: rawValue) {
                LoggerService.shared.setLevel(level)
            }
            return
        }
        XPCConnectionManager.shared.remoteProxy?.setAppLogLevel(rawValue) {}
    }

    // MARK: - RetroAchievements (rcheevos)

    /// Public event callbacks. In XPC mode the XPC service's rcheevos runtime
    /// fires these via `CoreClientDelegate`; in non-XPC mode the local runtime
    /// fires them directly. The runner wires these to RetroAchievementsService.
    var onRcheevosAchievementTriggered: ((Int) -> Void)?
    var onRcheevosAchievementProgress: ((Int, Int) -> Void)?
    var onRcheevosChallengeStarted: ((Int) -> Void)?
    var onRcheevosChallengeCancelled: ((Int) -> Void)?
    var onRcheevosRichPresence: ((String) -> Void)?

/// Local rcheevos runtime for non-XPC mode (headless / option discovery).
private var localRcheevosRuntime: RcheevosRuntime?
private var pendingRcheevosTriggers: [RcheevosAchievementTrigger]?
private var pendingRichPresenceScript: String?

func loadRcheevosAchievements(_ triggers: [RcheevosAchievementTrigger], richPresenceScript: String? = nil) {
    guard useXPC else {
        let runtime = RcheevosRuntime()
        wireLocalRcheevosCallbacks(runtime)
        runtime.loadGame(triggers: triggers)
        if let script = richPresenceScript {
            runtime.activateRichPresence(script: script)
        }
        localRcheevosRuntime = runtime
        return
    }
    guard let proxy = XPCConnectionManager.shared.remoteProxy else {
        pendingRcheevosTriggers = triggers
        pendingRichPresenceScript = richPresenceScript
        LoggerService.info(category: "XPCBridgeAdapter", "Stashing \(triggers.count) rcheevos triggers (proxy not ready)")
        return
    }
    sendRcheevosTriggers(triggers, richPresenceScript: richPresenceScript, proxy: proxy)
}

private func sendRcheevosTriggers(_ triggers: [RcheevosAchievementTrigger], richPresenceScript: String?, proxy: CoreHostProtocol) {
    let dicts: [[String: Any]] = triggers.map { entry in
        [
            "id": Int(entry.id),
            "title": entry.title,
            "trigger": entry.trigger,
            "isUnlocked": entry.isUnlocked,
        ]
    }
    LoggerService.info(category: "XPCBridgeAdapter", "Sending \(dicts.count) rcheevos triggers to XPC service")
    proxy.loadRcheevosAchievements(dicts, richPresenceScript: richPresenceScript) { reply in
            if let reply = reply, let ok = reply["ok"] as? Bool, !ok {
                let err = (reply["error"] as? String) ?? "unknown"
                LoggerService.error(category: "XPCBridgeAdapter", "loadRcheevosAchievements failed: \(err)")
            } else {
                LoggerService.info(category: "XPCBridgeAdapter", "loadRcheevosAchievements reply: ok")
            }
        }
    }

    func resetRcheevosTriggers() {
        guard useXPC else {
            localRcheevosRuntime?.resetTriggers()
            return
        }
        XPCConnectionManager.shared.remoteProxy?.resetRcheevosTriggers {}
    }

    func deactivateRcheevosAchievement(id: Int) {
        guard useXPC else {
            localRcheevosRuntime?.deactivateAchievement(id: UInt32(id))
            return
        }
        XPCConnectionManager.shared.remoteProxy?.deactivateRcheevosAchievement(id: id) {}
    }

    func deactivateRcheevos() {
        guard useXPC else {
            localRcheevosRuntime?.deactivateAllAchievements()
            localRcheevosRuntime = nil
            return
        }
        XPCConnectionManager.shared.remoteProxy?.deactivateRcheevos {}
    }

    private func wireLocalRcheevosCallbacks(_ runtime: RcheevosRuntime) {
        runtime.onAchievementTriggered = { [weak self] id in
            self?.onRcheevosAchievementTriggered?(id)
        }
        runtime.onAchievementProgress = { [weak self] id, value in
            self?.onRcheevosAchievementProgress?(id, value)
        }
        runtime.onChallengeStarted = { [weak self] id in
            self?.onRcheevosChallengeStarted?(id)
        }
        runtime.onChallengeCancelled = { [weak self] id in
            self?.onRcheevosChallengeCancelled?(id)
        }
    }
}

