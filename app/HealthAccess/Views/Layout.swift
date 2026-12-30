import SwiftUI

/// The pieces every tab is built from, so the three tabs look and read the same: the header, the blue status tile,
/// section titles, the folder row. Headings are IBM Plex Sans Condensed, everything you read is the system font.

/// Top of every tab, always in the same place: a small brand bar, the one big title, one line on what the tab does.
/// The title is the only large element; the brand stays small so the two never compete.
struct TabHeader: View {
    let title: String
    let line: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrandBar()
                .padding(.bottom, 14)
            // One line at 32 pt; on a narrow phone one line at 27 pt; with very large text it wraps. Never cut off.
            ViewThatFits(in: .horizontal) {
                titleText(32).lineLimit(1)
                titleText(27).lineLimit(1)
                titleText(32).fixedSize(horizontal: false, vertical: true)
            }
            Text(line)
                .font(.subheadline)
                .foregroundStyle(Color.quiet)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .textCase(nil)
        .padding(.top, 4)
        .padding(.bottom, 20)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 0))
    }
}

extension TabHeader {
    fileprivate func titleText(_ size: CGFloat) -> some View {
        Text(title)
            .font(.brand(size, relativeTo: .largeTitle))
            .foregroundStyle(Color.primary)
    }
}

/// The brand, small: the mark on its tile and "Health Access MCP" in Plex, one line, about body size.
struct BrandBar: View {
    var body: some View {
        HStack(spacing: 8) {
            MarkTile(size: 24)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("Health Access")
                    .font(.brand(17, bold: false, relativeTo: .body))
                    .foregroundStyle(Color.primary)
                Text("MCP")
                    .font(.brand(11, bold: false, relativeTo: .caption))
                    .tracking(0.8)
                    .foregroundStyle(Color.access)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Health Access MCP")
    }
}

/// A section heading in the brand face.
struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.brand(18, bold: false, relativeTo: .headline))
            .foregroundStyle(Color.primary)
            .textCase(nil)
    }
}

/// The state a status tile shows. Each has its own symbol, so you can read the tile without reading it.
enum TileState {
    case done, working, waiting, failed, arrived, needs

    /// Orange ground only when something is wrong and needs you. Waiting plans are good news, so they stay blue.
    var isWarm: Bool { self == .needs }
}

/// The status tile at the top of Export and Plans: one symbol, one sentence, one detail line, and a button only when
/// there is something to do. Done shows a green check and no button.
struct StatusTile: View {
    let state: TileState
    let title: String
    let detail: String
    var buttonTitle: String? = nil
    var action: () -> Void = {}

    var body: some View {
        AdaptiveRow(alignment: .top, spacing: 14) {
            symbol
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.brand(22, relativeTo: .title3))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(state.isWarm ? 1 : 0.85))
                    .fixedSize(horizontal: false, vertical: true)
                if let buttonTitle {
                    Button(buttonTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(state.isWarm ? Color.signalTile : Color.markBlue)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(.white))
                        .buttonStyle(.plain)
                        .padding(.top, 6)
                }
            }
            Spacer(minLength: 0).hiddenWithLargeText()
        }
        .padding(.vertical, 8)
        .listRowBackground(state.isWarm ? Color.signalTile : Color.markBlue)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var symbol: some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.green)
                .font(.system(size: 30))
        case .working:
            MarkView(animating: true, color: .white)
        case .waiting:
            Image(systemName: "lock.circle.fill").accessibilityHidden(true)
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.markBlue, .white)
                .font(.system(size: 30))
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.markBlue, .white)
                .font(.system(size: 30))
        case .arrived:
            Image(systemName: "arrow.down.circle.fill").accessibilityHidden(true)
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.markBlue, .white)
                .font(.system(size: 30))
        case .needs:
            Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.signalTile, .white)
                .font(.system(size: 30))
        }
    }
}

