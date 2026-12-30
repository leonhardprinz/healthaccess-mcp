import SwiftUI

/// Checkmark + what happened, plus Undo while it is still possible. Lives inside the row the action came from.
struct ResultLine: View {
    @Environment(AppModel.self) private var model
    let result: AppModel.ActionResult
    let undoKey: String

    var body: some View {
        AdaptiveRow(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: result.kind == .done ? "checkmark.circle.fill" : "exclamationmark.circle").accessibilityHidden(true)
                .foregroundStyle(result.kind == .done ? Color.green : Color.quiet)
            Text(result.text).font(.subheadline)
            Spacer(minLength: 8).hiddenWithLargeText()
            if let undo = model.undo, undo.key == undoKey {
                Button("Undo") { Task { await model.performUndo() } }
                    .buttonStyle(.borderless)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A name and its value. The value has the readable grey; the system's own is too pale (3.3 to 1).
struct ValueRow: View {
    let title: String
    let value: String
    init(_ title: String, value: String) { self.title = title; self.value = value }
    var body: some View {
        LabeledContent(title) { Text(value).foregroundStyle(Color.quiet) }
    }
}

/// The dot that marks a new plan. Blue, because a new plan is good news; orange is for problems only.
struct NeedsDot: View {
    var body: some View {
        Circle().fill(Color.access).frame(width: 8, height: 8).accessibilityHidden(true)
    }
}

/// UIActivityViewController for the setup message and session files.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// One sentence, Confirm or Cancel, then progress until the action is done. Nothing happens without it.
struct ConfirmSheet: View {
    @Environment(AppModel.self) private var model
    let confirmation: AppModel.Confirmation
    @State private var busy = false
    @State private var problem: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(confirmation.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let problem {
                        Label { Text(problem) } icon: { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.signal) }
                            .font(.subheadline.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("confirmProblem")
                    }
                    Text(confirmation.detail).font(.subheadline).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            Button {
                busy = true
                problem = nil
                task = Task {
                    let trouble = await confirmation.attempt()
                    if Task.isCancelled { return }
                    busy = false
                    if let trouble { problem = trouble } else { model.confirmation = nil }
                }
            } label: {
                HStack(spacing: 8) {
                    if busy { ProgressView().tint(.white) }
                    Text(busy ? confirmation.busyTitle : problem == nil ? confirmation.confirmTitle : "Try again")
                }
                .frame(maxWidth: .infinity)
            }
            .mainButton()
            .controlSize(.large)
            .disabled(busy)
            Button {
                task?.cancel()
                model.confirmation = nil
            } label: {
                Text(problem == nil ? "Cancel" : "Change the details").frame(maxWidth: .infinity)
            }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(busy && !confirmation.canStop)
        }
        .padding(24)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(busy)
    }
}

/// Buttons side by side, the main one first. With large text they do not fit, so they go one below the other.
struct ButtonRow<Buttons: View>: View {
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons() }.lineLimit(1)
            VStack(alignment: .leading, spacing: 8) { buttons() }
        }
    }
}

/// A row that puts an icon or a value beside the text. At the accessibility text sizes the parts go one below the
/// other, because beside each other the text column gets so narrow that words break.
struct AdaptiveRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        if size.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) { content() }.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: alignment, spacing: spacing) { content() }
        }
    }
}

/// For arrows and chevrons at the end of a row: decoration that an accessibility text size has no room for.
private struct HiddenWithLargeText: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        if !size.isAccessibilitySize { content }
    }
}

extension View {
    func hiddenWithLargeText() -> some View { modifier(HiddenWithLargeText()) }
}

extension View {
    /// The one main button of a choice: the brand's blue, dark enough for white text in light and dark mode.
    func mainButton() -> some View { buttonStyle(.borderedProminent).tint(Color.accessFill) }
}
