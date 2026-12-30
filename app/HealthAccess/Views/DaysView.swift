import SwiftUI

/// One row per day file, as text.
struct DaysView: View {
    @Environment(AppModel.self) private var model
    @State private var days: [AppModel.DaySummary] = []
    @State private var loaded = false

    var body: some View {
        List {
            if !loaded {
                Section { ProgressView() }
            } else if days.isEmpty {
                Section {
                    Text("No day files yet. The app writes them with every sync, for every day Health has values. Settings → Older data imports the years before.")
                        .foregroundStyle(Color.quiet)
                }
            } else {
                Section {
                    ForEach(days) { day in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title(day.id))
                            Text(day.line).font(.footnote).foregroundStyle(Color.quiet).monospacedDigit()
                        }
                    }
                } footer: {
                    Text((model.dayFiles > days.count ? "The newest \(days.count) of \(model.dayFiles.formatted()) day files. " : "") + "One file per day in days/. Each file has a group per kind of data that has values. The groups: activity, heart, respiratory, sleep, body, blood, mobility, hearing, nutrition, mind, symptoms, cycle, medications, hygiene, uv, wheelchair, audiogram, vision.")
                        .foregroundStyle(Color.quiet)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Days")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            days = model.loadDays()
            loaded = true
        }
    }

    private func title(_ date: String) -> String {
        HealthAccessJSON.date(date + "T12:00:00Z").map(Format.date) ?? date
    }
}
