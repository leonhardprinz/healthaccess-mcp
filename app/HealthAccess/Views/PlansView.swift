import SwiftUI

/// The Plans tab, in the order every tab uses: header, status tile, Folder, Your AI, Sync, the plans, ideas for your AI.
struct PlansView: View {
    @Environment(AppModel.self) private var model
    @State private var path: [HomeRoute] = []
    @State private var showPicker = false
    @State private var showChoice = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    plansTile
                } header: {
                    TabHeader(title: "Import workout plans", line: "AI-written plans, scheduled on your Watch.")
                } footer: {
                    Text(plansExplainer)
                        .foregroundStyle(Color.quiet)
                }

                let latest = model.latestPlan
                if let latest {
                    Section {
                        LatestPlanCard(item: latest) { path.append(.parts(latest)) }
                    } header: {
                        SectionTitle("Latest plan")
                    } footer: {
                        Text("More has two other ways to your Watch, both without a date. Health Access cannot take those workouts off again. To remove one, swipe left on it in the Workout app.")
                            .foregroundStyle(Color.quiet)
                    }
                }

                Section {
                    FolderRow(subfolder: "plans", pickFolder: { pickFolder() })
                } header: {
                    SectionTitle("Folder")
                } footer: {
                    Text("Your AI writes workout plans here. Health Access reads them.")
                        .foregroundStyle(Color.quiet)
                }

                Section {
                    ConnectRow()
                } header: {
                    SectionTitle("Your AI")
                }

                Section {
                    Toggle(isOn: Binding(get: { model.settings.autoPutOnWatch }, set: { model.requestAutoPutOnWatch($0) })) {
                        InfoRow(symbol: "applewatch", tint: .access,
                                title: "Automatic",
                                line: model.settings.autoPutOnWatch
                                    ? "New plans go onto your Watch for the time in the plan."
                                    : "Off. You tap Put on Watch for each plan.")
                    }
                    if let result = model.results["auto"] { ResultLine(result: result, undoKey: "auto") }
                    Toggle(isOn: Binding(get: { model.settings.tidyWatch }, set: { on in
                        model.settings.tidyWatch = on
                        model.log("tidy the Watch \(on ? "on" : "off")", .plan)
                    })) {
                        InfoRow(symbol: "tray.and.arrow.up", tint: .access,
                                title: "Tidy the Watch",
                                line: model.settings.tidyWatch
                                    ? "Only plans ahead and the last one stay on the Watch."
                                    : "Off. Old plans stay on the Watch.")
                    }
                    Picker(selection: Binding(get: { model.settings.paceAlertMetric }, set: { metric in
                        model.settings.paceAlertMetric = metric
                        model.log("pace alerts \(metric.rawValue)", .plan)
                    })) {
                        ForEach(PaceAlertMetric.allCases) { Text($0.title).tag($0) }
                    } label: {
                        InfoRow(symbol: "speedometer", tint: .access,
                                title: "Pace alerts",
                                line: model.settings.paceAlertMetric.line)
                    }
                } header: {
                    SectionTitle("Sync to Watch")
                } footer: {
                    Text("Automatic runs when you open the app or iOS wakes it, usually within hours. Pull down to check now. The app tidies the Watch each time a plan goes onto it. Pace alerts are for run and ride plans that leave the choice to the app. A plan on the Watch keeps its alerts until you put it on again.")
                        .foregroundStyle(Color.quiet)
                }

                let waiting = model.needsYou.filter { $0.id != latest?.id }
                let onWatch = model.plansOnWatch.filter { $0.id != latest?.id }
                let earlier = model.plansEarlier.filter { $0.id != latest?.id }
                if !waiting.isEmpty {
                    Section {
                        ForEach(waiting) { item in PlanRow(item: item) { path.append(.parts(item)) } }
                    } header: {
                        SectionTitle("Waiting for you")
                    }
                }
                if !onWatch.isEmpty {
                    Section {
                        ForEach(onWatch) { item in ScheduledPlanRow(item: item) { path.append(.parts(item)) } }
                    } header: {
                        SectionTitle("On your Watch")
                    }
                }
                if !earlier.isEmpty {
                    Section {
                        ForEach(earlier) { item in ScheduledPlanRow(item: item) { path.append(.parts(item)) } }
                    } header: {
                        SectionTitle("Earlier")
                    }
                }
                let invalid = model.plansInvalid
                if !invalid.isEmpty {
                    Section {
                        ForEach(invalid) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.file).font(.subheadline.monospaced())
                                Text(item.parseError ?? "unknown error").font(.footnote).foregroundStyle(Color.quiet)
                            }
                        }
                    } header: {
                        SectionTitle("Could not read")
                    }
                }
                if latest == nil && waiting.isEmpty && onWatch.isEmpty && earlier.isEmpty && invalid.isEmpty {
                    Section {
                        InfoRow(symbol: "tray", tint: .quiet, title: "No workout plans yet",
                                line: "Ask your AI for a workout plan. Say which day and time.")
                    } header: {
                        SectionTitle("Your workout plans")
                    }
                }

                Section {
                    NavigationLink(value: HomeRoute.prompts(.plans)) {
                        InfoRow(symbol: "text.bubble", tint: .access, title: "Prompts",
                                line: "\(Prompts.in(.plans).count) ideas to plan workouts, any sport")
                    }
                } header: {
                    SectionTitle("Ideas for your AI")
                } footer: {
                    Text("Suggestions only.")
                        .foregroundStyle(Color.quiet)
                }
            }
            .listStyle(.insetGrouped)
            .brandGround()
            .toolbar(.hidden, for: .navigationBar)
            .refreshable { await model.checkPlansNow() }
            .task { await model.refreshWatchSchedule() }
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .settings: SettingsView()
                case .sessions: SessionsView()
                case .days: DaysView()
                case .prompts(let group): PromptsView(group: group)
                case .prompt(let prompt): PromptDetailView(prompt: prompt)
                case .clients: ClientsView()
                case .parts(let item): PlanPartsView(item: item)
                case .session(let entry): SessionDetailView(entry: entry)
                }
            }
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { model.requestFolder(url) }
            }
                .folderChoice(isPresented: $showChoice) { showPicker = true }
        }
    }

    private func pickFolder() {
        if model.folder == nil { showChoice = true } else { showPicker = true }
    }

    /// One plain paragraph under the tile: what happens to plans on their own, and what needs a tap.
    private var plansExplainer: String {
        if model.folder == nil || model.folderStale {
            return "Your AI writes workout plans into a plans folder inside your Health data folder. Pick that folder, or the cloud drive, so the app can see them."
        }
        let waiting = model.needsYou.filter { model.results["plan:\($0.id)"] == nil }.count
        if model.settings.autoPutOnWatch {
            return waiting > 0
                ? "Automatic is on. These plans go onto your Watch by themselves the next time iOS wakes the app, usually within hours. Tap Put on Watch to do it now."
                : "Automatic is on. When iOS wakes the app or you open it, new plans from your AI go onto your Watch by themselves. This usually happens within hours."
        }
        return waiting > 0
            ? "Each plan goes onto your Watch for the day and time it names, ready in the Workout app. With Automatic on, new plans get there without a tap."
            : "Nothing waiting. When your AI writes a plan, you get a notification. Then tap Put on Watch here. With Automatic on, plans go onto your Watch without a tap."
    }

    /// Where plans stand: a green check when nothing waits, the count when plans wait for you, Pick folder when the
    /// folder is missing.
    private var plansTile: some View {
        let waiting = model.needsYou.filter { model.results["plan:\($0.id)"] == nil }.count
        let onWatch = model.plansOnWatch.count
        let noFolder = model.folder == nil || model.folderStale
        let checked = model.lastPlanCheck.map { "checked \(Format.ago($0))" } ?? "not checked yet"
        if noFolder {
            return StatusTile(state: .needs, title: "Folder missing", detail: "Pick a folder, or a cloud drive that your AI writes to.",
                              buttonTitle: "Pick folder", action: { pickFolder() })
        }
        if waiting > 0 {
            return StatusTile(state: .arrived,
                              title: "\(waiting) plan\(waiting == 1 ? "" : "s") waiting",
                              detail: "Tap Put on Watch below, or turn on Automatic.")
        }
        return StatusTile(state: .done, title: "Up to date",
                          detail: "\(onWatch == 0 ? "Nothing" : "\(onWatch)") on your Watch · \(checked)")
    }
}

