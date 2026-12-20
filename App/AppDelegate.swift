import AppKit
import AudioEngine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let log = LogChannel(category: "app")

    private var engine: Engine?
    private var model: MixerModel?
    private var statusItemController: StatusItemController?
    private var mediaKeys: MediaKeyTap?
    private var hotKeys: HotKeys?
    private var settings: SettingsWindowController?
    private var routing: RoutingWindowController?
    private var onboarding: OnboardingWindowController?
    private let hud = VolumeHUD()
    private var permissionTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var launchGuard: LaunchGuard?
    #if DEBUG
    private var debugRemote: DebugRemote?
    #endif

    /// When the unit tests host the app, it must not touch the audio system
    /// or put an icon in the menu bar.
    private var isHostingTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isHostingTests else { return }

        #if DEBUG
        // Development aid: the panel over made-up apps. Nothing in this mode
        // touches the audio system, the saved settings or the media keys.
        if SampleEngine.isAskedFor {
            let sample = SampleEngine(safeMode: CommandLine.arguments.contains("--safe-mode"))
            let model = MixerModel(backend: sample.backend)
            if let flag = CommandLine.arguments.firstIndex(of: "--render-panel"), CommandLine.arguments.count > flag + 1 {
                self.model = model
                PanelRenderer.run(model: model, folder: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
                return
            }
            model.updates = Self.updates(model: model, defaults: nil) ?? SampleUpdates.make()
            let controller = StatusItemController(model: model)
            controller.showsHiddenApps = CommandLine.arguments.contains("--show-hidden")
            self.model = model
            statusItemController = controller
            showDevelopmentAids(controller: controller)
            if CommandLine.arguments.contains("--tour") { tour(controller.layout) }
            // The equaliser open under an app's row, and what a right click shows.
            if CommandLine.arguments.contains("--show-equalizer") { controller.layout.toneEditor = "com.google.Chrome" }
            let settings = SettingsWindowController(
                model: model, loginItem: nil, onShowPermissions: {}, onSaveProfile: { [weak controller] in controller?.saveProfile() }
            )
            self.settings = settings
            controller.onShowSettings = { settings.show() }
            controller.onShowDevices = { settings.show(.outputs) }
            let routing = RoutingWindowController(model: model, defaults: nil)
            self.routing = routing
            controller.onShowRouting = { routing.show() }
            // `--show-routing <list|cables|matrix>`
            if let flag = CommandLine.arguments.firstIndex(of: "--show-routing"), CommandLine.arguments.count > flag + 1 {
                routing.show()
                routing.routing?.editor = RoutingEditor(rawValue: CommandLine.arguments[flag + 1]) ?? .list
            }
            hud.follow(model)
            startHotKeys(model: model)
            // `--show-settings <page>`
            if let flag = CommandLine.arguments.firstIndex(of: "--show-settings"), CommandLine.arguments.count > flag + 1 {
                model.presets.save("Evening", from: Tone(equalizerOn: true, bands: [3, 2, 1]))
                model.send(.saveProfile("Work"))
                model.send(.setOutputPriority(["max", "dell"]))
                // A log of its own, so that a report has something to show.
                LogFile.shared.start(
                    in: FileManager.default.temporaryDirectory.appendingPathComponent("Wavelane sample log", isDirectory: true),
                    heading: ProblemReport.facts().joined(separator: ", ")
                )
                Self.log.notice("sample data: no sound is touched")
                settings.show(SettingsPage(rawValue: CommandLine.arguments[flag + 1]) ?? .general)
            }
            if CommandLine.arguments.contains("--show-menu") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { controller.showMenu() }
            }
            return
        }
        #endif

        // Two launches in a row that did not get as far as running properly,
        // or the Option key held down now: start without touching any sound.
        LogFile.shared.start(in: ProblemReport.logDirectory, heading: ProblemReport.facts().joined(separator: ", "))
        let launchGuard = LaunchGuard(directory: Engine.supportDirectory)
        let failedBefore = launchGuard.begin()
        let safeMode = failedBefore || NSEvent.modifierFlags.contains(.option)
        self.launchGuard = launchGuard

        let engine = Engine.live(safeMode: safeMode)
        let model = MixerModel(engine: engine)
        // A launch counts as a good one once it has run for a while with
        // sound in its hands. Time spent in Safe Mode proves nothing: the
        // count is kept until the user has turned things back on and the
        // app has survived that, so that if it fails again the next launch
        // is in Safe Mode again.
        Task { @MainActor in
            if safeMode {
                // Until the engine's first snapshot arrives (it lists no
                // devices before that) "not in Safe Mode" means nothing.
                repeat { try? await Task.sleep(for: .seconds(1)) }
                while model.snapshot.safeMode || model.snapshot.devices.isEmpty
            }
            try? await Task.sleep(for: LaunchGuard.healthyAfter)
            launchGuard.markHealthy()
        }
        model.updates = Self.updates(model: model, defaults: .standard)
        let controller = StatusItemController(model: model)
        self.engine = engine
        self.model = model
        statusItemController = controller
        Task { await engine.start() }

        startMediaKeys(model: model)
        forwardSleepAndWake(model: model)

        let onboarding = OnboardingWindowController(model: model)
        self.onboarding = onboarding
        controller.onShowPermissions = { onboarding.show() }
        let settings = SettingsWindowController(
            model: model, loginItem: LoginItem(service: SystemLoginItemService()),
            onShowPermissions: { onboarding.show() }, onSaveProfile: { [weak controller] in controller?.saveProfile() }
        )
        self.settings = settings
        controller.onShowSettings = { settings.show() }
        controller.onShowDevices = { settings.show(.outputs) }
        let routing = RoutingWindowController(model: model, defaults: .standard)
        self.routing = routing
        controller.onShowRouting = { routing.show() }
        onboarding.showIfFirstLaunch()
        // The first look takes macOS a sixth of a second: not when the panel
        // opens, which must be at once.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { model.alertVolume.refresh() }

        #if DEBUG
        showDevelopmentAids(controller: controller)
        debugRemote = DebugRemote(model: model, controller: controller)
        #endif
    }

    /// Nil in a build that cannot update itself.
    private static func updates(model: MixerModel, defaults: UserDefaults?) -> Updates? {
        let service = SparkleUpdateService { [weak model] version in
            model.map { InstallNotice(version: version, snapshot: $0.snapshot).ask() } ?? false
        }
        return service.map {
            Updates(service: $0, defaults: defaults, runningBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")
        }
    }

    /// Quitting on purpose is not a failed launch, however soon it comes.
    func applicationWillTerminate(_ notification: Notification) {
        launchGuard?.markHealthy()
        // A run without this line at its end did not end as it should.
        Self.log.notice("quitting")
        LogFile.shared.flush()
    }

    #if DEBUG
    /// Opens and closes what opens in the panel, a step every second and a
    /// half, so that a script can take pictures of the real window.
    private func tour(_ layout: PanelLayout) {
        let steps: [(PanelLayout) -> Void] = [
            { $0.toneEditor = ToneEditorChoice.output }, { $0.toneEditor = nil },
            { $0.toneEditor = "com.google.Chrome" }, { $0.toneEditor = "com.apple.TV" }, { $0.toneEditor = nil },
            { $0.isAddingApp = true }, { $0.isAddingApp = false },
        ]
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            for step in steps {
                try? await Task.sleep(for: .seconds(1.5))
                step(layout)
            }
        }
    }

    /// Launch flags used to capture screenshots during development.
    private func showDevelopmentAids(controller: StatusItemController) {
        if CommandLine.arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if CommandLine.arguments.contains("--show-permissions") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [onboarding] in
                onboarding?.show()
                if let frame = onboarding?.window?.frame {
                    let screenHeight = NSScreen.screens.first?.frame.height ?? 0
                    print("permissions \(Int(frame.minX)),\(Int(screenHeight - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))")
                    fflush(stdout)
                }
            }
        }
        // Development aid: show the volume HUD for a screenshot.
        if CommandLine.arguments.contains("--show-hud") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in
                let hud = self.hud
                guard let model = self.model else { return }
                hud.follow(model)
                hud.press(.volumeDown(fine: true))
                // Each press of a key on a real keyboard, as a letter typed
                // on standard input: u, d or m.
                FileHandle.standardInput.readabilityHandler = { handle in
                    let typed = String(decoding: handle.availableData, as: UTF8.self)
                    if typed.isEmpty { handle.readabilityHandler = nil }
                    Task { @MainActor in
                        for key in typed {
                            switch key {
                            case "u": hud.press(.volumeUp(fine: false))
                            case "d": hud.press(.volumeDown(fine: false))
                            case "m": hud.press(.mute)
                            case "n": hud.press(.nextTarget)
                            case "p": hud.press(.previousTarget)
                            default: break
                            }
                        }
                    }
                }
            }
        }

        // Development aid: open the panel at launch and print where it is.
        if CommandLine.arguments.contains("--show-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                controller.togglePanel()
                if let frame = controller.panelFrame {
                    let screenHeight = NSScreen.screens.first?.frame.height ?? 0
                    // x,y,w,h with a top-left origin, as `screencapture -R` wants it.
                    print("panel \(Int(frame.minX)),\(Int(screenHeight - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))")
                    fflush(stdout)
                }
            }
        }
    }
    #endif

    private func startMediaKeys(model: MixerModel) {
        hud.follow(model)
        let tap = MediaKeyTap(
            action: { [weak model] key, modifiers in
                guard let shortcuts = model?.shortcuts, !shortcuts.volumeKeyPressed(key, modifiers) else { return nil }
                return shortcuts.action(for: key, modifiers)
            },
            shouldIntercept: { [weak model] action in model.map { Self.takes(action, $0) } ?? false },
            handle: { [weak self] in self?.perform($0) }
        )
        startHotKeys(model: model)
        mediaKeys = tap
        tap.syncWithPermission()
        // The Accessibility permission can be granted or taken away while we run.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak tap] _ in
            MainActor.assumeIsolated { tap?.syncWithPermission() }
        }
        // Lets macOS do it together with other work.
        permissionTimer?.tolerance = 1
    }

    /// Shortcuts that the user put on ordinary keys.
    private func startHotKeys(model: MixerModel) {
        let hotKeys = HotKeys { [weak self, weak model] action in
            guard let model, Self.takes(action.mediaAction, model) else { return }
            self?.perform(action.mediaAction)
        }
        self.hotKeys = hotKeys
        model.shortcuts.onChange = { hotKeys.set($0) }
        model.shortcuts.apply()
    }

    private func perform(_ action: MediaKeyAction) {
        if action == .togglePanel { statusItemController?.togglePanel() } else { hud.press(action) }
    }

    private static func takes(_ action: MediaKeyAction, _ model: MixerModel) -> Bool {
        MediaKeyPolicy.shouldIntercept(
            model.snapshot, target: model.volumeKeys.target(in: model.snapshot), action: action
        )
    }

    private func forwardSleepAndWake(model: MixerModel) {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self, weak model] _ in
            MainActor.assumeIsolated {
                self?.hotKeys?.stopRepeating()
                model?.send(.systemWillSleep)
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak model] _ in
            MainActor.assumeIsolated { model?.send(.systemDidWake) }
        })
    }
}
