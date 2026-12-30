import SwiftUI

/// The Settings tab: the same header as Export and Plans, then Access · What gets exported · Privacy · About.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showPicker = false
    @State private var showChoice = false

    var body: some View {
        @Bindable var settings = model.settings
        List {
            Section {
                EmptyView()
            } header: {
                TabHeader(title: "Settings", line: "Folders, permissions and privacy.")
            }

            Section {
                Button { if model.folder == nil { showChoice = true } else { showPicker = true } } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        row("Health data", model.folder?.displayNameWithProvider ?? "None yet")
                        Text("The app writes your finished workouts and days here. Tap to change.").font(.footnote).foregroundStyle(Color.quiet)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if let result = model.results["folder"] { ResultLine(result: result, undoKey: "folder") }
                if !FolderStore.usesAppFolder || model.folder == nil {
                    Button("Keep the folder on this iPhone instead") { model.requestAppFolder() }
                }
                Button { model.openInFiles(subfolder: "plans") } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        row("Workout plans", model.folder.map { "\($0.displayName) / plans" } ?? "None yet")
                        Text("Your AI writes workout plans here, inside the Health data folder.").font(.footnote).foregroundStyle(Color.quiet)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.folder == nil)
                Button { Task { await healthTapped() } } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        row("Health access", healthText)
                        if model.healthStatus == .requested {
                            Text("You can change this in Health → Sharing → Apps → Health Access.").font(.footnote).foregroundStyle(Color.quiet)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { Task { await notificationsTapped() } } label: {
                    row("Notifications", notificationsText).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } header: {
                SectionTitle("Access")
            } footer: {
                Text("Read only. Health Access never writes to Health.\n\n\(FolderPickerCopy.greyedOut)")
                    .foregroundStyle(Color.quiet)
            }

            CloudSection()
            CloudOptionsSection()

            Section {
                Toggle(isOn: Binding(get: { settings.includeReproductive }, set: { model.setIncludeReproductive($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reproductive health")
                        Text("Cycle, pregnancy, breastfeeding, tests.").font(.footnote).foregroundStyle(Color.quiet)
                    }
                }
                Toggle(isOn: Binding(get: { settings.includeECGVoltage }, set: { model.setIncludeECGVoltage($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ECG voltage")
                        Text("The raw ECG trace. Large files.").font(.footnote).foregroundStyle(Color.quiet)
                    }
                }
                if HealthService.medicationsAvailable {
                    Button { model.requestMedications() } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            row("Medications", settings.medicationsRequested ? "Chosen in Health" : "Not exported")
                            Text("Names and doses. You choose each medication on Apple's list.").font(.footnote).foregroundStyle(Color.quiet)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if let result = model.results["medications"] { ResultLine(result: result, undoKey: "medications") }
                }
                NavigationLink { HistoryView() } label: {
                    let _ = model.backlog.revision
                    VStack(alignment: .leading, spacing: 2) {
                        row("Older data", historyText)
                        Text("Import the years before you set the app up.").font(.footnote).foregroundStyle(Color.quiet)
                    }
                }
            } header: {
                SectionTitle("What gets exported")
            } footer: {
                Text("The app exports everything else that has data: \(HealthTypes.all.count) Health types.")
                    .foregroundStyle(Color.quiet)
            }

            Section {
                NavigationLink { WhatLeftView() } label: {
                    row("What left this phone", NetworkLedger.shared.entries.isEmpty ? "Nothing" : "\(NetworkLedger.shared.entries.count) events")
                }
                Toggle(isOn: Binding(get: { settings.usageStatisticsEnabled }, set: { model.requestUsageStatistics($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Usage statistics")
                        Text(model.usageStatisticsAvailable
                             ? "Which features you use. Never health data."
                             : "Not available in this build.")
                            .font(.footnote).foregroundStyle(Color.quiet)
                    }
                }
                .disabled(!model.usageStatisticsAvailable)
                NavigationLink { SyncLogView() } label: {
                    row("Sync log", [settings.lastObserverFire, settings.lastSleepWake].compactMap { $0 }.max().map { "Last wake \(Format.clock($0))" } ?? "No wake yet")
                }
            } header: {
                SectionTitle("Privacy")
            } footer: {
                Text(model.cloud.connected.isEmpty
                     ? "No account, no server. Your data stays in your folder."
                     : "No account with us, no server of ours. Your data goes into your folder and to the cloud drive you connected.")
                    .foregroundStyle(Color.quiet)
            }

            Section {
                ValueRow("Version", value: "\(HealthAccessJSON.appVersion) (\(HealthAccessJSON.appBuild))")
                if let url = URL(string: SetupMessage.siteURL) {
                    Link(destination: url) { row("Docs", "healthaccessmcp.com") }
                }
                if let url = URL(string: SetupMessage.supportURL) {
                    Link(destination: url) { row("Support", "support@healthaccessmcp.com") }
                }
                if let url = URL(string: SetupMessage.privacyURL) {
                    Link(destination: url) { row("Privacy policy", "") }
                }
                Button("Restore purchases") { Task { await model.restoreSupport() } }
                if let result = model.results["restore"] { ResultLine(result: result, undoKey: "restore") }
            } header: {
                SectionTitle("About")
            } footer: {
                Text("Free and open source, by Prinz Tech Consulting.")
                    .foregroundStyle(Color.quiet)
            }
        }
        .listStyle(.insetGrouped)
        .brandGround()
        .toolbar(.hidden, for: .navigationBar)
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.requestFolder(url) }
        }
        .folderChoice(isPresented: $showChoice) { showPicker = true }
    }

    private func row(_ label: String, _ value: String) -> some View {
        AdaptiveRow {
            Text(label).foregroundStyle(.primary)
            Spacer().hiddenWithLargeText()
            // Color.secondary, not .secondary: inside a link that one is a pale blue nobody can read.
            Text(value).foregroundStyle(Color.quiet).multilineTextAlignment(.trailing).font(.subheadline)
        }
    }

    private var historyText: String {
        let settings = model.settings
        if model.historyUnderWay {
            if model.backlog.running { return "Importing" }
            return settings.historyPaused ? "Paused" : "Waiting"
        }
        if settings.historyFinishedAt != nil, let start = settings.historyStart { return "Since \(Format.date(start))" }
        return "Last \(settings.backfillDays) days"
    }

    private var healthText: String {
        switch model.healthStatus {
        case .unavailable: return "not available"
        case .notRequested: return "not requested"
        case .requested: return "Managed in Health"
        }
    }

    private var notificationsText: String {
        switch model.notificationStatus {
        case .authorized, .provisional, .ephemeral: return "On"
        case .denied: return "Off"
        default: return "not requested"
        }
    }

    /// iOS does not expose read grants; after the first request the row opens the Health app, where they are managed.
    private func healthTapped() async {
        if model.healthStatus == .notRequested {
            await model.requestHealthAccess()
        } else if let url = URL(string: "x-apple-health://") {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }

    private func notificationsTapped() async {
        if model.notificationStatus == .notDetermined {
            await model.requestNotifications()
        } else {
            openSystemSettings()
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

/// A real screen. Lists every outgoing network call this session; empty unless usage statistics are on.
struct WhatLeftView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let entries = NetworkLedger.shared.entries
        List {
            if entries.isEmpty {
                Section {
                    Text(model.settings.usageStatisticsEnabled
                         ? "Nothing yet this session. With usage statistics on, event names go to \(model.usageStatisticsHost) as they happen."
                         : "Nothing. Health Access has no server.")
                } footer: {
                    Text("Your health data goes only into the folder you picked and, with Cloud upload on, to the drive you connected. A service such as iCloud Drive can copy the folder to your computer. That is the service's work, not this app's.")
                        .foregroundStyle(Color.quiet)
                }
            } else {
                Section {
                    ForEach(entries.reversed()) { entry in
                        AdaptiveRow {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.event).font(.body.monospaced())
                                Text(entry.host).font(.footnote).foregroundStyle(Color.quiet)
                            }
                            Spacer().hiddenWithLargeText()
                            Text(Format.clock(entry.at)).font(.footnote.monospacedDigit()).foregroundStyle(Color.quiet)
                        }
                    }
                } header: {
                    Text("This session")
                } footer: {
                    Text("Each upload to a cloud drive you connected shows here by drive, with the number of files. The files go to your own account there. Usage statistics, when on, are event names with counts, durations and the app and iOS versions. The PostHog SDK sends them in batches under a random install id. They carry no health values, file names or folder paths.")
                        .foregroundStyle(Color.quiet)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("What left this phone")
        .navigationBarTitleDisplayMode(.inline)
    }
}