/// Under the first plan put on the Watch by hand, once: the next ones can go on by themselves. The button leads to the
/// same confirmation as the Automatic switch.
struct AutoOfferLine: View {
    @Environment(AppModel.self) private var model
    let key: String

    private var offer: some View {
        Text("The next plans can go on by themselves.").font(.footnote).foregroundStyle(Color.quiet)
    }

    private var button: some View {
        Button("Turn on Automatic") { model.requestAutoPutOnWatch(true) }.buttonStyle(.bordered)
    }

    var body: some View {
        if model.autoOfferKey == key && !model.settings.autoPutOnWatch {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { offer.lineLimit(1); Spacer(minLength: 8); button.fixedSize() }
                VStack(alignment: .leading, spacing: 8) { offer; button }
            }
        }
    }
}

/// A plan that is (or was) on the Watch: when, how it got there, and Remove from Watch while it is still ahead.
struct ScheduledPlanRow: View {
    @Environment(AppModel.self) private var model
    let item: PlanItem
    let seeParts: () -> Void

    private var key: String { "plan:\(item.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AdaptiveRow(alignment: .firstTextBaseline) {
                Text(item.name).font(.headline)
                Spacer().hiddenWithLargeText()
                if let doc = item.doc { Text(doc.sportWords).font(.subheadline).foregroundStyle(Color.quiet) }
            }
            Text(line).font(.subheadline).foregroundStyle(Color.quiet)
            if let result = model.results[key] {
                ResultLine(result: result, undoKey: key)
            } else if item.state == .scheduled, (item.status?.scheduledFor ?? .distantFuture) > Date() {
                ButtonRow {
                    Button("Remove from Watch") { model.requestRemoveFromWatch(item) }
                        .buttonStyle(.bordered)
                    Button("See parts", action: seeParts)
                        .buttonStyle(.bordered)
                }
            } else if item.state == .cancelled {
                Button("Put on Watch") { model.requestPutOnWatch(item) }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }

