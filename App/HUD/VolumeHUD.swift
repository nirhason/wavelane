import AppKit
import AudioEngine
import Observation
import SwiftUI

@MainActor @Observable
final class VolumeHUDState {
    var isChoosing = false
    /// The pointer is over the display, which then stays.
    @ObservationIgnored var isPointedAt = false
}

/// A small pill: glyph, what the keys control, one thin bar. A click opens
/// the list of what else they can control.
struct VolumeHUDView: View {
    static let size = CGSize(width: 250, height: 56)
    static let listGap: CGFloat = 8

    let model: MixerModel
    let state: VolumeHUDState
    let onToggleList: () -> Void
    let onChoose: (VolumeKeyTarget) -> Void

    /// How much of the bar is filled, 0...1.
    static func barFraction(level: Float, muted: Bool) -> CGFloat {
        guard !muted, level.isFinite else { return 0 }
        return CGFloat(min(1, max(0, level)))
    }

    private var snapshot: EngineSnapshot { model.snapshot }
    private var target: VolumeKeyTarget { model.volumeKeys.target(in: snapshot) }

    var body: some View {
        VStack(spacing: Self.listGap) {
            if state.isChoosing {
                VolumeTargetList(
                    snapshot: snapshot, target: target, onChoose: onChoose, shortcuts: model.shortcuts
                )
                    .frame(width: Self.size.width)
                    .glassSheet(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            pill
        }
    }

    private var pill: some View {
        let reading = VolumeKeys.reading(of: target, in: snapshot)
        return HStack(spacing: 12) {
            glyph(reading).frame(width: 28)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Text(reading.name)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Clear.faint)
                    Spacer(minLength: 0)
                    if reading.level > 1 {
                        Text(Percent.text(reading.level))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Clear.boost)
                    }
                }
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.18))
                        Capsule()
                            .fill(Color.primary)
                            .frame(width: geometry.size.width * Self.barFraction(level: reading.level, muted: reading.muted))
                    }
                }
                .frame(height: 4)
            }
        }
        .padding(.horizontal, 20)
        .frame(width: Self.size.width, height: Self.size.height)
        .contentShape(Capsule())
        .onTapGesture(perform: onToggleList)
        .glassSheet(in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onToggleList)
        .accessibilityLabel("Volume of \(reading.name)")
        .accessibilityValue(reading.muted ? "Muted" : "\(Int((reading.level * 100).rounded())) percent")
        .accessibilityHint("Chooses what the volume keys control")
    }

    @ViewBuilder private func glyph(_ reading: VolumeKeyReading) -> some View {
        if case let .app(id) = target, let app = snapshot.apps.first(where: { $0.id == id }) {
            Image(nsImage: AppIcons.icon(for: app))
                .resizable()
                .frame(width: 28, height: 28)
                .opacity(reading.muted ? 0.45 : 1)
                .overlay {
                    if reading.muted {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Clear.muted)
                    }
                }
        } else {
            Image(systemName: Symbols.volume(level: reading.level, muted: reading.muted))
                .font(.system(size: 18, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
        }
    }
}

/// What the volume keys can control: outputs, then the apps playing now.
private struct VolumeTargetList: View {
    let snapshot: EngineSnapshot
    let target: VolumeKeyTarget
    let onChoose: (VolumeKeyTarget) -> Void

    let shortcuts: Shortcuts

    var body: some View {
        let apps = VolumeKeys.apps(in: snapshot, chosen: target)
        VStack(alignment: .leading, spacing: 0) {
            caption("Outputs")
            ForEach(VolumeKeys.outputs(in: snapshot), id: \.self) { output in
                row(output, note: output == .mainOutput ? "Main Output" : nil) { outputSymbol(output) }
            }
            if !apps.isEmpty {
                Divider().padding(.horizontal, 12).padding(.top, 5)
                caption("Apps")
                ForEach(apps) { app in
                    row(.app(app.id), note: nil) {
                        Image(nsImage: AppIcons.icon(for: app)).resizable().frame(width: 20, height: 20)
                    }
                }
            }
            hint
        }
        .padding(.vertical, 6)
    }

