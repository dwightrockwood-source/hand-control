// main.swift — Hand Control: a menu bar app (✋ at the top of the screen, no Dock icon).
import AppKit
import AVFoundation
import ApplicationServices
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let menu = NSMenu()
    private let camera = Camera()
    private let engine = GestureEngine()
    private var smoother = HandSmoother()
    private let actions = Actions()
    private var server: WebServer!
    private let defaults = UserDefaults.standard
    private let actionQueue = DispatchQueue(label: "handcontrol.actions")
    private var hotKeyRef: EventHotKeyRef?

    // UI state (main thread)
    private var state = "Starting…"
    private var lastEvent = ""
    private var flashUntil = Date.distantPast
    private var flashText = ""
    private var serverError: String?
    private var cameraDenied = false
    private var gamesOpen = 0
    private var shownKey = ""
    private var lastT = 0.0

    private var enabled: Bool {
        get { defaults.object(forKey: "enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "enabled") }
    }
    private var sounds: Bool {
        get { defaults.object(forKey: "sounds") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "sounds") }
    }

    static let games: [(String, String)] = [
        ("🌈 Lumen Rush", "lumen.html"), ("🎳 Bowling", "bowling.html"), ("🔨 Whack-A-Mole", "wackamole.html"),
        ("🍉 Fruit Ninja", "fruit-ninja.html"), ("🥅 Goalie", "goalie.html"), ("💥 Repulsor Sim", "repulsor.html"),
        ("🦾 City Assault", "ironman.html"), ("🔮 Orbs", "orbs.html"),
    ]

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageLeading
        menu.delegate = self
        item.menu = menu
        loadSettings()

        let web = Bundle.main.resourceURL!.appendingPathComponent("web")
        server = WebServer(root: web)
        server.statusJSON = { [weak self] in
            guard let s = self else { return [:] }
            var out: [String: Any] = [:]
            DispatchQueue.main.sync {
                out = ["ok": true, "app": "Hand Control", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "?",
                       "enabled": s.enabled, "state": s.state, "last": s.lastEvent, "gamesOpen": s.gamesOpen,
                       "requireArming": s.engine.requireArming, "armed": s.engine.isArmed,
                       "tracking": "Apple Vision (on-device)", "accessibility": AXIsProcessTrusted()]
            }
            return out
        }
        server.onGesture = { [weak self] a in self?.actions.perform(a) }
        server.onClientsChanged = { [weak self] n in self?.gamesOpen = n; self?.applyCameraState() }
        server.start { [weak self] err in DispatchQueue.main.async { self?.serverError = err; self?.refreshUI() } }

        camera.onHand = { [weak self] lm, t in
            guard let self = self else { return }
            let smooth = lm.map { self.smoother.apply($0, t) }
            DispatchQueue.main.async { self.handFrame(smooth, t) }
        }
        applyCameraState()
        registerHotKey()
        if !AXIsProcessTrusted() {
            let k = "askedAX"; if !defaults.bool(forKey: k) { defaults.set(true, forKey: k); promptAccessibility() }
        }
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        refreshUI()
    }

    // MARK: settings

    private func loadSettings() {
        engine.holdSeconds = defaults.object(forKey: "hold") as? Double ?? 0.75
        engine.sensitivity = SwipeSensitivity(rawValue: defaults.string(forKey: "swipeSens") ?? "") ?? .medium
        engine.requireArming = defaults.object(forKey: "requireArming") as? Bool ?? true
        engine.armStyle = ArmStyle(rawValue: defaults.string(forKey: "armStyle") ?? "") ?? .shaka
        engine.armTimeout = defaults.object(forKey: "armTimeout") as? Double ?? 8
        engine.stayArmed = defaults.bool(forKey: "stayArmed")
        let off = Set((defaults.stringArray(forKey: "disabled") ?? []).map { $0 == "claude" ? "grok" : $0 })
        engine.enabled = Set(GestureAction.allCases.filter { !off.contains($0.rawValue) })
    }

    private func saveDisabled() {
        defaults.set(GestureAction.allCases.filter { !engine.enabled.contains($0) }.map { $0.rawValue }, forKey: "disabled")
    }

    // MARK: global hotkey ⌃⌥A = arm / disarm

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ud in
            let d = Unmanaged<AppDelegate>.fromOpaque(ud!).takeUnretainedValue()
            DispatchQueue.main.async { d.toggleArm() }
            return noErr
        }, 1, &spec, me, nil)
        let id = EventHotKeyID(signature: OSType(0x48414E44), id: 1)   // 'HAND'
        RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    // MARK: camera / tracking

    private var watching: Bool { enabled && gamesOpen == 0 && !cameraDenied && camera.running }

    private func applyCameraState() {
        // Games bring their own camera feed, so the menu bar app steps aside while one is open.
        let want = enabled && gamesOpen == 0
        if want {
            Camera.authorize { [weak self] ok in
                guard let self = self else { return }
                self.cameraDenied = !ok
                if ok, self.enabled, self.gamesOpen == 0 {
                    do { try self.camera.start() } catch { self.serverError = error.localizedDescription }
                }
                self.updateRate(); self.refreshUI()
            }
        } else {
            camera.stop()
            engine.reset(); engine.disarm()
        }
        refreshUI()
    }

    private func updateRate() {
        // Disarmed: low rate, only looking for the arm gesture. Armed: full rate, full attention.
        camera.rate = engine.active ? .armed : (engine.handVisible ? .watching : .idle)
    }

    private func handFrame(_ lm: [LM]?, _ t: Double) {
        guard camera.running else { return }
        lastT = t
        if let ev = engine.update(lm, t: t) { handle(ev) }
        updateRate()
        refreshUI()
    }

    /// Timer: lets the armed countdown / auto-disarm run even when frames are sparse.
    private func tick() {
        if engine.isArmed && engine.requireArming {
            let now = Camera.now()
            if engine.armRemaining(now) <= 0 && engine.holdProgress == 0 { engine.disarm(); handle(.disarmed("timeout")) }
        }
        refreshUI()
    }

    private func handle(_ ev: EngineEvent) {
        switch ev {
        case .armed:
            play("Hero"); flash("ARMED", 0.8)
        case .disarmed(let why):
            play("Pop")
            flash(why == "timeout" ? "disarmed (idle)" : "disarmed", 1.2)
        case .action(let a):
            fire(a)
        }
        updateRate()
    }

    private func play(_ name: String) { if sounds { NSSound(named: name)?.play() } }

    private func fire(_ a: GestureAction) {
        flash("\(a.emoji) \(a.doing)…", 1.5)
        play("Tink")
        actionQueue.async { [weak self] in
            guard let self = self else { return }
            let err = self.actions.perform(a)
            DispatchQueue.main.async {
                let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
                if let e = err {
                    self.lastEvent = "\(time)  \(a.emoji) failed: \(e)"
                    self.flash("⚠️", 3)
                    self.play("Basso")
                } else {
                    self.lastEvent = "\(time)  \(a.emoji) \(a.doing) ✓"
                }
                self.refreshUI()
            }
        }
    }

    private func flash(_ text: String, _ secs: Double) { flashText = text; flashUntil = Date().addingTimeInterval(secs); refreshUI() }

    // MARK: menu bar UI

    private func bar(_ p: Double) -> String {
        let n = Int((p * 5).rounded(.down)); return String(repeating: "●", count: n) + String(repeating: "○", count: 5 - n)
    }

    private func refreshUI() {
        var symbol = "hand.raised"
        var title = ""
        let armedNow = engine.requireArming && engine.isArmed
        if let e = serverError { state = "⚠️ " + e; symbol = "exclamationmark.triangle" }
        else if !enabled { state = "Mac gestures off"; symbol = "hand.raised.slash" }
        else if gamesOpen > 0 { state = "Paused — a game is using the camera"; symbol = "gamecontroller" }
        else if cameraDenied { state = "⚠️ Camera access needed"; symbol = "video.slash" }
        else if engine.requireArming && !engine.isArmed {
            symbol = "hand.raised"
            if engine.armProgress > 0 { state = "🤙 Arming… \(Int(engine.armProgress * 100))%"; title = " 🤙 " + bar(engine.armProgress) }
            else { state = engine.armStyle == .shaka ? "Disarmed — hold 🤙 (thumb + pinky) to arm" : "Disarmed — hold 🤙 or a still open palm to arm" }
        } else {
            symbol = armedNow ? "hand.raised.fill" : (engine.handVisible ? "hand.raised.fill" : "hand.raised")
            let secs = Int(ceil(engine.armRemaining(Camera.now())))
            if armedNow { title = " ARMED \(secs)" }
            if engine.handVisible, let p = engine.pose, let a = GestureAction.forPose(p), engine.enabled.contains(a) {
                state = engine.primed ? "\(a.emoji) Holding… \(Int(engine.holdProgress * 100))%" : "\(a.emoji) Open your hand first"
                if engine.primed && engine.holdProgress > 0 { title = " " + a.emoji + " " + bar(engine.holdProgress) }
            } else if armedNow && engine.armProgress > 0 {
                state = "🤙 Disarming… \(Int(engine.armProgress * 100))%"; title = " 🤙 " + bar(engine.armProgress)
            } else {
                state = armedNow ? "ARMED — \(secs) s left. Make a gesture or swipe" : (engine.handVisible ? "Hand tracked — open hand is neutral" : "Watching for your hand")
            }
        }
        if Date() < flashUntil { title = " " + flashText }
        let key = symbol + "|" + title + "|\(armedNow)"
        if key != shownKey {
            shownKey = key
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Hand Control")
            if armedNow, let i = img {
                // Armed = green icon, impossible to miss.
                let cfg = NSImage.SymbolConfiguration(paletteColors: [.systemGreen])
                item.button?.image = i.withSymbolConfiguration(cfg)
                item.button?.image?.isTemplate = false
                item.button?.contentTintColor = .systemGreen
            } else {
                img?.isTemplate = true
                item.button?.image = img
                item.button?.contentTintColor = nil
            }
            item.button?.title = title
        }
        if menu.numberOfItems > 0, let first = menu.item(at: 0) { first.title = state }
    }

    func menuNeedsUpdate(_ m: NSMenu) { buildMenu() }

    private func add(_ m: NSMenu, _ title: String, _ sel: Selector?, key: String = "", mods: NSEvent.ModifierFlags = [.command], on: Bool? = nil, rep: Any? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        it.keyEquivalentModifierMask = mods
        it.target = self
        if let on = on { it.state = on ? .on : .off }
        it.representedObject = rep
        if sel == nil { it.isEnabled = false }
        m.addItem(it)
        return it
    }

    private func sub(_ parent: NSMenu, _ title: String, _ child: NSMenu) {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.submenu = child; parent.addItem(i)
    }

    private func buildMenu() {
        menu.removeAllItems()
        menu.autoenablesItems = false
        _ = add(menu, state, nil)
        if !lastEvent.isEmpty { _ = add(menu, "Last: " + lastEvent, nil) }
        menu.addItem(.separator())
        if engine.requireArming {
            _ = add(menu, engine.isArmed ? "Disarm Now" : "Arm Now", #selector(toggleArm), key: "a", mods: [.control, .option])
        }
        _ = add(menu, "Mac Gestures", #selector(toggleEnabled), key: "g", on: enabled)
        if !AXIsProcessTrusted() { _ = add(menu, "⚠️ Allow Accessibility (for swipe & fist)…", #selector(promptAccessibility)) }
        if cameraDenied { _ = add(menu, "⚠️ Allow Camera…", #selector(openCameraPrivacy)) }
        menu.addItem(.separator())

        let games = NSMenu()
        for (name, file) in AppDelegate.games { _ = add(games, name, #selector(openGame(_:)), rep: file) }
        sub(menu, "Games", games)
        _ = add(menu, "Game Hub & Tracking Preview…", #selector(openGame(_:)), rep: "")

        let settings = NSMenu()
        settings.autoenablesItems = false
        _ = add(settings, "Require Arming (🤙 to arm)", #selector(toggleRequireArming), on: engine.requireArming)
        let armMenu = NSMenu()
        for s in ArmStyle.allCases { _ = add(armMenu, s.title, #selector(setArmStyle(_:)), on: engine.armStyle == s, rep: s.rawValue) }
        sub(settings, "Arm Gesture", armMenu)
        let to = NSMenu()
        for v in [5.0, 8.0, 12.0, 20.0, 30.0] { _ = add(to, "\(Int(v)) seconds", #selector(setTimeout(_:)), on: abs(engine.armTimeout - v) < 0.1, rep: v) }
        sub(settings, "Auto-Disarm After", to)
        _ = add(settings, "Stay Armed After an Action", #selector(toggleStayArmed), on: engine.stayArmed)
        settings.addItem(.separator())
        let hold = NSMenu()
        for (n, v) in [("Quick (0.5 s)", 0.5), ("Normal (0.75 s)", 0.75), ("Slow (1 s)", 1.0)] {
            _ = add(hold, n, #selector(setHold(_:)), on: abs(engine.holdSeconds - v) < 0.01, rep: v)
        }
        sub(settings, "Hold Time", hold)
        let sw = NSMenu()
        for s in SwipeSensitivity.allCases { _ = add(sw, s.title, #selector(setSwipe(_:)), on: engine.sensitivity == s, rep: s.rawValue) }
        sub(settings, "Swipe Sensitivity", sw)
        let gs = NSMenu()
        for a in GestureAction.allCases { _ = add(gs, "\(a.emoji)  \(a.title)", #selector(toggleGesture(_:)), on: engine.enabled.contains(a), rep: a.rawValue) }
        sub(settings, "Gestures", gs)
        settings.addItem(.separator())
        _ = add(settings, "Sounds", #selector(toggleSounds), on: sounds)
        _ = add(settings, "Start at Login", #selector(toggleLogin), on: LoginItem.isOn)
        settings.addItem(.separator())
        _ = add(settings, "Camera Privacy Settings…", #selector(openCameraPrivacy))
        _ = add(settings, "Accessibility Settings…", #selector(openAXPrivacy))
        sub(menu, "Settings", settings)

        menu.addItem(.separator())
        _ = add(menu, "Tracking: Apple Vision, on this Mac (no Google)", nil)
        _ = add(menu, "Quit Hand Control", #selector(quit), key: "q")
    }

    // MARK: actions

    @objc func toggleArm() {
        guard engine.requireArming, enabled, gamesOpen == 0 else { return }
        if engine.isArmed { engine.disarm(); handle(.disarmed("manual")) }
        else { engine.arm(Camera.now()); handle(.armed) }
        refreshUI()
    }
    @objc private func toggleEnabled() { enabled.toggle(); applyCameraState() }
    @objc private func toggleSounds() { sounds.toggle() }
    @objc private func toggleLogin() { LoginItem.set(!LoginItem.isOn) }
    @objc private func toggleRequireArming() {
        engine.requireArming.toggle(); engine.disarm(); defaults.set(engine.requireArming, forKey: "requireArming"); updateRate(); refreshUI()
    }
    @objc private func toggleStayArmed() { engine.stayArmed.toggle(); defaults.set(engine.stayArmed, forKey: "stayArmed") }
    @objc private func setArmStyle(_ s: NSMenuItem) {
        engine.armStyle = ArmStyle(rawValue: s.representedObject as! String) ?? .shaka; defaults.set(engine.armStyle.rawValue, forKey: "armStyle")
    }
    @objc private func setTimeout(_ s: NSMenuItem) { engine.armTimeout = s.representedObject as! Double; defaults.set(engine.armTimeout, forKey: "armTimeout") }
    @objc private func setHold(_ s: NSMenuItem) { engine.holdSeconds = s.representedObject as! Double; defaults.set(engine.holdSeconds, forKey: "hold") }
    @objc private func setSwipe(_ s: NSMenuItem) {
        engine.sensitivity = SwipeSensitivity(rawValue: s.representedObject as! String) ?? .medium; defaults.set(engine.sensitivity.rawValue, forKey: "swipeSens")
    }
    @objc private func toggleGesture(_ s: NSMenuItem) {
        guard let a = GestureAction(rawValue: s.representedObject as! String) else { return }
        if engine.enabled.contains(a) { engine.enabled.remove(a) } else { engine.enabled.insert(a) }
        saveDisabled()
    }
    @objc private func openGame(_ s: NSMenuItem) {
        let file = s.representedObject as? String ?? ""
        NSWorkspace.shared.open(URL(string: "http://localhost:\(WebServer.httpPort)/\(file)")!)
    }
    @objc private func promptAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) { openAXPrivacy() }
    }
    @objc private func openAXPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func openCameraPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
    }
    @objc private func quit() { camera.stop(); NSApp.terminate(nil) }
}

/// Start at Login via a per-user LaunchAgent (works for this locally built app).
enum LoginItem {
    static let label = "com.codie.handcontrol"
    static var plist: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist") }
    static var isOn: Bool { FileManager.default.fileExists(atPath: plist.path) }
    static func set(_ on: Bool) {
        if on {
            let dict: [String: Any] = ["Label": label, "ProgramArguments": ["/usr/bin/open", "-g", "-a", Bundle.main.bundlePath],
                                       "RunAtLoad": true, "LimitLoadToSessionType": "Aqua"]
            try? FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
            (dict as NSDictionary).write(to: plist, atomically: true)
        } else {
            try? FileManager.default.removeItem(at: plist)
        }
    }
}

// Only one copy at a time.
if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").count > 1 {
    exit(0)
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