    private var line: String {
        let when = item.status?.scheduledFor.map { Format.dayTime($0) }
        switch item.state {
        case .cancelled:
            return when.map { "Removed from your Watch. Was for \($0)." } ?? "Removed from your Watch."
        default:
            if item.status?.method == "preview" { return "Added through Apple's preview, without a date." }
            guard let when, let date = item.status?.scheduledFor else { return "On your Watch." }
            return date > Date() ? "Workout app → Scheduled, for \(when)." : "Was on your Watch for \(when)."
        }
    }
}

/// The plan your AI wrote last, on its own: where it stands, whether Apple's schedule still holds it, and every way
/// to get it onto the Watch again (put on again, Apple's preview, the workout file).
struct LatestPlanCard: View {
    @Environment(AppModel.self) private var model
    let item: PlanItem
    /// A button, not a NavigationLink: a list draws a link as a row with an arrow, whatever its button style says.
    let seeParts: () -> Void

    private var key: String { "plan:\(item.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveRow(alignment: .firstTextBaseline) {
                Text(item.name).font(.headline)
                Spacer().hiddenWithLargeText()
                if let doc = item.doc { Text(doc.sportWords).font(.subheadline).foregroundStyle(Color.quiet) }
            }
            if let doc = item.doc { Text(doc.summaryLine).font(.subheadline).foregroundStyle(Color.quiet) }
            if let result = model.results[key] {
                ResultLine(result: result, undoKey: key)
                AutoOfferLine(key: key)
            } else {
                Text(stateLine).font(.footnote).foregroundStyle(Color.quiet)
                if let check = scheduleLine { Text(check).font(.footnote).foregroundStyle(Color.quiet) }
            }
            ButtonRow {
                Button(item.state == .scheduled ? "Put on Watch again" : "Put on Watch") { model.requestPutAgain(item) }
                    .mainButton()
                Button("See parts", action: seeParts)
                    .buttonStyle(.bordered)
                Menu("More") {
                    Button("Apple's preview", systemImage: "eye") { model.requestPreview(item) }
                    Button("Share as file", systemImage: "square.and.arrow.up") { Task { await model.shareWorkoutFile(item) } }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }

    private var stateLine: String {
        let when = item.status?.scheduledFor.map { Format.dayTime($0) }
        switch item.state {
        case .pending:
            return "Not on your Watch yet."
        case .failed:
            return "Could not put it on your Watch: \(item.status?.error ?? "unknown error")"
        case .cancelled:
            return when.map { "Removed from your Watch. Was for \($0)." } ?? "Removed from your Watch."
        case .scheduled:
            if item.status?.method == "preview" { return "Added through Apple's preview, without a date." }
            guard let when, let date = item.status?.scheduledFor else { return "On your Watch." }
            return date > Date() ? "On your Watch for \(when)." : "Was on your Watch for \(when)."
        case .invalid:
            return item.parseError ?? "Could not read it."
        }
    }

    /// What Apple's scheduler says right now, for a plan the app scheduled. If the Watch does not show a plan the
    /// scheduler holds, the Watch has not got it: Put on Watch again sends it anew.
    private var scheduleLine: String? {
        guard item.state == .scheduled, item.status?.method == "schedule", let check = model.onSchedule(item) else { return nil }
        if check.held { return "Apple's schedule has it. Not on the Watch? Put it on again." }
        return "Apple's schedule no longer has it. Put it on again."
    }
}
