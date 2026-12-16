import AudioEngine
import SwiftUI

/// The panel under the menu-bar icon, in the Clear design: the system's
/// output, input and sound effects, then one row per app.
struct MixerView: View {
    let model: MixerModel
    var layout = PanelLayout()
    @State var showHidden = false
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var onShowPermissions: () -> Void = {}
    /// Nil where the app cannot be a login item (sample data, pictures).
    var loginItem: LoginItem?
    /// Asks for a name and saves what the apps sound like now under it.
    var onSaveProfile: () -> Void = {}
    /// What "Add Application" lists instead of this Mac's apps; for pictures.
    var sampleInstalledApps: [InstalledApp]?
    /// Draws its own sheet of glass. Off for pictures, which cannot show it.
    var onGlass = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var snapshot: EngineSnapshot { model.snapshot }
    private var meters: MeterModel { model.meters }
    private var sections: AppSections { AppSections(snapshot.apps) }
    private var openEditor: String? {
        ToneEditorChoice.kept(layout.toneEditor, among: snapshot.apps, outputAvailable: snapshot.outputToneAvailable)
    }
    private var outputToneOpen: Bool { openEditor == ToneEditorChoice.output }

    /// The list gives up the room that the output's equaliser takes.
    private var listHeight: CGFloat {
        max(PanelMetrics.minimumListHeight, layout.maxListHeight - (outputToneOpen ? ToneEditor.height + 12 : 0))
    }

    var body: some View {
        Group {
            if layout.isAddingApp {
                AddAppView(model: model, sample: sampleInstalledApps) { layout.isAddingApp = false }
                    .transition(.opacity)
            } else {
                mixer.transition(.opacity)
            }
        }
        .padding(Glass.contentPadding)
        .frame(width: Glass.panelWidth)
        // As tall as its content, whatever height the window has now: the
        // window follows the content and never the other way round.
        .fixedSize(horizontal: false, vertical: true)
        // Inside the animations, so that the sheet and what is on it move as one.
        .modifier(PanelSheet(onGlass: onGlass))
        .animation(reduceMotion ? nil : Glass.transition, value: openEditor)
        .animation(reduceMotion ? nil : Glass.transition, value: showHidden)
        .animation(reduceMotion ? nil : Glass.transition, value: layout.isAddingApp)
        .animation(reduceMotion ? nil : Glass.transition, value: snapshot.apps.map { "\($0.id)\($0.pinned)\($0.hidden)" })
        .onChange(of: openEditor) { _, kept in layout.toneEditor = kept }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
    }

