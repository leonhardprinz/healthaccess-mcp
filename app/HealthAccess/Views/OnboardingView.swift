import SwiftUI

/// One sentence of why and one button per screen: what it is → pick a folder → allow Health and notifications → connect
/// your AI → share usage statistics or not. The last one is left out of a build that cannot send any.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var page = 0
    @State private var showPicker = false
    @State private var showChoice = false
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        // Scrolls only when the text is taller than the screen (the largest accessibility sizes).
        GeometryReader { geo in
            ScrollView {
                content
                    .padding(.horizontal, 24)
                    .padding(.bottom, 34)
                    .frame(minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(.systemBackground))
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.requestFolder(url, key: "folder") }
        }
        .folderChoice(isPresented: $showChoice) { showPicker = true }
    }

    private var pages: Int { model.usageStatisticsAvailable ? 5 : 4 }

    /// The brand, the progress and the title keep their place on every step. The buttons stay at the bottom.
    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrandBar()
                .padding(.top, 12)
                .padding(.bottom, 18)
            HStack(spacing: 6) {
                ForEach(0..<pages, id: \.self) { i in
                    Capsule().fill(i <= page ? Color.access : Color(.separator)).frame(height: 3)
                }
            }
            .padding(.bottom, 22)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(page + 1) of \(pages)")
            Group {
                switch page {
                case 0: intro
                case 1: folder
                case 2: health
                case 3: connect
                default: statistics
                }
            }
            .animation(.easeInOut(duration: 0.2), value: page)
            // VoiceOver reads the new title. Without this it stays on the button that is gone.
            .onChange(of: page) { titleFocused = true }
        }
    }

    /// Title and text at the top, the picture in the space that is left, the buttons at the bottom.
    private func screen<Buttons: View>(_ title: String, _ text: String, small: String? = nil, @ViewBuilder buttons: () -> Buttons) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.brand(30, relativeTo: .title)).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            Text(text).font(.body).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            if let small {
                Text(small).font(.subheadline).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            SetupPicture(watch: watchState, folder: folderState, ai: aiState)
            Spacer(minLength: 16)
            VStack(alignment: .leading, spacing: 10) { buttons() }
        }
    }

    private var folderState: SetupPicture.State { page == 0 || page == 1 ? .now : model.folder == nil ? .later : .done }
    private var watchState: SetupPicture.State { page == 0 || page == 2 ? .now : page < 2 ? .later : .done }
    private var aiState: SetupPicture.State { page == 0 || page == 3 ? .now : page < 3 || model.results["setup-onboarding"] == nil ? .later : .done }

    private var intro: some View {
        screen("Apple won't let your AI read your Watch. This does.",
               "Health Access writes your workouts and daily health data as plain files into a folder you pick. Your AI reads the folder on your computer.") {
            primary("Continue") { page = 1 }
        }
    }

    private var folder: some View {
        screen("Pick a folder",
               "iCloud Drive is the simple choice, because it reaches a Mac or PC on its own. A network drive works too. Pick a folder that reaches the computer where your AI runs.",
               small: FolderPickerCopy.onboarding(button: model.folder == nil ? "Pick folder" : "Pick a different folder")) {
            if let result = model.results["folder"] ?? model.storedFolderResult {
                ResultLine(result: result, undoKey: "folder").padding(.bottom, 4)
            }
            if model.folder == nil {
                primary("Pick folder") { showChoice = true }
                secondary("Keep it on this iPhone") { model.requestAppFolder() }
            } else {
                primary("Continue") { page = 2 }
                secondary("Pick a different folder") { showChoice = true }
            }
        }
    }

    private var health: some View {
        screen("Allow Health access",
               "The app only reads. You choose the types. Notifications have one purpose: they tell you when your AI wrote a plan.") {
            if !model.settings.healthAuthRequested {
                primary("Allow Health access") { Task { await model.requestHealthAccess() } }
            } else if !model.settings.notificationsRequested {
                Label("Health access requested", systemImage: "checkmark.circle.fill").font(.subheadline).foregroundStyle(Color.quiet)
                primary("Allow notifications") { Task { await model.requestNotifications() } }
            } else {
                Label("Health access requested", systemImage: "checkmark.circle.fill").font(.subheadline).foregroundStyle(Color.quiet)
                Label(model.notificationStatus == .denied ? "Notifications off" : "Notifications allowed",
                      systemImage: model.notificationStatus == .denied ? "bell.slash" : "checkmark.circle.fill")
                    .font(.subheadline).foregroundStyle(Color.quiet)
                primary("Continue") { page = 3 }
            }
        }
    }

    private var connect: some View {
        screen("Now connect your AI",
               "This app only writes the files. Copy the message and paste it to your AI. Claude or Cursor on your computer then connects to the folder. ChatGPT uses the summary in the message.",
               small: PlansText.whereFrom) {
            if let result = model.results["setup-onboarding"] {
                ResultLine(result: result, undoKey: "setup-onboarding").padding(.bottom, 4)
                primary(model.usageStatisticsAvailable ? "Continue" : "Done") { connected() }
            } else {
                primary("Copy the message") { model.requestSetupCopy(key: "setup-onboarding") }
                secondary("I'll do it later") { connected() }
            }
        }
    }

    /// "Don't share" is the main button: the private answer is the easy one, and it leaves the switch where it is, off.
    private var statistics: some View {
        screen("Share usage statistics?",
               "They show us where the app fails. \(AppModel.usageStatisticsText(host: model.usageStatisticsHost, start: "If you tap Share, the app")) You can change this in Settings.") {
            ButtonRow {
                Button { answer(false) } label: { Text("Don't share").frame(maxWidth: .infinity) }
                    .mainButton()
                Button { answer(true) } label: { Text("Share").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
    }

    private func connected() {
        if model.usageStatisticsAvailable { page = 4 } else { finish() }
    }

    private func answer(_ on: Bool) {
        model.answerUsageStatistics(on)
        finish()
    }

    private func finish() {
        model.settings.onboardingDone = true
        model.log("onboarding done", .ui)
        Task { await model.runSync(trigger: .manual) }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .mainButton()
            .controlSize(.large)
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.bordered)
            .controlSize(.large)
    }
}

/// The way of the data in three tiles: your Watch, your folder, your AI. Blue is this step, a check is done. Left out
/// at the accessibility text sizes and hidden from VoiceOver, because the title and the text say the same.
struct SetupPicture: View {
    enum State { case later, now, done }
    @Environment(\.dynamicTypeSize) private var size
    let watch: State
    let folder: State
    let ai: State

    var body: some View {
        if !size.isAccessibilitySize {
            HStack(alignment: .top, spacing: 0) {
                tile("applewatch", "Your Watch", watch)
                arrow
                tile("folder.fill", "Your folder", folder)
                arrow
                tile("sparkles", "Your AI", ai)
            }
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
        }
    }

    private var arrow: some View {
        Image(systemName: "arrow.right").font(.body.weight(.semibold)).foregroundStyle(Color.quiet)
            .frame(maxWidth: .infinity).frame(height: 76)
    }

    private func tile(_ symbol: String, _ name: String, _ state: State) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 32))
                .foregroundStyle(state == .later ? Color.quiet : .white)
                .frame(width: 76, height: 76)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(state == .later ? Color.ground : Color.markBlue))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(.separator)).opacity(state == .later ? 1 : 0))
                .overlay(alignment: .topTrailing) {
                    if state == .done {
                        Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.green).font(.title3)
                            .background(Circle().fill(Color(.systemBackground)).padding(-2))
                            .offset(x: 7, y: -7)
                    }
                }
            Text(name).font(.footnote).foregroundStyle(Color.quiet).fixedSize()
        }
    }
}