/// Export, after a workout: what was recorded, and that it is in the folder now. Takes the place of "Up to date" for a
/// day, so it is plain that the workout was both recorded and written.
struct SyncedTile: View {
    let info: SyncedWorkout
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveRow(alignment: .top, spacing: 14) {
                Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.green)
                    .font(.system(size: 30))
                    .symbolEffect(.bounce, value: info.writtenAt)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.brand(22, relativeTo: .title3))
                        .foregroundStyle(.white)
                    Text(facts)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 10) {
                step(symbol: "applewatch", title: "Recorded", line: recordedLine)
                step(symbol: "folder.fill", title: "Written to your folder", line: writtenLine)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.14)))
            Button("See the workout", action: open)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.markBlue)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(.white))
                .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
        .listRowBackground(Color.markBlue)
    }

    private func step(symbol: String, title: String, line: String) -> some View {
        AdaptiveRow(alignment: .top, spacing: 10) {
            Image(systemName: symbol).accessibilityHidden(true)
                .font(.subheadline)
                .foregroundStyle(.white)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Image(systemName: "checkmark").accessibilityHidden(true).font(.caption.weight(.bold)).foregroundStyle(Color.green)
                }
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var name: String { ActivityMapping.title(info.activity) }

    private var title: String {
        info.count > 1 ? "\(info.count) workouts synced" : "\(name) synced"
    }

    /// "1,200 m · 34:46", led by the name when the title counts several.
    private var facts: String {
        var parts: [String] = []
        if let d = info.distanceM, d > 0 { parts.append(Format.distance(d)) }
        parts.append(Format.duration(info.durationS))
        let line = parts.joined(separator: " · ")
        return info.count > 1 ? "Newest: \(name), \(line)" : line
    }

    /// "Today 11:06 to 11:41 · Apple Watch"
    private var recordedLine: String {
        "\(Format.relativeDay(info.start)) \(Format.clock(info.start)) to \(Format.clock(info.end)) · \(oneLine(info.source, max: 40))"
    }

    /// "Just now, automatically"
    private var writtenLine: String {
        let how: String
        switch info.trigger {
        case "manual": how = "when you synced"
        case "foreground": how = "when you opened the app"
        default: how = "automatically"
        }
        let when = Format.ago(info.writtenAt)
        return "\(when.prefix(1).uppercased())\(when.dropFirst()), \(how)"
    }
}

/// The folder both tabs use: its name, where it lives, whether it is connected. Tap opens it in Files.
struct FolderRow: View {
    @Environment(AppModel.self) private var model
    var subfolder: String? = nil
    let pickFolder: () -> Void

    var body: some View {
        if let folder = model.folder, !model.folderStale {
            Button { model.openInFiles(subfolder: subfolder) } label: {
                AdaptiveRow(spacing: 12) {
                    Image(systemName: "folder.fill").accessibilityHidden(true).foregroundStyle(Color.access).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(subfolder.map { "\(folder.displayName) / \($0)" } ?? folder.displayName)
                            .foregroundStyle(Color.primary)
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill").accessibilityHidden(true).foregroundStyle(.green)
                            Text("Connected\(folder.provider.map { " · \($0.name)" } ?? "")")
                        }
                        .font(.footnote).foregroundStyle(Color.quiet)
                    }
                    Spacer().hiddenWithLargeText()
                    Image(systemName: "arrow.up.forward.app").accessibilityHidden(true).foregroundStyle(Color.quiet).hiddenWithLargeText()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            Button(action: pickFolder) {
                AdaptiveRow(spacing: 12) {
                    Image(systemName: "folder.badge.plus").accessibilityHidden(true).foregroundStyle(Color.signal).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.folderStale ? "Folder moved" : "No folder yet").foregroundStyle(Color.primary)
                        Text("A folder, or a cloud drive.").font(.footnote).foregroundStyle(Color.quiet)
                    }
                    Spacer().hiddenWithLargeText()
                    Text("Pick").foregroundStyle(Color.access)
                }
            }
        }
        if let result = model.results["folder"] { ResultLine(result: result, undoKey: "folder") }
    }
}

/// A row with a title, one explanatory line and a leading symbol: the shape every info row uses.
struct InfoRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let line: String

    var body: some View {
        AdaptiveRow(spacing: 12) {
            Image(systemName: symbol).accessibilityHidden(true).foregroundStyle(tint).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(line).font(.footnote).foregroundStyle(Color.quiet)
            }
        }
    }
}