    private var mixer: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                if snapshot.safeMode { safeModeNotice }
                EndpointRow(
                    title: "Output", isInput: false,
                    devices: model.outputDevices, selected: model.device(snapshot.output.deviceUID),
                    state: snapshot.output,
                    meter: { [meters] in meters.reading(MeterBoard.outputKey) },
                    onSelect: { model.send(.selectDevice($0, role: .output)) },
                    // Sent with the output they were meant for: see `setOutputTone`.
                    onLevel: { [output = snapshot.output.deviceUID] level, final in
                        sendLevel(.setOutputLevel(level, of: output), key: "output", final: final)
                    },
                    onMute: { [output = snapshot.output.deviceUID] in model.send(.setOutputMuted($0, of: output)) },
                    tone: snapshot.outputToneAvailable ? (
                        inUse: snapshot.outputTone.isSwitchedOn, isEditing: outputToneOpen,
                        onToggle: { layout.toneEditor = outputToneOpen ? nil : ToneEditorChoice.output }
                    ) : nil
                )
                if outputToneOpen {
                    // The tone is sent with the output it was set for, so
                    // that one still on its way when another output comes
                    // into use is not taken for that output's.
                    let output = snapshot.output.deviceUID
                    ToneEditor(
                        name: model.device(output)?.name ?? "the output",
                        engineTone: snapshot.outputTone, key: "tone:output", model: model,
                        command: { .setOutputTone($0, of: output) }
                    )
                    // A different output has a different tone: start afresh.
                    .id(output)
                    .transition(.reveal)
                }
                outputNotice
                EndpointRow(
                    title: "Input", isInput: true,
                    devices: model.inputDevices, selected: model.device(snapshot.input.deviceUID),
                    state: snapshot.input,
                    onSelect: { model.send(.selectDevice($0, role: .input)) },
                    onLevel: { level, final in sendLevel(.setInputLevel(level), key: "input", final: final) },
                    onMute: { model.send(.setInputMuted($0)) }
                )
                EndpointRow(
                    title: "Sound Effects", isInput: false,
                    devices: model.outputDevices, selected: model.device(snapshot.systemOutputUID),
                    state: nil,
                    onSelect: { model.send(.selectDevice($0, role: .systemOutput)) }
                )
            }

            Divider().padding(.vertical, 12)

            // A long list scrolls; a short one takes just the room it needs.
            // As wide as the panel, so that nothing at a row's edge is cut.
            ScrollViewReader { proxy in
                ScrollView { appList.padding(.horizontal, Glass.contentPadding) }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicatorsFlash(onAppear: true)
                    // Asking for the hidden apps must show them, not
                    // add them somewhere below the fold.
                    .onAppear { if showHidden { proxy.scrollTo(Self.list, anchor: .bottom) } }
                    .onChange(of: showHidden) {
                        guard showHidden else { return }
                        DispatchQueue.main.async { proxy.scrollTo(Self.list, anchor: .bottom) }
                    }
            }
            .padding(.horizontal, -Glass.contentPadding)
            .frame(maxHeight: listHeight)

            Divider().padding(.vertical, 10)

            footer
        }
    }

    private func sendLevel(_ command: EngineCommand, key: String, final: Bool) {
        if final {
            model.flushThrottled()
            model.send(command)
        } else {
            model.sendThrottled(command, key: key)
        }
    }

    // MARK: Apps

    private var appList: some View {
        VStack(alignment: .leading, spacing: 3) {
            if OutputNotice.choose(for: snapshot) == nil, !sections.isEmpty, snapshot.capturePermission == .denied {
                NoticeRow(text: "Wavelane needs audio access to change an app's volume", action: "Permissions…", perform: onShowPermissions)
                    .padding(.bottom, 3)
            }
            if !sections.pinned.isEmpty {
                caption("Pinned", symbol: "pin.fill")
                ForEach(sections.pinned) { appRow($0) }
            }
            HStack(spacing: 6) {
                caption("Apps", symbol: nil)
                Spacer()
                if snapshot.capturePermission == .requesting {
                    ProgressView().controlSize(.mini)
                    Text("Waiting for audio access…")
                        .font(.system(size: 11))
                        .foregroundStyle(Clear.quiet)
                }
            }
            .padding(.top, sections.pinned.isEmpty ? 0 : 5)
            if sections.regular.isEmpty {
                Text(sections.pinned.isEmpty ? "No app is playing sound" : "No other app is playing sound")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Clear.faint)
                    .frame(height: 34)
            }
            ForEach(sections.regular) { appRow($0) }
            if showHidden, !sections.hidden.isEmpty {
                caption("Hidden", symbol: "eye.slash.fill").padding(.top, 5)
                ForEach(sections.hidden) { appRow($0).opacity(0.6) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(Self.list)
    }

    /// An app's row and, when asked for, its equaliser under it. One piece,
    /// so that the equaliser stays with its row while rows above it move.
    private func appRow(_ app: AppState) -> some View {
        let open = openEditor == app.id
        return VStack(alignment: .leading, spacing: 3) {
            AppRow(app: app, model: model, meters: meters, isEditingTone: open) {
                layout.toneEditor = layout.toneEditor == app.id ? nil : app.id
            }
            if open {
                ToneEditor(
                    name: app.name, engineTone: app.tone, key: "tone:\(app.id)", model: model,
                    command: { .setAppTone(app.id, $0) }
                )
                .padding(.bottom, 5)
                .transition(.reveal)
            }
        }
    }

    private static let list = "list"

    private func caption(_ text: String, symbol: String?) -> some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 8, weight: .semibold))
            }
            Text(text).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(Clear.quiet)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Notices

    /// Safe Mode says what happened, what it means for the sound, and how
    /// to end it.
    private var safeModeNotice: some View {
        NoticeRow(
            text: "Safe Mode: Wavelane is not changing any sound right now. It starts this way after failing to start twice, or with Option held down.",
            action: "Turn Back On"
        ) {
            model.send(.leaveSafeMode)
        }
    }

    /// Why the output's volume or equaliser is not working, with the one
    /// thing to do about it.
    @ViewBuilder private var outputNotice: some View {
        if let notice = OutputNotice.choose(for: snapshot) {
            switch notice {
            case .needsAccessForVolume, .needsAccessForTone:
                // The permissions window explains, links to System Settings,
                // and can check again once the setting was changed.
                NoticeRow(text: notice.text, action: "Permissions…", perform: onShowPermissions)
            case .volumeStopped, .toneStopped:
                // The same session carries both, so one command retries either.
                NoticeRow(text: notice.text, action: "Try Again") {
                    model.send(.retrySoftwareVolume)
                }
            }
        }
    }

    /// Named sets of what every app sounds like.
    private var profilesMenu: some View {
        Menu("Profiles") {
            ForEach(snapshot.profiles, id: \.self) { name in
                Toggle(name, isOn: Binding(
                    get: { snapshot.activeProfile == name },
                    set: { _ in model.send(.applyProfile(name)) }
                ))
            }
            if !snapshot.profiles.isEmpty { Divider() }
            Button("Save Current as Profile…", action: onSaveProfile)
                .disabled(snapshot.profiles.count >= Config.profileLimit)
            if !snapshot.profiles.isEmpty {
                Menu("Delete Profile") {
                    ForEach(snapshot.profiles, id: \.self) { name in
                        Button(name) { model.send(.deleteProfile(name)) }
                    }
                }
            }
        }
    }

    /// The outputs to switch to by themselves when they connect.
    private var preferredOutputs: some View {
        let menu = OutputPriorityMenu(priority: snapshot.outputPriority, devices: snapshot.devices)
        return Menu("Preferred Outputs") {
            Text("Switch to the first one that is connected")
            Divider()
            ForEach(menu.items, id: \.uid) { item in
                Toggle(item.title, isOn: Binding(
                    get: { item.isOn },
                    set: { _ in model.send(.setOutputPriority(menu.toggling(item.uid))) }
                ))
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if !sections.hidden.isEmpty {
                Button {
                    showHidden.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showHidden ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                        Text(showHidden ? "Hide hidden apps" : "\(sections.hidden.count) hidden")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(Clear.quiet)
                    .frame(height: 22)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showHidden ? "Hide hidden apps" : "Show \(sections.hidden.count) hidden apps")
            }
            Spacer()
            Button { layout.isAddingApp = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                    Text("Add Application…").font(.system(size: 11))
                }
                .foregroundStyle(Clear.quiet)
                .padding(.horizontal, 4)
                .frame(height: 22)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Pin any app on this Mac, open or not")
            Menu {
                if !sections.hidden.isEmpty {
                    Toggle("Show Hidden Apps", isOn: $showHidden)
                    Divider()
                }
                profilesMenu
                preferredOutputs
                Button("Permissions…", action: onShowPermissions)
                if let loginItem {
                    Toggle("Open at Login", isOn: Binding(
                        get: { loginItem.isOn },
                        set: { loginItem.set($0) }
                    ))
                }
                Divider()
                Button("Quit \(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Wavelane")") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Clear.quiet)
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Settings")
        }
    }
}

/// Uncovers a view from its top, at the pace at which what is under it moves
/// away, so that the two are never seen through each other.
private struct Reveal: ViewModifier {
    let part: CGFloat

    func body(content: Content) -> some View {
        content.mask(alignment: .top) { Rectangle().scaleEffect(y: part, anchor: .top) }
    }
}

extension AnyTransition {
    fileprivate static var reveal: AnyTransition {
        .modifier(active: Reveal(part: 0), identity: Reveal(part: 1))
    }
}

private struct PanelSheet: ViewModifier {
    let onGlass: Bool
    private let shape = RoundedRectangle(cornerRadius: Glass.panelCornerRadius, style: .continuous)

    func body(content: Content) -> some View {
        if onGlass {
            content.clipShape(shape).glassSheet(in: shape)
        } else {
            content
        }
    }
}

private struct NoticeRow: View {
    let text: String
    var action: String?
    var perform: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(text)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action {
                Button(action, action: perform)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
        .frame(minHeight: 22)
    }
}
