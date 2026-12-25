import SwiftUI
import WidgetKit

/// Two widgets, empty until the app has saved its plants.
@main
struct SproutWidgets: WidgetBundle {
    var body: some Widget { NextWidget(); WeekWidget() }
}

struct Entry: TimelineEntry { var date: Date; var plants: [Plant] }

struct Provider: TimelineProvider {
    private var entry: Entry { Entry(date: .now, plants: Shared.hasPlants ? Plant.all : []) }
    func placeholder(in context: Context) -> Entry { Entry(date: .now, plants: Plant.all) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(entry) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) { completion(Timeline(entries: [entry], policy: .never)) }
}

struct NextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Next", provider: Provider()) { entry in
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.date, format: .dateTime.weekday(.wide).day().month()).font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                if let plant = entry.plants.first {
                    Image(systemName: plant.symbol).font(.title).foregroundStyle(plant.color)
                    Text(plant.name).font(.title2.bold())
                    Text("Water it now").foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Today")
        .supportedFamilies([.systemSmall])
    }
}

struct WeekWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Week", provider: Provider()) { entry in
            VStack(alignment: .leading, spacing: 10) {
                Text("Your week").font(.headline)
                HStack(spacing: 16) {
                    ForEach(entry.plants.prefix(3)) { Bars(values: $0.watered, color: $0.color) }
                }
            }
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Your week")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}