    /// Nobody finds a shortcut that is written nowhere.
    @ViewBuilder private var hint: some View {
        let keys = [shortcuts[.previousTarget], shortcuts[.nextTarget]].compactMap(\.self)
        if !keys.isEmpty {
            Divider().padding(.horizontal, 12).padding(.top, 5)
            HStack(spacing: 5) {
                ForEach(keys, id: \.self) { ShortcutLabel(shortcut: $0) }
                Text("to switch")
                Spacer(minLength: 0)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(Clear.quiet)
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .accessibilityElement(children: .combine)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Clear.quiet)
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ choice: VolumeKeyTarget, note: String?, @ViewBuilder icon: () -> some View) -> some View {
        VolumeTargetRow(
            name: VolumeKeys.reading(of: choice, in: snapshot).name, note: note, isOn: choice == target, icon: icon()
        ) { onChoose(choice) }
    }

    @ViewBuilder private func outputSymbol(_ output: VolumeKeyTarget) -> some View {
        let uid: DeviceUID? = if case let .output(uid) = output { uid } else { snapshot.output.deviceUID }
        if let device = snapshot.devices.first(where: { $0.uid == uid }) {
            OutputSymbol(kind: device.outputKind, isBluetooth: device.transport == .bluetooth)
        } else {
            Image(systemName: "speaker.fill")
        }
    }
}

private struct VolumeTargetRow<Icon: View>: View {
    let name: String
    let note: String?
    let isOn: Bool
    let icon: Icon
    let action: () -> Void
    @State private var pointed = false

    var body: some View {
        HStack(spacing: 9) {
            icon.frame(width: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.system(size: 12.5, weight: isOn ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                if let note { Text(note).font(.system(size: 10)).foregroundStyle(Clear.faint) }
            }
            Spacer(minLength: 4)
            if isOn {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Clear.accent)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: note == nil ? 28 : 34)
        .background(Color.primary.opacity(pointed ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .padding(.horizontal, 6)
        .onHover { pointed = $0 }
        .onTapGesture(perform: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, action)
    }
}

/// The display's window. It never takes the keyboard from the app in front,
/// and answers the pointer all the same.
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class HUDHostingView: NSHostingView<AnyView> {
    var onPointer: ((Bool) -> Void)?
    private var pointerArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(
            rect: bounds.insetBy(dx: Glass.shadowRoom, dy: Glass.shadowRoom),
            options: [.mouseEnteredAndExited, .activeAlways], owner: self
        )
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === pointerArea { onPointer?(true) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === pointerArea { onPointer?(false) }
    }
}

/// The small display shown when a volume key is pressed and we handle it,
/// and where what the keys control is chosen.
@MainActor
final class VolumeHUD {
    static let visibleFor: Duration = .milliseconds(1600)
    /// After a choice, time to bring the hand back to the keyboard.
    static let visibleAfterChoice: Duration = .seconds(5)
    /// With the list open and the pointer elsewhere.
    static let listVisibleFor: Duration = .seconds(6)
    /// After the last press that moved the choice, the list closes.
    static let listVisibleAfterKeys: Duration = .milliseconds(1500)
    static let bottomOffset: CGFloat = 120
    /// Presses that may wait for the engine. If it is held up (the Mac just
    /// woke, headphones are connecting), more of them would all be carried
    /// out at once, and the sound would jump.
    static let pressesThatWait = 5

    let state = VolumeHUDState()
    private var model: MixerModel?
    private(set) var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private var outsideClicks: Any?
    private var onItsWay: (app: String, volume: Float)?
    private var unanswered = 0
    /// The list was opened by a shortcut, and closes by itself.
    private var openedByKeys = false

    func follow(_ model: MixerModel) { self.model = model }

    func press(_ action: MediaKeyAction) {
        guard let model else { return }
        var now = model.snapshot
        var action = action
        if case let .playingApp(key) = action {
            if openedByKeys { setChoosing(false) }
            let inFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            guard model.volumeKeys.passToPlayingApp(in: now, inFront: inFront) else { return show() }
            action = switch key {
            case .up: .volumeUp(fine: false)
            case .down: .volumeDown(fine: false)
            case .mute: .mute
            }
        } else {
            model.volumeKeys.endPassing()
        }
        let target = model.volumeKeys.target(in: now)
        if action == .nextTarget || action == .previousTarget {
            model.volumeKeys.choose(VolumeKeys.target(action == .nextTarget ? 1 : -1, after: target, in: now))
            return showListForKeys()
        }
        if openedByKeys { setChoosing(false) }
        guard action == .mute || unanswered < Self.pressesThatWait else { return show() }
        // A key held down repeats faster than an app's first strip starts:
        // each press goes on from the one before it, heard or not.
        if case let .app(id) = target, let onItsWay, onItsWay.app == id,
           let index = now.apps.firstIndex(where: { $0.id == id }) {
            now.apps[index].volume = onItsWay.volume
        }
        guard let command = MediaKeyPolicy.command(for: action, target: target, in: now) else { return }
        if case let .setAppVolume(id, volume) = command { onItsWay = (id, volume) }
        unanswered += 1
        model.send(command) { [weak self] _ in
            guard let self else { return }
            unanswered -= 1
            if unanswered == 0 { onItsWay = nil }
            show()
        }
    }

    private func showListForKeys() {
        present()
        if !state.isChoosing { setChoosing(true) }
        openedByKeys = true
        if let panel { place(panel) }
        stay(for: Self.listVisibleAfterKeys)
    }

    private func show() {
        present()
        stay(for: state.isChoosing ? Self.listVisibleFor : Self.visibleFor)
    }

    private func present() {
        guard let model else { return }
        let panel = self.panel ?? makePanel(model)
        let wasVisible = panel.isVisible && panel.alphaValue == 1
        self.panel = panel
        if !wasVisible { state.isPointedAt = false }
        place(panel)
        // Ends a fade that is still running.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.orderFrontRegardless()
    }

    /// The pill keeps its place on the screen; the window grows upwards to
    /// hold the list.
    private func place(_ panel: NSPanel) {
        guard let screen = (panel.isVisible ? panel.screen : nil) ?? NSScreen.main else { return }
        // The view takes in that the list opened or closed before it is measured.
        panel.contentView?.layoutSubtreeIfNeeded()
        let content = panel.contentView?.fittingSize.height ?? 0
        panel.setFrame(NSRect(
            x: screen.frame.midX - VolumeHUDView.size.width / 2 - Glass.shadowRoom,
            y: screen.frame.minY + Self.bottomOffset - Glass.shadowRoom,
            width: VolumeHUDView.size.width + 2 * Glass.shadowRoom,
            height: max(content, VolumeHUDView.size.height + 2 * Glass.shadowRoom)
        ), display: true)
        // A window that shrinks away from the pointer is not told that the
        // pointer left, and would then stay on screen for good.
        if state.isPointedAt, !panel.frame.insetBy(dx: Glass.shadowRoom, dy: Glass.shadowRoom).contains(NSEvent.mouseLocation) {
            state.isPointedAt = false
        }
    }

    private func stay(for time: Duration) {
        hideTask?.cancel()
        guard !state.isPointedAt else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled, let self else { return }
            if openedByKeys, state.isChoosing { closeList(staying: Self.visibleAfterChoice) } else { await hide() }
        }
    }

    private func hide() async {
        guard let panel else { return }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0.25
            panel.animator().alphaValue = 0
            NSAnimationContext.endGrouping()
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        panel.orderOut(nil)
        setChoosing(false)
        model?.volumeKeys.displayClosed()
    }

    private func setChoosing(_ choosing: Bool) {
        state.isChoosing = choosing
        openedByKeys = false
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        // A click in any other app closes the list.
        outsideClicks = choosing ? NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeList() }
        } : nil
    }

