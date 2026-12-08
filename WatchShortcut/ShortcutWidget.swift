import SwiftUI
import WidgetKit

struct InterpreterShortcutEntry: TimelineEntry {
    let date: Date
}

struct InterpreterShortcutProvider: TimelineProvider {
    func placeholder(in context: Context) -> InterpreterShortcutEntry { .init(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (InterpreterShortcutEntry) -> Void) {
        completion(.init(date: .now))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<InterpreterShortcutEntry>) -> Void) {
        completion(Timeline(entries: [.init(date: .now)], policy: .never))
    }
}

struct InterpreterShortcutView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Label("中越同传", systemImage: "waveform")
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 3) {
                    Label("中越同传", systemImage: "waveform")
                        .font(.headline.weight(.semibold))
                        .widgetAccentable()
                    Text("中文 ↔ Tiếng Việt")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .accessibilityElement(children: .combine)
                .accessibilityHint("打开中越同传")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            default:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "waveform")
                        .font(.system(size: 20, weight: .semibold))
                        .widgetAccentable()
                }
                .accessibilityLabel("打开中越同传")
            }
        }
        .containerBackground(.clear, for: .widget)
    }
}

@main
struct InterpreterShortcutWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.zhvi.watch-shortcut", provider: InterpreterShortcutProvider()) { _ in
            InterpreterShortcutView()
        }
        .configurationDisplayName(Text("中越同传"))
        .description(Text("从表盘或智能叠放打开中越同传。"))
        .supportedFamilies([.accessoryCircular, .accessoryInline, .accessoryRectangular])
    }
}
