import SwiftUI

/// A small app for montra to capture. `-screen today|plant|week` opens a screen; the reminder sheet takes a tap.
@main
struct SproutApp: App {
    @State private var path: [Route] = {
        switch UserDefaults.standard.string(forKey: "screen") {
        case "plant": [.plant(Plant.all[0])]
        case "week": [.week]
        default: []
        }
    }()

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                Today().navigationDestination(for: Route.self) { route in
                    switch route {
                    case .plant(let plant): PlantDetail(plant: plant)
                    case .week: Week()
                    }
                }
            }
            .tint(.green)
        }
    }
}

enum Route: Hashable { case plant(Plant), week }

struct Plant: Hashable, Identifiable {
    var id: String
    var name: LocalizedStringResource
    var symbol: String
    var hue: Double
    /// Hours of the day.
    var due: Int
    var watered: [Double]

    var color: Color { Color(hue: hue, saturation: 0.55, brightness: 0.72) }

    static let all = [
        Plant(id: "fern", name: "Fern", symbol: "leaf.fill", hue: 0.36, due: 9, watered: [0.4, 0.6, 0.5, 0.8, 0.3, 0.7, 0.6]),
        Plant(id: "monstera", name: "Monstera", symbol: "tree.fill", hue: 0.43, due: 13, watered: [0.7, 0.2, 0.9, 0.4, 0.6, 0.5, 0.8]),
        Plant(id: "cactus", name: "Cactus", symbol: "sun.max.fill", hue: 0.11, due: 17, watered: [0.1, 0, 0.2, 0, 0.1, 0, 0.2]),
        Plant(id: "orchid", name: "Orchid", symbol: "camera.macro", hue: 0.88, due: 19, watered: [0.3, 0.5, 0.4, 0.6, 0.5, 0.4, 0.6]),
    ]

    static func == (a: Plant, b: Plant) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Shows today's date, and what is due by the time it is.
struct Today: View {
    private let now = Date.now

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(now, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(.headline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("date")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 16) {
                    ForEach(Plant.all) { plant in
                        NavigationLink(value: Route.plant(plant)) { row(plant) }.buttonStyle(.plain).accessibilityIdentifier(plant.id)
                    }
                }
                NavigationLink(value: Route.week) {
                    Label("Your week", systemImage: "chart.bar.fill").font(.headline).frame(maxWidth: .infinity).padding(8)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Today")
    }

    private func row(_ plant: Plant) -> some View {
        let late = Calendar.current.component(.hour, from: now) >= plant.due
        return HStack(spacing: 16) {
            Image(systemName: plant.symbol).font(.title).foregroundStyle(.white)
                .frame(width: 64, height: 64).background(plant.color.gradient, in: .rect(cornerRadius: 18))
            VStack(alignment: .leading, spacing: 4) {
                Text(plant.name).font(.title3.bold())
                Text(late ? "Water it now" : "Later today").foregroundStyle(late ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
            Spacer()
            Image(systemName: late ? "drop.fill" : "drop").font(.title2).foregroundStyle(.blue)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 26))
    }
}

struct PlantDetail: View {
    var plant: Plant
    @State private var showsReminder = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: plant.symbol).font(.system(size: 110)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 260)
                    .background(plant.color.gradient, in: .rect(cornerRadius: 32))
                Bars(values: plant.watered, color: plant.color).frame(height: 180)
                Button { showsReminder = true } label: {
                    Label("Remind me", systemImage: "bell.fill").font(.headline).frame(maxWidth: .infinity).padding(8)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("remind")
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(Text(plant.name))
        .sheet(isPresented: $showsReminder) { Reminder(plant: plant) }
    }
}

struct Reminder: View {
    var plant: Plant

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "bell.badge.fill").font(.system(size: 64)).foregroundStyle(plant.color)
            Text("Every morning at 9").font(.title.bold()).multilineTextAlignment(.center)
            Text("We remind you until it has been watered.").foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(32)
        .presentationDetents([.medium])
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("reminder")
    }
}

struct Week: View {
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 16) {
                ForEach(Plant.all) { plant in
                    VStack(alignment: .leading, spacing: 12) {
                        Label { Text(plant.name) } icon: { Image(systemName: plant.symbol).foregroundStyle(plant.color) }.font(.headline)
                        Bars(values: plant.watered, color: plant.color).frame(height: 96)
                    }
                    .padding(18)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 26))
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Your week")
    }
}

struct Bars: View {
    var values: [Double]
    var color: Color

    var body: some View {
        GeometryReader { space in
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(values.indices, id: \.self) { index in
                    Capsule().fill(color.gradient).frame(height: max(space.size.height * values[index], 10))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}
