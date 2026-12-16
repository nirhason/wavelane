import AppKit
import AudioEngine
import SwiftUI

/// Every app on this Mac, in place of the mixer: a click pins an app to the
/// top of the mixer, open or not, so that its sound can be set beforehand.
struct AddAppView: View {
    let model: MixerModel
    /// What to list instead of looking on disk; for pictures.
    var sample: [InstalledApp]?
    let onDone: () -> Void

    @State private var apps: [InstalledApp]?
    @State private var search = ""
    @FocusState private var searching: Bool

    private var listed: [InstalledApp] { InstalledApps.matching(search, in: sample ?? apps ?? []) }
    private var pinned: Set<String> { Set(model.snapshot.apps.filter { $0.pinned && !$0.hidden }.map(\.id)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button(action: onDone) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                        Text("Mixer").font(.system(size: 12))
                    }
                    .foregroundStyle(Clear.quiet)
                    .frame(height: 22)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .frame(width: 70, alignment: .leading)
                Spacer()
                Text("Add Application").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Done", action: onDone)
                    .controlSize(.small)
                    .frame(width: 70, alignment: .trailing)
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Clear.quiet)
                TextField("Search", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searching)
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            ScrollView {
                let pinned = pinned
                LazyVStack(spacing: 2) {
                    ForEach(listed) { app in
                        Line(app: app, isAdded: pinned.contains(app.id)) { toggle(app, isAdded: pinned.contains(app.id)) }
                    }
                }
                .padding(.horizontal, Glass.contentPadding)
            }
            .padding(.horizontal, -Glass.contentPadding)
            .frame(height: 380)
            .overlay {
                if sample == nil, apps == nil {
                    ProgressView().controlSize(.small)
                } else if listed.isEmpty {
                    Text("No app with that name").font(.system(size: 12)).foregroundStyle(Clear.quiet)
                }
            }
        }
        .task {
            searching = true
            guard sample == nil else { return }
            apps = await Task.detached { InstalledApps.scan(InstalledApps.folders) }.value
        }
    }

    private func toggle(_ app: InstalledApp, isAdded: Bool) {
        model.send(.setAppPinned(app.id, !isAdded))
        // Asked for by name, it must not stay out of sight.
        if !isAdded, model.snapshot.apps.contains(where: { $0.id == app.id && $0.hidden }) {
            model.send(.setAppHidden(app.id, false))
        }
    }

    private struct Line: View {
        let app: InstalledApp
        let isAdded: Bool
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                        .resizable()
                        .frame(width: 26, height: 26)
                        .accessibilityHidden(true)
                    Text(app.name).font(.system(size: 12.5)).lineLimit(1)
                    Spacer()
                    Image(systemName: isAdded ? "checkmark.circle.fill" : "plus.circle")
                        .font(.system(size: 15))
                        .foregroundStyle(isAdded ? AnyShapeStyle(Clear.accent) : AnyShapeStyle(Clear.quiet))
                }
                .padding(.horizontal, 6)
                .frame(height: 32)
                .background(Color.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(isAdded ? "In the mixer. Click to unpin" : "Pin \(app.name) to the mixer")
            .accessibilityLabel(app.name)
            .accessibilityValue(isAdded ? "Added" : "Not added")
        }
    }
}
