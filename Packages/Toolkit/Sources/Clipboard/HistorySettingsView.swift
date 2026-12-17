import AppKit
import Core
import SwiftUI
import UniformTypeIdentifiers

/// This view is in the settings window, which follows light and dark mode. Thus it uses system colors and not
/// `Style`.
struct HistorySettingsView: View {
    let history: ClipboardHistory

    var body: some View {
        Group {
            Toggle(isOn: setting(\.isPaused, { !$0 }, { !$0 })) {
                Text("Save what I copy")
                Text("Only on this Mac. Anything marked private, such as a password from a password manager, is never saved.")
            }
            if let problem = history.problem { Label(problem, systemImage: "exclamationmark.triangle") }
            if history.access != .allowed {
                LabeledContent {
                    Button("Open System Settings") { openClipboardPrivacySettings() }
                } label: {
                    Text("Clipboard access")
                    Text(history.access == .denied
                        ? "Off, so nothing is saved. Allow Notchery under Privacy & Security, Paste from Other Apps."
                        : "macOS asks every time, so copies are not saved by themselves. Allow Notchery under Privacy & Security, Paste from Other Apps.")
                }
            }
            Picker(selection: setting(\.maximumCount, { $0 }, { $0 })) {
                ForEach(HistorySettings.counts, id: \.self) { Text("\($0.formatted()) items").tag($0) }
            } label: {
                Text("Keep at most")
                Text("Older items are deleted. Pinned items always stay.")
            }
            Picker("Delete after", selection: setting(\.maximumDays, { $0 }, { $0 })) {
                ForEach(HistorySettings.ages, id: \.self) { Text(Self.ageTitle($0)).tag($0) }
            }
            ExcludedApps(history: history)
        }
        .disabled(!history.isLoaded)
        .onAppear { history.refreshAccess() }
    }

    private func setting<Stored, Shown>(
        _ path: WritableKeyPath<HistorySettings, Stored>, _ show: @escaping (Stored) -> Shown, _ store: @escaping (Shown) -> Stored
    ) -> Binding<Shown> {
        Binding { show(history.settings[keyPath: path]) } set: { value in history.change { $0[keyPath: path] = store(value) } }
    }

    static func ageTitle(_ days: Int?) -> String {
        switch days {
        case nil: "Never"
        case 1: "1 day"
        case 365: "1 year"
        case let days?: "\(days) days"
        }
    }
}

private struct ExcludedApps: View {
    let history: ClipboardHistory
    @ViewState private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(history.settings.excluded) { app in
                LabeledContent(app.name) {
                    Button("Remove") { history.include(app) }.accessibilityLabel("Remove \(app.name)")
                }
            }
            Menu("Add app") {
                ForEach(candidates) { app in Button(app.name) { history.exclude(app) } }
                Divider()
                Button("Other…", action: choose)
            }
            .fixedSize()
        } label: {
            LabeledContent {
                Text(history.settings.excluded.count.formatted())
            } label: {
                Text("Excluded apps")
                Text("Nothing is saved while one of these is in front, or just after. macOS does not say which app copied, so something an app copies in the background counts as the app in front.")
            }
        }
        let old = history.itemsFromExcludedApps
        if !old.isEmpty {
            LabeledContent("Saved earlier from excluded apps") {
                Button("Delete \(old.count) \(old.count == 1 ? "item" : "items")") { history.deleteItemsFromExcludedApps() }
            }
        }
    }

    private var candidates: [SourceApp] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(SourceApp.init)
            .filter { !history.settings.excludes([$0]) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Exclude"
        panel.begin { response in
            MainActor.assumeIsolated {
                guard response == .OK else { return }
                for url in panel.urls {
                    guard let id = Bundle(url: url)?.bundleIdentifier else { continue }
                    history.exclude(SourceApp(bundleID: id, name: url.deletingPathExtension().lastPathComponent))
                }
            }
        }
    }
}
