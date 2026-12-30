import SwiftUI

/// The prompts of one group as a list: title and one sentence each. Tapping one opens it on its own page.
struct PromptsView: View {
    let group: Prompt.Group

    var body: some View {
        List {
            Section {
                ForEach(Prompts.in(group)) { prompt in
                    NavigationLink(value: HomeRoute.prompt(prompt)) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(prompt.title)
                            Text(prompt.about).font(.footnote).foregroundStyle(Color.quiet)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } footer: {
                Text(group == .export
                     ? "Each prompt makes your AI ask first. Then the AI reads what your Watch recorded and explains it. Suggestions only. What you share with an AI, and what it tells you, is between you and that AI."
                     : "Each prompt makes your AI ask first, also when you will train. Then the AI writes workout plans, and they show up in the Import tab. This works for any sport the Watch can run. Suggestions only.")
                    .foregroundStyle(Color.quiet)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(group == .export ? "Export prompts" : "Import prompts")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One prompt, verbatim from docs/prompts.md, with Copy.
struct PromptDetailView: View {
    let prompt: Prompt
    @State private var copiedAt: Date?

    var body: some View {
        List {
            Section {
                Text(prompt.about).font(.subheadline).foregroundStyle(Color.quiet)
            }
            Section {
                Text(prompt.body)
                    .font(.footnote)
                    .textSelection(.enabled)
            } footer: {
                Text(prompt.args == "none" ? "MCP prompt \(prompt.id)" : "MCP prompt \(prompt.id) · args: \(prompt.args)")
                    .font(.caption.monospaced())
                    .foregroundStyle(Color.quiet)
            }
            Section {
                Button {
                    UIPasteboard.general.string = prompt.body
                    copiedAt = Date()
                } label: {
                    Label(copiedAt.map { "Copied \(Format.clock($0)). Paste it to your AI." } ?? "Copy",
                          systemImage: copiedAt == nil ? "doc.on.doc" : "checkmark")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(prompt.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