    private func toggleList() {
        guard let panel else { return }
        setChoosing(!state.isChoosing)
        place(panel)
        stay(for: state.isChoosing ? Self.listVisibleFor : Self.visibleFor)
    }

    private func closeList(staying time: Duration = VolumeHUD.visibleFor) {
        guard let panel, state.isChoosing else { return }
        setChoosing(false)
        place(panel)
        stay(for: time)
    }

    private func choose(_ target: VolumeKeyTarget) {
        guard let panel else { return }
        model?.volumeKeys.choose(target)
        setChoosing(false)
        place(panel)
        // The list went from under the pointer.
        state.isPointedAt = false
        stay(for: Self.visibleAfterChoice)
    }

    private func pointerMoved(inside: Bool) {
        state.isPointedAt = inside
        if inside, panel?.alphaValue == 1 {
            hideTask?.cancel()
        } else if !inside {
            stay(for: state.isChoosing ? Self.listVisibleFor : Self.visibleFor)
        }
    }

    private func makePanel(_ model: MixerModel) -> NSPanel {
        let panel = HUDPanel(
            contentRect: NSRect(origin: .zero, size: VolumeHUDView.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The glass has its own; see `Glass.shadowRoom`. Clicks go through
        // the part of the window that is clear.
        panel.hasShadow = false
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        let hosting = HUDHostingView(rootView: AnyView(
            VolumeHUDView(
                model: model, state: state,
                onToggleList: { [weak self] in self?.toggleList() },
                onChoose: { [weak self] in self?.choose($0) }
            )
            .padding(Glass.shadowRoom)
            .frame(maxHeight: .infinity, alignment: .bottom)
        ))
        hosting.onPointer = { [weak self] in self?.pointerMoved(inside: $0) }
        panel.contentView = hosting
        return panel
    }
}
