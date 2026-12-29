import Foundation
import HealthKit
import Observation
import StoreKit
import SwiftUI
import UIKit
import UserNotifications
import WorkoutKit

/// The one object the UI talks to. Owns the folder, the sync runs, plans, the briefing and the log.
/// Every user action goes through a `Confirmation` (one sentence, Confirm/Cancel), then shows an `ActionResult`
/// in the row it came from, with Undo for 10 seconds where undoing is possible.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let settings = AppSettings.shared
    /// The support card on the Export tab and Restore purchases in Settings.
    let support = SupportStore(settings: AppSettings.shared)
    @ObservationIgnored let health = HealthService.shared
    /// The cloud drives the app uploads a copy of the folder to (Settings → Cloud upload).
    let cloud = CloudCenter()
    /// One upload run per drive, so a slow or silent drive never holds up another.
    @ObservationIgnored var cloudTasks: [CloudKind: Task<Void, Never>] = [:]

    // MARK: folder and files
    var folder: FolderStore?
    var folderStale = false
    var index: IndexDoc?
    var indexScan: IndexBuilder.Scan?
    /// workout id → `effort_source`, from the last scan of the files.
    var effortSources: [String: String] = [:]
    var dayFiles = 0
    var plans: [PlanItem] = []
    var clients: [ClientInfo] = []
    var logLines: [String] = []

    // MARK: state
    var isSyncing = false
    var syncError: String?
    var lastError: String?
    var healthStatus = HealthStatus.notRequested
    var notificationStatus = UNAuthorizationStatus.notDetermined
    var workoutKitStatus = "unknown"
    /// Set after a setup-message copy; shows "Waiting for your AI to connect…" until a client file appears.
    var waitingForClient = false
    /// Older days and workouts still being written: the gap after a pause, and "Import older data".
    var backlog = Backlog()

    // MARK: presentation
    enum Tab: Hashable { case export, plans, settings }
    /// Export (Home) or Plans. A plan notification switches to Plans.
    var selectedTab = Tab.export
    var confirmation: Confirmation?
    /// True while a sheet of its own shows the confirmation (the drive list opened from "Pick folder").
    var confirmationInSheet = false
    var shareItems: ShareItems?
    var previewing: PreviewSession?
    var showPreview = false
    /// Per row: what the last confirmed action did ("On your Watch for Sat 26 Oct 10:00. Workout app → Scheduled.").
    var results: [String: ActionResult] = [:]
    var undo: UndoToken?
    /// The plan row that offers Automatic under its result: the first plan put on the Watch by hand, once.
    var autoOfferKey: String?
    /// What Apple's scheduler holds for this app, read when the Import tab shows and after each change. Nil where
    /// WorkoutKit does not work (the simulator) or before the first read.
    var watchSchedule: [PlanInstaller.ScheduledEntry]?

    @ObservationIgnored private var launched = false
    /// A sync that is waiting for the running one to end before it runs itself.
    @ObservationIgnored private var syncQueued = false
    /// What the running sync does now. The watchdog names it in the log when a sync takes over a minute.
    @ObservationIgnored private var syncStep = ""
    /// Goes up by one when `RootView` should ask iOS for its rating prompt.
    private(set) var ratingRequests = 0
    @ObservationIgnored private var followUp: (@MainActor () -> Void)?
    @ObservationIgnored private var undoTimer: Task<Void, Never>?
    @ObservationIgnored private var unlockObserver: NSObjectProtocol?
    @ObservationIgnored private var autoRunning = false
    @ObservationIgnored var backlogTask: Task<Void, Never>?
    /// First and last sample per Health type over all time, read once per import run (see `lifetimeTypes()`).
    @ObservationIgnored var lifetimeRanges: (at: Date, ranges: [String: ClosedRange<Date>])?
    /// When plans/ was last read.
    var lastPlanCheck: Date?

    enum HealthStatus { case unavailable, notRequested, requested }

    struct Confirmation: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let confirmTitle: String
        /// While it runs, and whether Cancel may stop it.
        var busyTitle = "Working…"
        var canStop = false
        /// Returns what went wrong, or nil. With a text the sheet stays open and shows it.
        let attempt: @MainActor () async -> String?

        init(title: String, detail: String, confirmTitle: String, action: @escaping @MainActor () async -> Void) {
            self.title = title
            self.detail = detail
            self.confirmTitle = confirmTitle
            attempt = { await action(); return nil }
        }

        init(title: String, detail: String, confirmTitle: String, busyTitle: String, canStop: Bool, attempt: @escaping @MainActor () async -> String?) {
            self.title = title
            self.detail = detail
            self.confirmTitle = confirmTitle
            self.busyTitle = busyTitle
            self.canStop = canStop
            self.attempt = attempt
        }
    }

    struct ActionResult: Equatable {
        enum Kind { case done, failed }
        let kind: Kind
        let text: String
        let at: Date
    }

    struct UndoToken {
        let key: String
        let until: Date
        let perform: @MainActor () async -> Void
    }

    struct ShareItems: Identifiable {
        let id = UUID()
        let items: [Any]
    }

    struct PreviewSession {
        let item: PlanItem
        let plan: WorkoutPlan
    }

    /// One day file, as text for the Days screen.
    struct DaySummary: Identifiable, Hashable {
        let id: String      // yyyy-MM-dd
        let line: String
        let groups: [String]
    }

    /// done: all written, nothing to do (green check). working: a sync runs. waiting: iOS has to unlock first.
    /// failed: the last sync broke (Try again). needs: something only you can fix (orange, with its one button).
    enum StatusKind { case done, working, waiting, failed, needs }
    enum StatusAction { case pickFolder, allowHealth, allowNotifications, openSystemSettings, syncNow }

    struct StatusLine {
        let kind: StatusKind
        let title: String
        let detail: String
        var action: (title: String, kind: StatusAction)? = nil
    }

    enum Trigger: String {
        case manual, observer, bgtask, foreground, sleep, shortcut
        var tag: LogTag {
            switch self {
            case .manual, .foreground, .shortcut: return .sync
            case .observer, .sleep: return .observer
            case .bgtask: return .refresh
            }
        }
        var label: String {
            switch self {
            case .manual: return "pull"
            case .observer: return "wake"
            case .bgtask: return "refresh"
            case .foreground: return "open"
            case .sleep: return "sleep"
            case .shortcut: return "Shortcuts"
            }
        }
    }

    private init() {}

    // MARK: - derived

    var sessionCount: Int { index?.workouts.count ?? 0 }
    var usageStatisticsAvailable: Bool { Telemetry.shared.isAvailable }
    var usageStatisticsHost: String { Telemetry.shared.hostName ?? "PostHog" }

    /// "14 files · 13 listed · 1 duplicate hidden"
    var sessionFilesLine: String {
        guard let scan = indexScan else { return "\(sessionCount) listed" }
        let files = scan.entries.count + scan.dropped.count + scan.skipped.count
        var parts = ["\(files) file\(files == 1 ? "" : "s")", "\(scan.entries.count) listed"]
        if !scan.dropped.isEmpty { parts.append("\(scan.dropped.count) duplicate\(scan.dropped.count == 1 ? "" : "s") hidden") }
        if !scan.skipped.isEmpty { parts.append("\(scan.skipped.count) unreadable") }
        return parts.joined(separator: " · ")
    }

    /// The rows a human has to act on: plans without a status (or whose last attempt failed), plus the rows that just
    /// collapsed into a result during this visit.
    var needsYou: [PlanItem] {
        plans.filter { $0.state == .pending || $0.state == .failed || results["plan:\($0.id)"] != nil }
    }

    /// Plans on the Watch whose time is still ahead (or less than two hours ago).
    var plansOnWatch: [PlanItem] {
        let cutoff = Date().addingTimeInterval(-2 * 3600)
        return plans.filter { $0.state == .scheduled && ($0.status?.scheduledFor ?? .distantFuture) >= cutoff && results["plan:\($0.id)"] == nil }
            .sorted { ($0.status?.scheduledFor ?? .distantFuture) < ($1.status?.scheduledFor ?? .distantFuture) }
    }

    /// Plans whose time has passed, and plans removed from the Watch.
    var plansEarlier: [PlanItem] {
        let cutoff = Date().addingTimeInterval(-2 * 3600)
        return plans.filter {
            results["plan:\($0.id)"] == nil &&
            (($0.state == .scheduled && ($0.status?.scheduledFor ?? .distantFuture) < cutoff) || $0.state == .cancelled)
        }
    }

    var plansInvalid: [PlanItem] { plans.filter { $0.state == .invalid } }

    /// The plan your AI wrote last (by `created_at`), shown on its own at the top of the Import tab.
    var latestPlan: PlanItem? {
        plans.filter { $0.doc != nil }.max { ($0.doc?.createdAt ?? .distantPast) < ($1.doc?.createdAt ?? .distantPast) }
    }

    /// Whether Apple's scheduler holds this plan now, and for when. Nil when that is not known.
    func onSchedule(_ item: PlanItem) -> (held: Bool, date: Date?)? {
        guard let watchSchedule else { return nil }
        guard let id = item.status?.workoutkitId.flatMap(UUID.init(uuidString:)) else { return (false, nil) }
        let entry = watchSchedule.first { $0.id == id }
        return (entry != nil, entry?.date)
    }

    /// The most recently seen AI, when one was seen within 7 days.
    var connectedClient: ClientInfo? {
        clients.first { $0.isConnected() }
    }

    var status: StatusLine {
        if folder == nil || folderStale {
            return StatusLine(kind: .needs, title: "Folder missing",
                              detail: folderStale ? "The saved folder moved or is gone. Pick it again." : "Pick a folder, or a cloud drive that your AI reads.",
                              action: ("Pick folder", .pickFolder))
        }
        if healthStatus == .notRequested {
            return StatusLine(kind: .needs, title: "Needs Health access", detail: "Read only. You choose the types.", action: ("Allow Health access", .allowHealth))
        }
        if healthStatus == .unavailable {
            return StatusLine(kind: .failed, title: "No Health on this device", detail: "Health Access needs an iPhone with the Health app.")
        }
        if notificationStatus == .notDetermined {
            return StatusLine(kind: .needs, title: "Notifications off", detail: "The app needs them for one thing: to tell you when your AI wrote a plan.", action: ("Allow notifications", .allowNotifications))
        }
        if notificationStatus == .denied {
            return StatusLine(kind: .needs, title: "Notifications off", detail: "Turn them on in Settings to hear when your AI wrote a plan.", action: ("Open Settings", .openSystemSettings))
        }
        if isSyncing {
            return StatusLine(kind: .working,
                              title: settings.lastSync == nil ? "Writing your last \(settings.backfillDays) days" : "Syncing",
                              detail: "Reading Health, writing files.")
        }
        if backlog.running {
            return StatusLine(kind: .working, title: historyUnderWay ? "Importing older data" : "Filling in missing days", detail: backlogLine)
        }
        if settings.deferredSync {
            return StatusLine(kind: .waiting, title: "Waiting for unlock", detail: "Health is locked. The app writes the files when you unlock.")
        }
        if let syncError {
            return StatusLine(kind: .failed, title: "Sync failed", detail: syncError, action: ("Try again", .syncNow))
        }
        return StatusLine(kind: .done, title: "Up to date",
                          detail: "\(sessionCount) workout\(sessionCount == 1 ? "" : "s") · synced \(settings.lastSync.map { Format.ago($0) } ?? "never")")
    }

    /// The workout a sync wrote within the last day, while its file is still listed: the Export tab shows it in place
    /// of "Up to date".
    var syncedWorkout: (info: SyncedWorkout, entry: IndexEntry)? {
        guard status.kind == .done, let info = settings.lastSyncedWorkout,
              Date().timeIntervalSince(info.writtenAt) < 24 * 3600,
              let entry = index?.workouts.first(where: { $0.id == info.id }) else { return nil }
        return (info, entry)
    }

    static let syncedExplainer = "Nothing to do. Your AI can read it as soon as the folder reaches your computer. With iCloud Drive, that usually takes a minute or two."

    /// One plain paragraph under the status tile: what happens on its own from here, and what needs you.
    var statusExplainer: String {
        if folder == nil || folderStale {
            return "The app writes nothing until you pick where your files go. Pick a folder your computer can reach too, like iCloud Drive. Or pick a cloud drive that your AI reads."
        }
        if healthStatus == .notRequested {
            return "The app reads nothing until you allow Health access. You choose the types. The app only reads. It never writes to Health."
        }
        if healthStatus == .unavailable {
            return "This device has no Health app, so there is nothing to export."
        }
        if notificationStatus == .notDetermined || notificationStatus == .denied {
            return "Exports work without notifications. They only tell you when your AI wrote a workout plan."
        }
        if isSyncing {
            return "The app writes files now. If you leave before it is done, it continues the next time the app runs."
        }
        if backlog.running {
            return "Keep the app open and the phone unlocked while it writes the older files. If you leave, it continues where it stopped the next time you open the app. The app still writes new workouts on its own."
        }
        if settings.deferredSync {
            return "Your phone is locked, and iOS keeps Health data locked with it. The app writes the new files as soon as you unlock."
        }
        if syncError != nil {
            return "The app wrote nothing new. Tap Try again. If it keeps failing, the sync log in Settings says why."
        }
        return "Nothing to do. After every workout and every night's sleep, iOS wakes the app, even when it is closed. Then the app writes the new files into your folder. It pauses while the phone is locked. After you swipe the app away, it pauses until you open it again."
    }

    private var lastCheckLine: String {
        settings.lastSync.map { "last check \(Format.ago($0))" } ?? "no check yet"
    }

    // MARK: - lifecycle

    /// Synchronous part of launch: restore the folder and register the observer query before anything else happens.
    func bootstrap(launchedInBackground: Bool) {
        restoreFolder()
        log("launch v\(HealthAccessJSON.appVersion) (\(HealthAccessJSON.appBuild))\(launchedInBackground ? " while closed" : "")", .launch)
        unlockObserver = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                let model = AppModel.shared
                guard model.settings.deferredSync else { return }
                model.log("phone unlocked, writing the files now", .observer)
                await model.runSync(trigger: .observer)
            }
        }
        // Before Health access was asked for, the observer would end with "authorization not determined" and stay dead
        // for this launch: it is started by `requestHealthAccess` instead.
        if settings.healthAuthRequested { startObserver() }
    }

    private func startObserver() {
        guard HealthService.isAvailable else { return }
        health.stopObserving()
        health.startObserving { [weak self] error in
            await self?.observerFired(error)
        }
        health.startObservingSleep { [weak self] error in
            await self?.sleepObserverFired(error)
        }
    }

    func appDidLaunch() async {
        guard !launched else { return }
        launched = true
        logLines = await DiskLog.shared.load()
        if settings.telemetryEnabled {
            Telemetry.shared.start(installID: settings.installID)
            Telemetry.shared.capture(.appOpened)
        }
        support.start()
        await enableBackgroundDelivery()
        BackgroundRefresh.schedule()
        reloadIndex()
        rescanPlans()
        rescanClients()
        await refreshStatuses()
        await autoPutOnWatchIfOn()
        await syncIfDue(trigger: .foreground)
        queueSleepRewriteOnce()
        queueDayFiles115Once()
        queueDayFiles116Once()
        queueDayFiles117Once()
        kickBacklog()
    }

    /// 1.0.5 counts a night for the morning it ends on, where earlier versions split it at midnight. Day files of the
    /// last year are checked once more; only the ones whose values change are written.
    private func queueSleepRewriteOnce() {
        guard !settings.sleepByNight else { return }
        settings.sleepByNight = true
        guard let days = queueDayRewrite(maxDays: 365) else { return }
        log("sleep now counts for the morning it ends on: \(days.count) day files are checked again", .sync)
    }

    /// 1.1.5 reads the newest sample for the day's "latest" values (resting and walking heart rate, VO2 max and the
    /// others DayExporter.latest reads; earlier versions took the oldest one, issue #2) and writes every sleep stage
    /// interval (issue #1). Every day file the folder has is checked once more, history imports included; only the
    /// ones whose content changes are written.
    private func queueDayFiles115Once() {
        guard !settings.dayFiles115 else { return }
        settings.dayFiles115 = true
        guard let days = queueDayRewrite(maxDays: nil) else { return }
        log("day files now keep the newest resting heart rate, VO2 max and other latest values, and every sleep stage: \(days.count) day files are checked again", .sync)
    }

    /// 1.1.6 keeps small amounts: earlier versions rounded vitamins and minerals to whole milligrams, so everything under
    /// half a milligram was written as 0. Every day file is checked once more when Health has such a type; only the ones
    /// whose content changes are written. Waits for a launch with the folder at hand.
    private func queueDayFiles116Once() {
        guard !settings.dayFiles116, let folder else { return }
        settings.dayFiles116 = true
        guard Self.hasSmallAmounts(CatalogBuilder.typesWithData(folder: folder)), let days = queueDayRewrite(maxDays: nil) else { return }
        log("day files now keep small amounts such as vitamins: \(days.count) day files are checked again", .sync)
    }

    /// 1.1.7 adds heart rate by hour and during sleep (issue #5) and writes moods, assessments and audiograms in words
    /// instead of Swift's `HKStateOfMindLabel(rawValue: 17)`. Every day file is checked once more.
    private func queueDayFiles117Once() {
        guard !settings.dayFiles117 else { return }
        settings.dayFiles117 = true
        guard let days = queueDayRewrite(maxDays: nil) else { return }
        log("day files now have the heart rate by hour and during sleep: \(days.count) day files are checked again", .sync)
    }

    /// True when the catalog lists data for a type 1.1.6 writes with more digits, or when there is no catalog to ask.
    nonisolated static func hasSmallAmounts(_ typesWithData: Set<String>?) -> Bool {
        guard let typesWithData else { return true }
        return !typesWithData.isDisjoint(with: HealthUnits.smallAmountTypes)
    }

    /// Queues the day files already written for another pass, newest first, and returns the days queued.
    private func queueDayRewrite(maxDays: Int?) -> ClosedRange<Int>? {
        guard let days = Self.dayRewriteRange(today: DayRanges.number(of: Date()), lastDaySync: settings.lastDaySync,
                                              coverageStart: settings.dayCoverageStart, backfillDays: settings.backfillDays,
                                              maxDays: maxDays) else { return nil }
        var queue = settings.pendingDays
        queue.insert(days)
        settings.pendingDays = queue
        return days
    }

    /// The day files a one-time rewrite checks again: from the oldest one the folder has (or `maxDays` back) to the day
    /// before yesterday; today and yesterday are written by every sync anyway. `nil` on a new install, which writes
    /// every day file the new way already.
    nonisolated static func dayRewriteRange(today: Int, lastDaySync: Int?, coverageStart: Int?, backfillDays: Int, maxDays: Int?) -> ClosedRange<Int>? {
        guard lastDaySync != nil else { return nil }
        var from = coverageStart ?? (today - backfillDays)
        if let maxDays { from = max(from, today - maxDays) }
        guard from <= today - 2 else { return nil }
        return from...(today - 2)
    }

    func scenePhaseChanged(_ phase: ScenePhase) async {
        switch phase {
        case .active:
            guard launched else { return }
            if folder == nil { restoreFolder() }   // a bookmark that did not resolve at a launch while locked
            support.retryIfUnavailable()
            reloadIndex()
            rescanPlans()
            rescanClients()
            await refreshStatuses()
            await autoPutOnWatchIfOn()
            await syncIfDue(trigger: .foreground)
            kickBacklog()
            kickCloud()
        case .background:
            results = [:]
            undo = nil
            BackgroundRefresh.schedule()
            Telemetry.shared.flush()
        default:
            break
        }
    }

    /// Runs a sync when the app comes to the front after a deferred wake or when the last check is older than 15 minutes.
    private func syncIfDue(trigger: Trigger) async {
        guard settings.onboardingDone, folder != nil, settings.healthAuthRequested, !isSyncing else { return }
        let stale = settings.lastSync.map { Date().timeIntervalSince($0) > 15 * 60 } ?? true
        guard settings.deferredSync || stale else { return }
        await runSync(trigger: trigger)
    }

    private func observerFired(_ error: Error?) async {
        if let error {
            log("observer error: \(error.localizedDescription)", .observer)
            return
        }
        settings.lastObserverFire = Date()
        let state = UIApplication.shared.applicationState == .background ? "while closed" : "in front"
        log("observer fired (\(state))", .observer)
        await runSync(trigger: .observer)
    }

    private func sleepObserverFired(_ error: Error?) async {
        if let error {
            log("sleep observer error: \(error.localizedDescription)", .observer)
            return
        }
        // HealthKit also calls an observer once when it starts; only a wake while closed is news.
        guard UIApplication.shared.applicationState == .background else { return }
        settings.lastSleepWake = Date()
        log("sleep arrived (while closed)", .observer)
        await runSync(trigger: .sleep)
    }

    /// The Shortcuts action "Sync Health data". Waits for a sync that is already running (an app launched by Shortcuts
    /// syncs on launch too) instead of running a second one straight after it.
    func syncFromShortcut() async -> String {
        settings.lastShortcutRun = Date()
        log("sync asked by Shortcuts", .sync)
        guard folder != nil, settings.onboardingDone else { return "Open Health Access once and pick your folder first." }
        while !launched || isSyncing { try? await Task.sleep(for: .milliseconds(200)) }
        let fresh = settings.lastSync.map { Date().timeIntervalSince($0) < 60 } ?? false
        var ok = fresh
        if !fresh { ok = await runSync(trigger: .shortcut) }
        if settings.deferredSync { return "Health is locked. When you unlock your iPhone, Health Access writes the files on its own." }
        if !ok { return syncError.map { "Sync failed: \($0)" } ?? "Sync failed. The sync log in the app says why." }
        return "Synced: \(settings.lastSyncSummary.components(separatedBy: " · ").first ?? "done")."
    }

    func backgroundRefresh() async -> Bool {
        log("refresh task fired", .refresh)
        return await runSync(trigger: .bgtask)
    }

    // MARK: - folder

    private func restoreFolder() {
        guard let restored = FolderStore.restore() else { folder = nil; return }
        folder = restored.store
        folderStale = restored.stale
        if restored.stale { log("folder bookmark is stale, pick the folder again in Settings", .folder) }
    }

    /// The folder line after a relaunch, when this launch has no fresh result: "Folder: … Set Sat 25 Oct 11:21."
    var storedFolderResult: ActionResult? {
        guard let folder else { return nil }
        let when = settings.folderSetAt.map { " Set \(Format.dayTime($0))." } ?? ""
        return ActionResult(kind: .done, text: "Folder: \(folder.displayNameWithProvider).\(when)", at: settings.folderSetAt ?? .distantPast)
    }

    /// Picker result → one sentence → Confirm. Nothing is written before the user confirms.
    func requestFolder(_ url: URL, key: String = "folder") {
        let name = url.lastPathComponent
        let old = folder == nil ? "" : " The old folder stays as it is."
        confirmation = Confirmation(
            title: "Use \(name) as your Health data folder",
            detail: "The app writes your workouts and daily health data there, and your AI writes workout plans into its plans folder.\(old)",
            confirmTitle: "Use folder") { [weak self] in
                guard let self else { return }
                if self.setFolder(url) {
                    self.results[key] = ActionResult(kind: .done, text: "Folder: \(self.folder?.displayNameWithProvider ?? name). Set \(Format.clock(Date())).", at: Date())
                } else {
                    self.results[key] = ActionResult(kind: .failed, text: self.lastError ?? "Could not keep the folder.", at: Date())
                }
            }
    }

    /// "Keep it on this iPhone": no picker, a folder in the app's own storage. Asked for in the onboarding by people
    /// whose AI reads a cloud drive.
    func requestAppFolder(key: String = "folder") {
        confirmation = Confirmation(
            title: "Keep the folder on this iPhone",
            detail: "The app writes your workouts and daily health data into Health Access, under On My iPhone in the Files app. A folder there reaches no computer on its own. To carry it to your AI, switch on Cloud upload in Settings.",
            confirmTitle: "Use this iPhone") { [weak self] in
                guard let self else { return }
                if self.setFolder(nil) {
                    self.results[key] = ActionResult(kind: .done, text: "Folder: Health Access on this iPhone. Set \(Format.clock(Date())).", at: Date())
                } else {
                    self.results[key] = ActionResult(kind: .failed, text: self.lastError ?? "Could not make the folder.", at: Date())
                }
            }
    }

    /// A drive was connected while no folder was set: the files then live in the app's own storage, and the
    /// app uploads them from there.
    func keepFolderHereForCloud() {
        guard hasNoFolder else { return }
        if setFolder(nil) {
            results["folder"] = ActionResult(kind: .done, text: "Folder: Health Access on this iPhone. Set \(Format.clock(Date())).", at: Date())
        }
    }

    var hasNoFolder: Bool { folder == nil || folderStale }

    /// `nil` is the folder in the app's own storage.
    @discardableResult
    private func setFolder(_ url: URL?) -> Bool {
        do {
            let previous = folder?.root.standardizedFileURL.path
            let store = try url.map(FolderStore.save) ?? FolderStore.useAppFolder()
            folder = store
            folderStale = false
            settings.folderSetAt = Date()
            syncError = nil
            settings.lastCatalogAt = nil
            log("folder set: \(store.displayPath)", .folder)
            if let previous, previous != store.root.standardizedFileURL.path {
                // A different folder starts empty: write the sync window again and forget the day and history queues.
                backlogTask?.cancel()
                settings.resetAnchor()
                settings.resetDayState()
                settings.lastSync = nil
                settings.lastSyncedWorkout = nil
                backlog = Backlog()
                log("different folder: the app writes the last \(settings.backfillDays) days again there", .folder)
                if settings.onboardingDone, settings.healthAuthRequested {
                    Task { await self.runSync(trigger: .manual) }
                }
            }
            reloadIndex()
            rescanPlans()
            rescanClients()
            return true
        } catch {
            fail("folder bookmark failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Opens the folder in the Files app (the `shareddocuments` scheme is the Files app's own door).
    func openInFiles(subfolder: String? = nil) {
        guard let folder else { return }
        var target = folder.root
        if let subfolder {
            let sub = folder.root.appendingPathComponent(subfolder, isDirectory: true)
            if FileManager.default.fileExists(atPath: sub.path) { target = sub }
        }
        var components = URLComponents(url: target, resolvingAgainstBaseURL: false)
        components?.scheme = "shareddocuments"
        let filesApp = URL(string: "shareddocuments://")
        guard let url = components?.url else {
            if let filesApp { UIApplication.shared.open(filesApp) }
            return
        }
        log("open in Files", .ui)
        UIApplication.shared.open(url) { ok in
            if !ok, let filesApp { UIApplication.shared.open(filesApp) }
        }
    }

    // MARK: - permissions and status

    func requestHealthAccess() async {
        guard HealthService.isAvailable else {
            healthStatus = .unavailable
            return
        }
        do {
            try await health.requestAuthorization(includeReproductive: settings.includeReproductive)
            settings.healthAuthRequested = true
            startObserver()
            log("health access requested for \(health.readTypes(includeReproductive: settings.includeReproductive).count) types", .health)
            await enableBackgroundDelivery()
        } catch {
            fail("health access failed: \(error.localizedDescription)")
        }
        await refreshStatuses()
    }

    private func enableBackgroundDelivery() async {
        guard HealthService.isAvailable else { return }
        do {
            try await health.enableSleepDelivery()
        } catch {
            log("wake on new sleep failed: \(error.localizedDescription)", .health)
        }
        do {
            try await health.enableBackgroundDelivery()
            settings.backgroundDeliveryEnabled = true
            log("wake on new workouts and sleep enabled", .health)
        } catch {
            settings.backgroundDeliveryEnabled = false
            fail("wake on new workouts failed: \(error.localizedDescription)")
        }
    }

    func requestNotifications() async {
        let granted = await Notifier.requestAuthorization()
        settings.notificationsRequested = true
        log("notifications \(granted ? "allowed" : "denied")", .ui)
        await refreshStatuses()
    }

    func refreshStatuses() async {
        if !HealthService.isAvailable {
            healthStatus = .unavailable
        } else {
            healthStatus = settings.healthAuthRequested ? .requested : .notRequested
        }
        notificationStatus = await Notifier.authorizationStatus()
        if PlanInstaller.isSupported {
            workoutKitStatus = await PlanInstaller.currentAuthorizationDescription()
        } else {
            workoutKitStatus = "unsupported (no paired Watch?)"
        }
    }

    // MARK: - sync

    @discardableResult
    func runSync(trigger: Trigger) async -> Bool {
        let tag = trigger.tag
        // A wake that comes in while a sync runs waits for it and then runs itself, inside the caller's own background
        // time. Answering "done" at once let iOS suspend the app with the work unfinished.
        if isSyncing {
            if syncQueued {
                while isSyncing || syncQueued { try? await Task.sleep(for: .milliseconds(200)) }
                return syncError == nil
            }
            syncQueued = true
            log("sync already running, this one runs right after", tag)
            while isSyncing { try? await Task.sleep(for: .milliseconds(200)) }
            syncQueued = false
        }
        isSyncing = true
        defer { isSyncing = false }
        // Ask iOS for the time to finish when the app leaves the screen mid-sync.
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask(withName: "sync") {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        let started = Date()
        if trigger == .bgtask { settings.lastBGTaskRun = started }
        guard let folder else {
            log("sync skipped: no folder chosen", tag)
            return false
        }
        log("sync start (\(trigger.label))", tag)
        syncStep = "reading new workouts"
        let watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled, let self else { return }
            self.log("sync still running after 60 s, at: \(self.syncStep)", tag)
        }
        defer { watchdog.cancel() }
        var newCount = 0
        var skipped = 0   // workouts Apple gave no answer for: the anchor stays, so the next sync tries them again
        var freshest: WorkoutDoc?   // the newest workout of this run that ended within two days: the one worth announcing
        var freshCount = 0
        var exportedEfforts: [String: Int] = [:]
        do {
            let anchor = settings.workoutAnchor.flatMap(HealthService.unarchive)
            if anchor == nil && settings.anchorStart == nil {
                settings.anchorStart = Calendar.current.date(byAdding: .day, value: -settings.backfillDays, to: started)
            }
            let delta = try await health.newWorkouts(anchor: anchor, since: settings.anchorStart)
            if delta.deleted > 0 { log("\(delta.deleted) workout(s) deleted in Health. The app keeps the files", tag) }
            log("\(delta.added.count) workout(s) new since last check", tag)

            rescanPlans()
            await autoPutOnWatchIfOn()
            let lookup = PlanInstaller.installed(from: plans)
            let exporter = WorkoutExporter(health: health, healthaccessVersion: HealthAccessJSON.appVersion)
            let existing = try folder.list("workouts")

            for workout in delta.added.sorted(by: { $0.startDate < $1.startDate }) {
                let uuid8 = String(workout.uuid.uuidString.prefix(8))
                if existing.contains(where: { $0.hasSuffix("_\(uuid8).json") }) { continue } // never overwrite: ratings live there
                syncStep = "workout \(uuid8)"
                let built: WorkoutExporter.Built
                do {
                    built = try await exporter.build(for: workout, plans: lookup)
                    try await health.probe()   // locked while reading: stop before a half-empty session file is kept for good
                } catch let timeout as Deadline.TimedOut {
                    skipped += 1
                    log("workout \(uuid8) skipped for now: \(timeout.localizedDescription). The next sync tries it again.", tag)
                    continue
                }
                let (name, doc) = try Self.writeWorkout(built, folder: folder)
                newCount += 1
                if started.timeIntervalSince(workout.endDate) < 48 * 3600 {
                    freshCount += 1
                    freshest = doc   // sorted by start, so the last one is the newest
                }
                if let effort = doc.effort { exportedEfforts[doc.id] = effort }
                log("wrote \(name)\(doc.effort.map { ", Apple effort \($0)" } ?? "")\(built.route == nil ? "" : " + route")", tag)
                if !built.slowSteps.isEmpty {
                    log("\(name) has no \(built.slowSteps.joined(separator: ", ")): Apple gave no answer within \(Int(WorkoutExporter.stepLimit)) s", tag)
                }
                if started.timeIntervalSince(workout.endDate) < WorkoutExporter.recoveryWindow {
                    var pending = settings.recoveryPending
                    pending[doc.id] = workout.endDate
                    settings.recoveryPending = pending
                }
            }
            // The folder was changed while this ran: those files went into the old one. Keep nothing of this run, so
            // the sync that follows starts clean in the new folder.
            guard self.folder?.root.path == folder.root.path else {
                log("folder changed during the sync, so the app starts again in the new one", tag)
                return false
            }
            if skipped == 0 { settings.workoutAnchor = HealthService.archive(delta.anchor) }
            for (id, effort) in exportedEfforts { rememberAppleEffort(effort, for: id) }

            syncStep = "late heart rate"
            await patchLateHeartRate(exporter: exporter, folder: folder, tag: tag)
            syncStep = "late samples"
            await patchLateSamples(exporter: exporter, folder: folder, tag: tag)
            syncStep = "late splits"
            await patchLateSplits(exporter: exporter, folder: folder, tag: tag)
            syncStep = "Apple effort"
            await recheckAppleEffort(folder: folder, tag: tag)

            // The catalog first when it is due, so the day files only query types that have data.
            syncStep = "catalog"
            if settings.lastCatalogAt.map({ started.timeIntervalSince($0) > 24 * 3600 }) ?? true {
                await writeCatalog(folder: folder, tag: tag)
            }
            // Today and yesterday on every run; the days since the last run (or the first run's window) go on the queue.
            let today = DayRanges.number(of: started)
            queueDaysSinceLastSync(today: today)
            let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: started) ?? started
            syncStep = "vitals"
            let vitalsWritten = await VitalsExporter(health: health).export(days: [yesterday, started], folder: folder) { [weak self] message in
                await self?.log(message, .vitals)
            }
            var daysWritten = 0
            var daysFailed = false
            let exporter2 = dayExporter(folder: folder)
            for day in [yesterday, started] {
                syncStep = "day \(HealthAccessJSON.dayString(day))"
                do {
                    if try await exporter2.exportDay(day, folder: folder) == .written { daysWritten += 1 }
                } catch {
                    daysFailed = true
                    log("day \(HealthAccessJSON.dayString(day)) failed: \(error.localizedDescription)", .vitals)
                }
            }
            guard self.folder?.root.path == folder.root.path else {
                log("folder changed during the sync, so the app starts again in the new one", tag)
                return false
            }
            // A day that failed is queued again by the next run, because the mark stays where it was.
            if !daysFailed { settings.lastDaySync = today }
            if UIApplication.shared.applicationState == .background, !settings.pendingDays.isEmpty {
                // Woken while closed: a few seconds of the queue now, the rest when the app is opened.
                daysWritten += await drainDays(.pending, folder: folder, deadline: Date().addingTimeInterval(5), insideSync: true) { true }
            }
            syncStep = "profile and ECG"
            if (try? await ProfileExporter.export(health: health, folder: folder, medications: settings.medicationsRequested)) == true { log("profile.json written", tag) }
            let ecg = await ECGExporter(health: health).export(folder: folder, includeVoltage: settings.includeECGVoltage) { [weak self] message in
                await self?.log(message, .error)
            }
            if ecg.written > 0 { log("ecg: \(ecg.written) file(s), \(ecg.voltages) voltage file(s)", tag) }

            rebuildIndex(folder, tag: tag)
            rescanClients()

            settings.exportedTotal += newCount
            if let doc = freshest {
                settings.lastSyncedWorkout = SyncedWorkout(id: doc.id, activity: doc.activity, source: doc.source, start: doc.start, end: doc.end,
                                                           distanceM: doc.distanceM, durationS: doc.durationS, writtenAt: Date(),
                                                           trigger: trigger.rawValue, count: freshCount)
            }
            let ms = Int(started.distance(to: Date()) * 1000)
            settings.lastSync = Date()
            settings.deferredSync = false
            syncError = nil
            settings.lastSyncSummary = "\(newCount) new workout\(newCount == 1 ? "" : "s"), \(daysWritten) day file\(daysWritten == 1 ? "" : "s"), \(vitalsWritten) vitals · \(trigger.label) · \(ms) ms"
            log("sync done: \(settings.lastSyncSummary)", tag)
            Telemetry.shared.capture(.exportCompleted(workoutCount: newCount, durationMs: ms, trigger: trigger.rawValue))
            rescanPlans()
            writeBriefing()
            BackgroundRefresh.schedule()
            kickBacklog()
            await cloudAfterSync()
            return true
        } catch {
            let ns = error as NSError
            if ns.domain == HKError.errorDomain && ns.code == HKError.Code.errorDatabaseInaccessible.rawValue {
                settings.deferredSync = true
                log("Health is locked. The app writes the files when you unlock the phone", tag)
                return false
            }
            syncError = error.localizedDescription
            fail("sync failed (\(trigger.label)): \(error.localizedDescription) [\(ns.domain) \(ns.code)]")
            Telemetry.shared.capture(.exportFailed(domain: ns.domain, code: ns.code))
            return false
        }
    }

    /// Writes a built session (and its route file) into `workouts/`. Callers check first that the file is not there:
    /// a session file is never overwritten, because ratings live in it.
    static func writeWorkout(_ built: WorkoutExporter.Built, folder: FolderStore) throws -> (name: String, doc: WorkoutDoc) {
        var doc = built.doc
        let name = WorkoutExporter.fileName(for: doc)
        if let route = built.route {
            let routeFile = "workouts/\(WorkoutExporter.routeFileName(for: name))"
            var out = try JSONSerialization.data(withJSONObject: route, options: [.withoutEscapingSlashes])
            out.append(0x0A)
            try folder.write(out, to: routeFile)
            doc.routeFile = routeFile
        }
        try folder.write(try HealthAccessJSON.encode(doc), to: "workouts/\(name)")
        return (name, doc)
    }

    func dayExporter(folder: FolderStore) -> DayExporter {
        DayExporter(health: health, typesWithData: CatalogBuilder.typesWithData(folder: folder), includeReproductive: settings.includeReproductive)
    }

    /// catalog.json: every type the SDK knows, with 90-day counts. Once a day, or on request.
    private func writeCatalog(folder: FolderStore, tag: LogTag) async {
        let started = Date()
        let catalog = await CatalogBuilder(health: health).build(includeReproductive: settings.includeReproductive, medications: settings.medicationsRequested, appVersion: HealthAccessJSON.appVersion)
        // A locked Health answers every count with an error, which the catalog records as "no data"; day files written
        // from such a catalog would lose those values. Keep the previous catalog instead.
        guard (try? await health.probe()) != nil else {
            log("catalog skipped: Health locked while it was counted", tag)
            return
        }
        do {
            try folder.write(try JSONBuilder.data(catalog), to: CatalogBuilder.file)
            settings.lastCatalogAt = Date()
            let ms = Int(started.distance(to: Date()) * 1000)
            log("catalog: \(CatalogBuilder.countWithData(catalog)) types with data of \((catalog["types"] as? JSONObject)?.count ?? 0) · \(ms) ms", tag)
        } catch {
            log("catalog failed: \(error.localizedDescription)", .error)
        }
    }

    /// Workouts written within 2½ minutes of their end miss the recovery samples; fill them in once they exist.
    private func patchLateHeartRate(exporter: WorkoutExporter, folder: FolderStore, tag: LogTag) async {
        var pending = settings.recoveryPending
        guard !pending.isEmpty else { return }
        let now = Date()
        let due = pending.filter { now.timeIntervalSince($0.value) >= WorkoutExporter.recoveryWindow }
        guard !due.isEmpty else { return }
        do {
            let workouts = try await health.workouts(ids: Set(due.keys.compactMap(UUID.init(uuidString:))))
            let names = try folder.list("workouts")
            for workout in workouts {
                let id = workout.uuid.uuidString
                let uuid8 = String(id.prefix(8))
                guard let name = names.first(where: { $0.hasSuffix("_\(uuid8).json") && !$0.hasSuffix(".route.json") }) else {
                    pending[id] = nil
                    continue
                }
                let late = try await exporter.lateHeartRate(for: workout)
                try RatingStore.saveLateHeartRate(recovery: late.recovery, maxHr: late.maxHr, file: "workouts/\(name)", folder: folder)
                log("patched recovery HR into \(name)", tag)
                pending[id] = nil
            }
            for (id, end) in pending where now.timeIntervalSince(end) > 24 * 3600 { pending[id] = nil }
            settings.recoveryPending = pending
        } catch {
            log("recovery HR patch failed: \(error.localizedDescription)", .error)
        }
    }

    /// The Watch sometimes passes its samples to the phone long after the workout itself (a flat battery, out of range).
    /// A workout of the last 3 days that has an average heart rate but no heart-rate series is read again on every sync;
    /// once Health has the samples, the file gets them. Same window as the effort re-check below.
    private func patchLateSamples(exporter: WorkoutExporter, folder: FolderStore, tag: LogTag) async {
        guard let entries = index?.workouts else { return }
        let cutoff = Date().addingTimeInterval(-3 * 86_400)
        let missing = entries.filter { entry in
            guard entry.start > cutoff, let data = try? folder.read(entry.file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return object["avg_hr"] is NSNumber && ((object["hr_series"] as? [Any])?.isEmpty ?? true)
        }
        guard !missing.isEmpty else { return }
        do {
            let workouts = try await health.workouts(ids: Set(missing.compactMap { UUID(uuidString: $0.id) }))
            for workout in workouts {
                guard let entry = missing.first(where: { $0.id == workout.uuid.uuidString }) else { continue }
                let late = try await exporter.lateSamples(for: workout)
                guard !late.hr.isEmpty else { continue }
                try RatingStore.saveLateSamples(late, file: entry.file, folder: folder)
                log("heart rate arrived late for \(fileName(entry.file)): \(late.hr.count) samples added", tag)
            }
        } catch {
            log("late heart-rate check failed: \(error.localizedDescription)", .error)
        }
    }

    /// Runs, walks and hikes of the last 3 days written without splits: the Watch's distance samples came late, or the
    /// file is from before 1.0.5. Checked again on every sync until the samples are there.
    private func patchLateSplits(exporter: WorkoutExporter, folder: FolderStore, tag: LogTag) async {
        guard let entries = index?.workouts else { return }
        let cutoff = Date().addingTimeInterval(-3 * 86_400)
        let missing = entries.filter { entry in
            guard entry.start > cutoff, WorkoutExporter.hasSplits(entry.activity), (entry.distanceM ?? 0) > 0,
                  let data = try? folder.read(entry.file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return !(object["splits"] is [String: Any])
        }
        guard !missing.isEmpty else { return }
        do {
            let workouts = try await health.workouts(ids: Set(missing.compactMap { UUID(uuidString: $0.id) }))
            for workout in workouts {
                guard let entry = missing.first(where: { $0.id == workout.uuid.uuidString }),
                      let splits = try await exporter.lateSplits(for: workout) else { continue }
                try RatingStore.saveSplits(splits, file: entry.file, folder: folder)
                log("splits added to \(fileName(entry.file)): \(splits.items.count) \(splits.unit)", tag)
            }
        } catch {
            log("late splits check failed: \(error.localizedDescription)", .error)
        }
    }

    /// The athlete rates on the Watch, often minutes after the session ends and after the observer already woke us.
    /// Re-read Apple's Effort samples for the sessions of the last 3 days and patch the files when they changed.
    /// Keeps the last Apple rating per workout for the days ratings are re-checked (at most a few dozen entries).
    private func rememberAppleEffort(_ effort: Int, for id: String) {
        var seen = settings.appleEffortSeen
        guard seen[id] != effort else { return }
        if seen.count > 200 { seen.removeAll() }
        seen[id] = effort
        settings.appleEffortSeen = seen
    }

    private func recheckAppleEffort(folder: FolderStore, tag: LogTag) async {
        guard #available(iOS 18.0, *), let entries = index?.workouts else { return }
        let cutoff = Date().addingTimeInterval(-3 * 86_400)
        let recent = entries.filter { $0.start > cutoff }
        guard !recent.isEmpty else { return }
        do {
            let workouts = try await health.workouts(ids: Set(recent.compactMap { UUID(uuidString: $0.id) }))
            for workout in workouts {
                guard let entry = recent.first(where: { $0.id == workout.uuid.uuidString }) else { continue }
                let scores = try await health.effortScores(for: workout)
                guard scores.effort != nil || scores.estimated != nil else { continue }
                let seen = settings.appleEffortSeen[entry.id]
                let changed = try RatingStore.applyAppleEffort(effort: scores.effort, estimated: scores.estimated, lastApple: seen,
                                                               file: entry.file, folder: folder)
                if let effort = scores.effort { rememberAppleEffort(effort, for: entry.id) }
                if changed {
                    log("Apple effort \(scores.effort.map(String.init) ?? "estimate") for \(fileName(entry.file))", tag)
                }
            }
        } catch {
            log("effort check failed: \(error.localizedDescription)", .error)
        }
    }

    func requestResync() {
        let days = settings.backfillDays
        confirmation = Confirmation(
            title: "Write the last \(days) days again",
            detail: "The app reads every workout since then from Health once more. It keeps files that already exist, so ratings survive.",
            confirmTitle: "Write again") { [weak self] in
                guard let self else { return }
                self.settings.resetAnchor()
                self.log("check anchor reset, so the app reads the last \(days) days again and keeps existing files", .sync)
                await self.runSync(trigger: .manual)
                self.results["resync"] = ActionResult(kind: self.syncError == nil ? .done : .failed,
                                                      text: self.syncError.map { "Could not write files: \($0)" } ?? "Done. \(self.settings.lastSyncSummary).", at: Date())
            }
    }

    func requestDaysBackfill(days: Int = 30) {
        confirmation = Confirmation(
            title: "Write the last \(days) days",
            detail: "One day file per day in days/ (and the vitals file of the last release). Days without values get no file. Days that already match stay as they are.",
            confirmTitle: "Write days") { [weak self] in
                guard let self, let folder = self.folder else { return }
                let today = Date()
                let dates = (0..<days).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: today) }
                let vitals = await VitalsExporter(health: self.health).export(days: dates, folder: folder) { [weak self] message in
                    await self?.log(message, .vitals)
                }
                let written = await self.dayExporter(folder: folder).export(days: dates, folder: folder) { [weak self] message in
                    await self?.log(message, .vitals)
                }
                self.log("days: \(written) day file(s) and \(vitals) vitals file(s) written for the last \(days) days", .vitals)
                self.reloadIndex()
                self.writeBriefing()
                self.results["days"] = ActionResult(kind: .done, text: "\(written) day file\(written == 1 ? "" : "s") written. \(Format.clock(Date())).", at: Date())
            }
    }

    func requestCatalog() {
        confirmation = Confirmation(
            title: "Write the catalog again",
            detail: "The app counts the last 90 days of every Health type this build knows (\(HealthTypes.all.count) plus the special ones) and writes catalog.json. This takes a moment.",
            confirmTitle: "Write catalog") { [weak self] in
                guard let self, let folder = self.folder else { return }
                await self.writeCatalog(folder: folder, tag: .sync)
                let count = CatalogBuilder.typesWithData(folder: folder)?.count ?? 0
                self.results["catalog"] = ActionResult(kind: .done, text: "catalog.json written: \(count) types with data. \(Format.clock(Date())).", at: Date())
            }
    }

    // MARK: - index, days, briefing

    func reloadIndex() {
        guard let folder else {
            index = nil
            dayFiles = 0
            return
        }
        do {
            index = try IndexBuilder.load(folder: folder)
        } catch {
            fail("index.json unreadable: \(error.localizedDescription)")
        }
        dayFiles = Self.countDayFiles(folder)
        Task.detached(priority: .utility) { [folder] in
            guard let scan = try? IndexBuilder.scan(folder: folder) else { return }
            await MainActor.run {
                let model = AppModel.shared
                model.effortSources = scan.effortSources
                model.indexScan = scan
            }
        }
    }

    private static func countDayFiles(_ folder: FolderStore) -> Int {
        let days = (try? folder.list("days").count) ?? 0
        return days > 0 ? days : ((try? folder.list("vitals").count) ?? 0)
    }

    func rebuildIndex(_ folder: FolderStore, tag: LogTag = .sync) {
        do {
            let rebuilt = try IndexBuilder.rebuild(folder: folder)
            index = rebuilt.doc
            indexScan = rebuilt.scan
            effortSources = rebuilt.scan.effortSources
            dayFiles = Self.countDayFiles(folder)
            if !rebuilt.scan.skipped.isEmpty { log("index: \(rebuilt.scan.skipped.count) unreadable file(s) skipped", tag) }
            if !rebuilt.scan.dropped.isEmpty {
                log("index: \(rebuilt.scan.entries.count) sessions listed, \(rebuilt.scan.dropped.count) duplicate(s) hidden by the dedupe rule (files stay)", tag)
            }
        } catch {
            fail("index rebuild failed: \(error.localizedDescription)")
        }
    }

    /// briefing.md: after every sync and after every plan status change.
    func writeBriefing() {
        guard let folder else { return }
        do {
            try Briefing.write(folder: folder, entries: index?.workouts ?? [], effortSources: effortSources, plans: plans)
        } catch {
            log("briefing failed: \(error.localizedDescription)", .briefing)
        }
    }

    func loadWorkout(_ entry: IndexEntry) -> WorkoutDoc? {
        guard let folder else { return nil }
        do {
            guard let data = try folder.read(entry.file) else { throw HealthAccessError("file is missing") }
            return try HealthAccessJSON.decode(WorkoutDoc.self, from: data)
        } catch {
            fail("cannot read \(entry.file): \(error.localizedDescription)")
            return nil
        }
    }

    /// The newest day files as text, newest first (a folder can hold years of them; the screen shows the last 120);
    /// the vitals files of the last release when there are no day files yet.
    func loadDays(limit: Int = 120) -> [DaySummary] {
        guard let folder else { return [] }
        if let names = try? folder.list("days"), !names.isEmpty {
            return names.sorted(by: >).prefix(limit).compactMap { name -> DaySummary? in
                guard let data = try? folder.read("days/\(name)"), let object = try? JSONBuilder.object(data) else { return nil }
                return Self.summary(of: object, date: String(name.dropLast(".json".count)))
            }
        }
        return Briefing.loadVitals(folder: folder, days: 3650).reversed().map { v in
            var parts: [String] = []
            if let s = v.steps { parts.append("\(s) steps") }
            if let r = v.restingHr { parts.append("resting \(r) bpm") }
            if let h = v.hrvSdnnMs { parts.append(String(format: "HRV %.0f ms", h)) }
            if let s = v.sleepS { parts.append("sleep \(Format.hours(s))") }
            if let m = v.bodyMassKg { parts.append(String(format: "%.1f kg", m)) }
            return DaySummary(id: v.date, line: parts.isEmpty ? "no values" : parts.joined(separator: " · "), groups: ["vitals"])
        }
    }

    private static func summary(of object: JSONObject, date: String) -> DaySummary {
        let known = ["activity", "heart", "respiratory", "sleep", "body", "blood", "mobility", "hearing", "nutrition", "mind",
                     "symptoms", "cycle", "medications", "hygiene", "uv", "wheelchair", "audiogram", "vision"]
        let groups = known.filter { object[$0] != nil }
        var parts: [String] = []
        if let activity = object["activity"] as? JSONObject, let steps = activity["steps"] as? NSNumber { parts.append("\(steps.intValue) steps") }
        if let heart = object["heart"] as? JSONObject {
            if let r = heart["resting_hr"] as? NSNumber { parts.append("resting \(r.intValue) bpm") }
            if let h = heart["hrv_sdnn_ms"] as? NSNumber { parts.append(String(format: "HRV %.0f ms", h.doubleValue)) }
        }
        if let sleep = object["sleep"] as? JSONObject, let s = sleep["asleep_s"] as? NSNumber { parts.append("sleep \(Format.hours(s.intValue))") }
        if let body = object["body"] as? JSONObject, let m = body["mass_kg"] as? NSNumber { parts.append(String(format: "%.1f kg", m.doubleValue)) }
        var line = parts.joined(separator: " · ")
        if !groups.isEmpty { line += (line.isEmpty ? "" : " · ") + "groups: " + groups.joined(separator: ", ") }
        return DaySummary(id: date, line: line.isEmpty ? "no values" : line, groups: groups)
    }

    func shareSession(_ entry: IndexEntry) {
        guard let folder else { return }
        do {
            shareItems = ShareItems(items: [try folder.temporaryCopy(of: entry.file)])
        } catch {
            fail("cannot share \(entry.file): \(error.localizedDescription)")
        }
    }

    // MARK: - plans

    /// Plans come from `plans/` inside the chosen folder. Checked on launch, on return to the front, after each sync and
    /// on every wake; a plan that appears while the app is not in front gets a notification, once.
    func rescanPlans() {
        guard let folder else { plans = []; return }
        do {
            var items = try PlanInstaller.scan(folder: folder)
            if Self.notePlanProblems(items, folder: folder) { items = try PlanInstaller.scan(folder: folder) }
            var announced = settings.announcedPlanIDs
            let inFront = UIApplication.shared.applicationState == .active
            for item in items where !announced.contains(item.id) {
                announced.insert(item.id)
                switch item.state {
                case .pending:
                    log("plan found: \(item.name)", .plan)
                    if !inFront && !settings.autoPutOnWatch { Task { await Notifier.postPlanPrompt(planID: item.id, name: item.name) } }
                case .invalid:
                    log("plan \(item.id) is invalid: \(item.parseError ?? "unknown error")", .plan)
                default:
                    break
                }
            }
            if announced != settings.announcedPlanIDs { settings.announcedPlanIDs = announced }
            plans = items
            lastPlanCheck = Date()
        } catch {
            fail("plan scan failed: \(error.localizedDescription)")
        }
    }

    nonisolated static let invalidPlanPrefix = "not a valid plan: "

    /// A plan the app cannot read gets a status file saying so, with the reason: an AI that writes plans into a
    /// cloud drive has no other way to learn why nothing happened. Once the file is a valid plan again the note
    /// goes. Returns whether anything changed.
    nonisolated static func notePlanProblems(_ items: [PlanItem], folder: FolderStore) -> Bool {
        var changed = false
        for item in items {
            if item.doc == nil, item.status == nil, let reason = item.parseError {
                let status = PlanStatus(planId: item.id, state: "failed", at: Date(), error: invalidPlanPrefix + reason)
                if (try? PlanInstaller.writeStatus(status, for: item, folder: folder)) != nil { changed = true }
            } else if item.doc != nil, let status = item.status, status.state == "failed", status.error?.hasPrefix(invalidPlanPrefix) == true {
                if (try? folder.remove(item.statusFile)) != nil { changed = true }
            }
        }
        return changed
    }

    /// The MCP's handshake files: who connected, from where, when. Read on launch, on return to the front, after syncs.
    func rescanClients() {
        guard let folder else { clients = []; return }
        let before = clients.map(\.id)
        clients = ClientStore.scan(folder: folder)
        for client in clients where !before.contains(client.id) { log("AI client seen: \(client.name)", .ui) }
        if waitingForClient, connectedClient != nil { waitingForClient = false }
        announceClients()
    }

    /// `ai_connected` once per handshake id, only while usage statistics run. An id joins the announced set only when
    /// the event was sent, so switching statistics on later still counts a client that connected before.
    private func announceClients() {
        guard Telemetry.shared.isRunning else { return }
        var announced = settings.announcedClientIDs
        let fresh = clients.filter { $0.isConnected() && !announced.contains($0.id) }
        guard !fresh.isEmpty else { return }
        for client in fresh {
            Telemetry.shared.capture(.aiConnected(client: .init(clientName: client.name)))
            announced.insert(client.id)
        }
        settings.announcedClientIDs = announced
    }

    /// When a plan goes onto the Watch: the plan's own `scheduled_for` while it is still ahead, else the next morning.
    struct PlanTiming {
        enum Source { case plan, noTime, passed }
        let date: Date
        let source: Source

        /// "For Wed 28 Oct 10:00, the time in the plan."
        var sentence: String {
            switch source {
            case .plan: return "For \(Format.dayTime(date)), the time in the plan."
            case .noTime: return "For \(Format.dayTime(date)), the next morning, because the plan has no time."
            case .passed: return "For \(Format.dayTime(date)), the next morning, because the plan's time has passed."
            }
        }
    }

    func planTiming(for doc: PlanDoc) -> PlanTiming {
        let now = Date()
        if let at = doc.scheduledFor, at > now.addingTimeInterval(60) { return PlanTiming(date: at, source: .plan) }
        let calendar = Calendar.current
        let tomorrow = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: now) ?? now)
        let morning = calendar.date(bySettingHour: settings.putOnWatchHour, minute: settings.putOnWatchMinute, second: 0, of: tomorrow) ?? tomorrow
        return PlanTiming(date: morning, source: doc.scheduledFor == nil ? .noTime : .passed)
    }

    func requestPutOnWatch(_ item: PlanItem) {
        guard let doc = item.doc else { return }
        let timing = planTiming(for: doc)
        confirmation = Confirmation(
            title: "Put \(doc.name) on your Watch for \(Format.dayTime(timing.date))",
            detail: "This schedules the workout in the Watch's Workout app, under Scheduled, and writes plans/\(item.id).status.json. \(timing.source == .plan ? "The time comes from the plan." : "The plan has no time ahead, so it goes to the next morning.")",
            confirmTitle: "Put on Watch") { [weak self] in
                await self?.putOnWatch(item, at: timing.date, fresh: true)
            }
    }

    /// Plans tab "Check now": read plans/ again, put new plans on the Watch when automatic is on, say what changed.
    func checkPlansNow() async {
        let before = Set(plans.map(\.id))
        await runCloud(.plansOnly, deadline: Date().addingTimeInterval(20))
        rescanPlans()
        await autoPutOnWatchIfOn()
        await refreshWatchSchedule()
        let new = plans.filter { !before.contains($0.id) }.count
        let waiting = plans.filter { $0.state == .pending }.count
        var text = "Checked \(Format.clock(Date())). "
        text += new == 0 ? "No new plans." : "\(new) new plan\(new == 1 ? "" : "s")."
        if waiting > 0 && !settings.autoPutOnWatch { text += " \(waiting) waiting for Put on Watch." }
        results["plansCheck"] = ActionResult(kind: .done, text: text, at: Date())
        log("plans checked: \(new) new", .plan)
    }

    /// Plans tab switch. On needs a confirmation (and WorkoutKit permission); off takes effect at once.
    func requestAutoPutOnWatch(_ on: Bool) {
        guard on else {
            settings.autoPutOnWatch = false
            results["auto"] = ActionResult(kind: .done, text: "Off. New plans wait for your tap.", at: Date())
            log("automatic Put on Watch off", .plan)
            return
        }
        confirmation = Confirmation(
            title: "Put new plans on your Watch automatically",
            detail: "Every new plan your AI writes goes into the Watch's Workout app for the time in the plan. If the plan has no time, it goes there for the next morning at \(settings.putOnWatchHour):00. This happens the next time Health Access runs or iOS wakes it, usually within a few hours. You get a notification for each plan. Remove from Watch takes a plan off again. This includes plans that are already waiting.",
            confirmTitle: "Turn on") { [weak self] in
                guard let self else { return }
                let auth = await PlanInstaller.authorize()
                guard auth.authorized else {
                    self.results["auto"] = ActionResult(kind: .failed, text: "Not turned on: WorkoutKit permission is \(auth.description).", at: Date())
                    return
                }
                self.settings.autoPutOnWatch = true
                self.autoOfferKey = nil
                self.log("automatic Put on Watch on", .plan)
                self.results["auto"] = ActionResult(kind: .done, text: "On since \(Format.clock(Date())). New plans go onto your Watch by themselves.", at: Date())
                await self.autoPutOnWatchIfOn()
            }
    }

    /// Automatic mode: every pending plan goes onto the Watch at its time. Runs on launch, on return to the front and in
    /// every sync (observer wakes and background refresh included). Failed plans are left for a tap.
    func autoPutOnWatchIfOn() async {
        guard settings.autoPutOnWatch, !autoRunning, folder != nil else { return }
        autoRunning = true
        defer { autoRunning = false }
        let inFront = UIApplication.shared.applicationState == .active
        for item in plans where item.state == .pending {
            guard let doc = item.doc else { continue }
            let timing = planTiming(for: doc)
            let key = "plan:\(item.id)"
            if await scheduleDirect(item, at: timing.date) != nil {
                log("plan \(doc.name) put on the Watch automatically", .plan)
                Telemetry.shared.capture(.planPutOnWatch(method: "auto"))
                settings.plansOnWatch += 1
                if inFront {
                    results[key] = ActionResult(kind: .done, text: "On your Watch for \(Format.dayTime(timing.date)), automatically.", at: Date())
                } else {
                    await Notifier.postPlanScheduled(planID: item.id, name: doc.name, at: timing.date)
                }
            } else if !inFront {
                await Notifier.postPlanFailed(planID: item.id, name: doc.name, error: lastError ?? "WorkoutKit refused it.")
            } else {
                results[key] = ActionResult(kind: .failed, text: lastError ?? "Could not put \(doc.name) on your Watch.", at: Date())
            }
        }
    }

    /// Takes a scheduled plan off the Watch and marks its status cancelled. The plan file stays; Put on Watch brings it back.
    func requestRemoveFromWatch(_ item: PlanItem) {
        guard let doc = item.doc, let status = item.status else { return }
        let when = status.scheduledFor.map { " for \(Format.dayTime($0))" } ?? ""
        confirmation = Confirmation(
            title: "Remove \(doc.name) from your Watch",
            detail: "This takes the workout\(when) out of the Watch's Workout app and marks plans/\(item.id).status.json as cancelled. The plan file stays. Put on Watch puts it back.",
            confirmTitle: "Remove") { [weak self] in
                guard let self, let folder = self.folder else { return }
                let key = "plan:\(item.id)"
                var removed = false
                if let id = status.workoutkitId { removed = await PlanInstaller.removeScheduled(id: id) }
                let cancelled = PlanStatus(planId: doc.id, state: "cancelled", at: Date(), error: nil, method: status.method,
                                           workoutkitId: status.workoutkitId, scheduledFor: status.scheduledFor)
                do {
                    try PlanInstaller.writeStatus(cancelled, for: item, folder: folder)
                    self.log("plan \(doc.name) removed from the Watch\(removed ? "" : " (it was no longer scheduled there)")", .plan)
                    self.results[key] = ActionResult(kind: .done, text: removed ? "Removed from your Watch." : "Marked cancelled. It was no longer scheduled on the Watch.", at: Date())
                } catch {
                    self.fail("status write failed: \(error.localizedDescription)")
                    self.results[key] = ActionResult(kind: .failed, text: error.localizedDescription, at: Date())
                }
                self.rescanPlans()
                await self.refreshWatchSchedule()
                self.writeBriefing()
            }
    }

    /// Put on Watch again: the plan's own time while it is still ahead, otherwise the next full minute after two
    /// minutes from now, so the workout is on the Watch today.
    func againDate(for doc: PlanDoc, now: Date = Date()) -> Date {
        if let at = doc.scheduledFor, at > now.addingTimeInterval(60) { return at }
        let soon = now.addingTimeInterval(120).timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (soon / 60).rounded(.up) * 60)
    }

    /// The latest plan's quick way back: takes it off Apple's schedule and puts it on again, so the Watch gets it
    /// anew. For a plan that never arrived on the Watch, or one that left it.
    func requestPutAgain(_ item: PlanItem) {
        guard let doc = item.doc else { return }
        let date = againDate(for: doc)
        let tidy = settings.tidyWatch ? " Older plans leave the Watch. Plans ahead and the last one stay." : ""
        confirmation = Confirmation(
            title: "Put \(doc.name) on your Watch\(item.state == .scheduled ? " again" : ""), for \(Format.dayTime(date))",
            detail: "\(item.state == .scheduled ? "This takes the workout off the Watch's schedule and puts it back, so the Watch gets it fresh." : "This schedules the workout in the Watch's Workout app.") It writes plans/\(item.id).status.json.\(tidy)",
            confirmTitle: "Put on Watch") { [weak self] in
                await self?.putOnWatch(item, at: date, fresh: true)
            }
    }

    /// The plan as Apple's own workout file, in the share sheet: AirDrop it, save it to Files, or open it on an iPhone
    /// for Add to Watch. The file gets its own WorkoutKit id, so it never replaces the scheduled one; a workout run from
    /// it still joins the plan by its steps.
    func shareWorkoutFile(_ item: PlanItem) async {
        guard let doc = item.doc else { return }
        do {
            let built = try PlanInstaller.build(doc, paceMetric: settings.paceAlertMetric)
            let url = try await PlanInstaller.workoutFile(WorkoutPlan(built.plan.workout, id: UUID()), name: doc.name)
            log("plan \(doc.name) shared as a workout file", .plan)
            shareItems = ShareItems(items: [url])
        } catch {
            results["plan:\(item.id)"] = ActionResult(kind: .failed, text: "Could not make the workout file: \(error.localizedDescription)", at: Date())
        }
    }

    /// Reads Apple's schedule for the Import tab.
    func refreshWatchSchedule() async {
        guard PlanInstaller.isSupported else { watchSchedule = nil; return }
        watchSchedule = await PlanInstaller.scheduledEntries()
    }

    /// After a plan went onto the Watch: older plans leave it (see `PlanInstaller.tidySelection`), and their status
    /// files say cancelled, so your AI and the Import tab know. Off with the Tidy switch.
    private func tidyWatch(keeping id: UUID) async {
        guard settings.tidyWatch, let folder else { return }
        let gone = await PlanInstaller.tidy(keep: [id])
        guard !gone.isEmpty else { return }
        var names: [String] = []
        for item in plans {
            guard let doc = item.doc, let status = item.status, status.state == "scheduled",
                  let wk = status.workoutkitId.flatMap(UUID.init(uuidString:)), gone.contains(wk) else { continue }
            let cancelled = PlanStatus(planId: doc.id, state: "cancelled", at: Date(), error: nil, method: status.method,
                                       workoutkitId: status.workoutkitId, scheduledFor: status.scheduledFor)
            do {
                try PlanInstaller.writeStatus(cancelled, for: item, folder: folder)
                names.append(doc.name)
            } catch {
                fail("status write failed: \(error.localizedDescription)")
            }
        }
        let others = gone.count - names.count
        log("tidy: \(gone.count) older plan\(gone.count == 1 ? "" : "s") left the Watch\(names.isEmpty ? "" : " (\(names.joined(separator: ", ")))")\(others > 0 ? ", \(others) without a plan file" : "")", .plan)
    }

    private func putOnWatch(_ item: PlanItem, at date: Date, fresh: Bool = false) async {
        guard let doc = item.doc else { return }
        let key = "plan:\(item.id)"
        Telemetry.shared.capture(.planPutOnWatch(method: "schedule"))
        guard let plan = await scheduleDirect(item, at: date, fresh: fresh) else {
            results[key] = ActionResult(kind: .failed, text: lastError ?? "Could not put \(doc.name) on your Watch.", at: Date())
            return
        }
        results[key] = ActionResult(kind: .done, text: "On your Watch for \(Format.dayTime(date)). Workout app → Scheduled.", at: Date())
        if !settings.autoPutOnWatch && !settings.autoOffered {
            settings.autoOffered = true
            autoOfferKey = key
        }
        settings.plansOnWatch += 1
        offerUndo(key: key) { [weak self] in
            guard let self else { return }
            self.settings.plansOnWatch -= 1
            await PlanInstaller.remove(plan, at: date)
            await self.undoStatus(item, key: key)
        }
        askForRatingSoon()
    }

    /// Hands over to iOS's own rating prompt when `RatingPrompt` says so and nothing else is on the screen by then.
    private func askForRatingSoon() {
        guard RatingPrompt.due(plansOnWatch: settings.plansOnWatch, askedAt: settings.ratingAskedAt) else { return }
        Task { [weak self] in
            try? await Task.sleep(for: RatingPrompt.delay)
            guard let self, UIApplication.shared.applicationState == .active,
                  self.undo == nil, self.confirmation == nil, self.shareItems == nil, !self.showPreview,
                  RatingPrompt.due(plansOnWatch: self.settings.plansOnWatch, askedAt: self.settings.ratingAskedAt) else { return }
            self.settings.ratingAskedAt = Date()
            self.ratingRequests += 1
            self.log("asked iOS for its rating prompt", .ui)
        }
    }

    /// Builds the WorkoutKit plan and schedules it on the Watch at `date`. Writes the status file either way. `fresh`
    /// takes a plan the scheduler already holds off first (Put on Watch again). Then the tidy runs.
    private func scheduleDirect(_ item: PlanItem, at date: Date, fresh: Bool = false) async -> WorkoutPlan? {
        guard let folder, let doc = item.doc else { return nil }
        var built: PlanInstaller.Built?
        do {
            let b = try PlanInstaller.build(doc, paceMetric: settings.paceAlertMetric)
            built = b
            for warning in b.warnings { log("plan \(doc.name): \(warning)", .plan) }
            if let message = await PlanInstaller.schedule(b.plan, at: date, fresh: fresh) { throw HealthAccessError(message) }
            let status = PlanStatus(planId: doc.id, state: "scheduled", at: Date(), error: nil, method: "schedule",
                                    workoutkitId: b.plan.id.uuidString, scheduledFor: date)
            try PlanInstaller.writeStatus(status, for: item, folder: folder)
            Notifier.clearPlanPrompt(planID: item.id)
            log("plan \(doc.name) on the Watch for \(Format.dayTime(date))\(fresh ? ", again" : "")", .plan)
            Telemetry.shared.capture(.planScheduled)
            rescanPlans()
            await tidyWatch(keeping: b.plan.id)
            rescanPlans()
            await refreshWatchSchedule()
            writeBriefing()
            return b.plan
        } catch {
            let status = PlanStatus(planId: doc.id, state: "failed", at: Date(), error: error.localizedDescription, method: "schedule",
                                    workoutkitId: built?.plan.id.uuidString, scheduledFor: date)
            try? PlanInstaller.writeStatus(status, for: item, folder: folder)
            fail("plan \(doc.name) failed: \(error.localizedDescription)")
            rescanPlans()
            return nil
        }
    }

    /// Apple's preview sheet. It does not report back, so the status is written as "added via preview, unconfirmed".
    func requestPreview(_ item: PlanItem) {
        guard let doc = item.doc else { return }
        confirmation = Confirmation(
            title: "Open Apple's preview of \(doc.name)",
            detail: "Add to Watch there puts the workout in the Workout app without a date. Apple does not report back. So when the preview closes, Health Access writes plans/\(item.id).status.json as added through preview, not confirmed.",
            confirmTitle: "Open preview") { [weak self] in
                guard let self else { return }
                Telemetry.shared.capture(.planPutOnWatch(method: "preview"))
                if await self.preparePreview(item) {
                    self.followUp = { [weak self] in self?.showPreview = true }
                } else {
                    self.results["plan:\(item.id)"] = ActionResult(kind: .failed, text: self.lastError ?? "Could not build the preview.", at: Date())
                }
            }
    }

    private func preparePreview(_ item: PlanItem) async -> Bool {
        guard let folder, let doc = item.doc else { return false }
        do {
            guard PlanInstaller.isSupported else { throw HealthAccessError("WorkoutKit does not work on this iPhone. Check that a Watch is paired.") }
            let auth = await PlanInstaller.authorize()
            guard auth.authorized else { throw HealthAccessError("WorkoutKit permission is \(auth.description)") }
            let built = try PlanInstaller.build(doc, paceMetric: settings.paceAlertMetric)
            for warning in built.warnings { log("plan \(doc.name): \(warning)", .plan) }
            previewing = PreviewSession(item: item, plan: built.plan)
            log("plan \(doc.name) preview opened", .plan)
            return true
        } catch {
            let status = PlanStatus(planId: doc.id, state: "failed", at: Date(), error: error.localizedDescription, method: "preview",
                                    workoutkitId: nil, scheduledFor: doc.scheduledFor)
            try? PlanInstaller.writeStatus(status, for: item, folder: folder)
            fail("plan \(doc.name) failed: \(error.localizedDescription)")
            rescanPlans()
            return false
        }
    }

    /// Apple's preview sheet closed: write `method: preview`, state `scheduled`, say it is unconfirmed, offer Undo.
    func previewClosed() async {
        guard let session = previewing else { return }
        previewing = nil
        guard let folder, let doc = session.item.doc else { return }
        let key = "plan:\(session.item.id)"
        let status = PlanStatus(planId: doc.id, state: "scheduled", at: Date(), error: nil, method: "preview",
                                workoutkitId: session.plan.id.uuidString, scheduledFor: doc.scheduledFor)
        do {
            try PlanInstaller.writeStatus(status, for: session.item, folder: folder)
            Notifier.clearPlanPrompt(planID: session.item.id)
            log("plan \(doc.name) added via preview (unconfirmed)", .plan)
            Telemetry.shared.capture(.planScheduled)
            results[key] = ActionResult(kind: .done, text: "Added through Apple's preview, not confirmed. Check the Workout app on your Watch.", at: Date())
            offerUndo(key: key) { [weak self] in await self?.undoStatus(session.item, key: key) }
        } catch {
            fail("status write failed: \(error.localizedDescription)")
            results[key] = ActionResult(kind: .failed, text: error.localizedDescription, at: Date())
        }
        rescanPlans()
        writeBriefing()
    }

    /// Undo of a status the app itself wrote seconds ago: the file goes away, the row comes back.
    private func undoStatus(_ item: PlanItem, key: String) async {
        guard let folder else { return }
        do {
            try folder.remove(item.statusFile)
            log("undo: status for \(item.name) removed", .plan)
        } catch {
            fail("undo failed: \(error.localizedDescription)")
        }
        results[key] = nil
        rescanPlans()
        writeBriefing()
    }

    // MARK: - your AI

    /// One message for any AI: the setup for those that can run the server, the summary for those that cannot.
    func requestSetupCopy(key: String = "setup") {
        let summary = folder.flatMap {
            Briefing.summary(folder: $0, entries: index?.workouts ?? [], effortSources: effortSources, plans: plans)
        }
        let message = SetupMessage.text(for: folder, summary: summary, drives: cloud.connected.map { ($0.name, cloud.place($0)) })
        let carries = summary == nil
            ? "There is no health data in it yet. After the first sync, it also carries your summary, for ChatGPT and phone AIs."
            : "ChatGPT and phone AIs cannot do that, so it also carries your summary for them. The summary has the last four weeks, recent workouts, vitals and the next planned workout."
        confirmation = Confirmation(
            title: "Copy the message for your AI",
            detail: "One message for any AI. Claude or Cursor on your computer set up the connection from it (\(SetupMessage.command)) and read your folder from then on. \(carries) Copy puts it on the clipboard and then opens the share sheet.",
            confirmTitle: "Copy") { [weak self] in
                guard let self else { return }
                UIPasteboard.general.string = message
                self.results[key] = ActionResult(kind: .done, text: "Message copied. Paste it to your AI: on your computer, or ChatGPT on your phone.", at: Date())
                self.waitingForClient = true
                Telemetry.shared.capture(.setupMessageCopied)
                self.log("message for the AI copied (\(summary == nil ? "no summary yet" : "with summary"))", .ui)
                self.followUp = { [weak self] in self?.shareItems = ShareItems(items: [message]) }
            }
    }

    // MARK: - support card

    /// The App Store's own sheet is the confirmation here; the row then shows what happened.
    func buySupport(_ product: Product, purchase: PurchaseAction) async {
        log("support: \(product.id) tapped", .ui)
        do {
            switch try await support.complete(try await purchase(product)) {
            case .cardRemoved:
                results["support"] = ActionResult(kind: .done, text: "Thank you. This card is gone from the next launch.", at: Date())
                log("support: card removed", .ui)
            case .coffee:
                results["support"] = ActionResult(kind: .done, text: "Thank you for the coffee.", at: Date())
                log("support: coffee", .ui)
            case .pending:
                results["support"] = ActionResult(kind: .done, text: "Waiting for approval. The App Store finishes it on its own.", at: Date())
                log("support: pending approval", .ui)
            case .cancelled:
                log("support: cancelled", .ui)
            }
        } catch {
            results["support"] = ActionResult(kind: .failed, text: error.localizedDescription, at: Date())
            fail("support purchase failed: \(error.localizedDescription)")
        }
    }

    func restoreSupport() async {
        log("support: restore", .ui)
        let removed = await support.restore()
        results["restore"] = ActionResult(kind: .done,
                                          text: removed ? "Restored. The support card stays removed." : "Nothing to restore on this Apple Account.",
                                          at: Date())
    }

    // MARK: - settings

    func requestUsageStatistics(_ on: Bool) {
        guard on else {
            setTelemetry(false)
            return
        }
        let host = Telemetry.shared.hostName ?? "PostHog"
        confirmation = Confirmation(
            title: "Send usage statistics",
            detail: Self.usageStatisticsText(host: host),
            confirmTitle: "Send") { [weak self] in
                self?.setTelemetry(true)
            }
    }

    static func usageStatisticsText(host: String, start: String = "The app") -> String {
        "\(start) tells \(host) which features you use and whether they worked. It uses a random install id, not your name. It never sends a health value, a file name or a folder path."
    }

    /// The last setup screen. It says the same as the confirmation in Settings, so its button needs no second one.
    func answerUsageStatistics(_ on: Bool) {
        guard on else {
            log("usage statistics: no, asked at the end of the setup", .usage)
            return
        }
        setTelemetry(true)
    }

    private func setTelemetry(_ on: Bool) {
        settings.telemetryEnabled = on
        if on {
            Telemetry.shared.start(installID: settings.installID)
            log("usage statistics switched on", .usage)
            announceClients()
        } else {
            Telemetry.shared.stop()
            log("usage statistics switched off", .usage)
        }
    }

    /// The cycle group and the reproductive types. Switching it on asks Health for the added types.
    func setIncludeReproductive(_ on: Bool) {
        settings.includeReproductive = on
        settings.lastCatalogAt = nil
        lifetimeRanges = nil
        log("reproductive health data \(on ? "included" : "left out")", .health)
        if on, settings.healthAuthRequested {
            Task { await requestHealthAccess() }
        }
    }

    /// Apple asks for medications on a sheet of its own, one switch per medication, and shows it again on every request.
    func requestMedications() {
        confirmation = Confirmation(
            title: "Choose medications",
            detail: "Apple's list of the medications in Health opens. Health Access writes the names and doses of the ones you switch on into your folder, back to your oldest day file. It writes nothing about the others.",
            confirmTitle: "Open the list") { [weak self] in
                self?.followUp = { [weak self] in Task { await self?.askForMedications() } }
            }
    }

    private func askForMedications() async {
        guard #available(iOS 26.0, *) else { return }
        do {
            try await health.requestMedications()
            let chosen = try await health.medications().count
            settings.medicationsRequested = true
            lifetimeRanges = nil
            log("medications: \(chosen) shared by Health", .health)
            guard let folder else { return }
            await writeCatalog(folder: folder, tag: .health)
            _ = try? await ProfileExporter.export(health: health, folder: folder, medications: true)
            if queueDayRewrite(maxDays: nil) != nil { kickBacklog() }
            await runSync(trigger: .manual)
            results["medications"] = ActionResult(kind: .done, text: chosen == 0
                ? "No medication chosen. Tap again to change that."
                : "\(chosen) medication\(chosen == 1 ? "" : "s") chosen. The doses go into your day files.", at: Date())
        } catch {
            fail("medications failed: \(error.localizedDescription)")
            results["medications"] = ActionResult(kind: .failed, text: error.localizedDescription, at: Date())
        }
    }

    func setIncludeECGVoltage(_ on: Bool) {
        settings.includeECGVoltage = on
        log("ECG voltage \(on ? "included" : "left out")", .health)
    }

    func clearLog() async {
        await DiskLog.shared.clear()
        logLines = []
    }

    // MARK: - confirmations and undo

    /// Runs after the confirmation sheet is gone: the share sheet after a copy, the preview after its confirmation.
    func confirmationDismissed() {
        let next = followUp
        followUp = nil
        next?()
    }

    func offerUndo(key: String, _ perform: @escaping @MainActor () async -> Void) {
        undoTimer?.cancel()
        undo = UndoToken(key: key, until: Date().addingTimeInterval(10), perform: perform)
        undoTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.undo = nil
        }
    }

    func performUndo() async {
        guard let token = undo else { return }
        undoTimer?.cancel()
        undo = nil
        await token.perform()
        log("undo: \(token.key)", .ui)
    }

    // MARK: - log

    func log(_ text: String, _ tag: LogTag) {
        let line = "\(Format.logStamp(Date())) [\(tag.rawValue)] \(text)"
        Task { logLines = await DiskLog.shared.append(line) }
    }

    func fail(_ text: String) {
        lastError = text
        log(text, .error)
    }

    private func fileName(_ path: String) -> String { (path as NSString).lastPathComponent }
}
