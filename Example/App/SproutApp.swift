import AVFAudio
import SwiftUI
import WidgetKit

/// A small app for montra to capture. `-screen today|plant|week|shelf|order|care` opens a screen; the reminder sheet takes a tap, the shelf a
/// drag, the order one after a long press, and care an item of a menu.
/// So does `sprout://plant` in the running app.
/// `-demo YES` saves the plants the widgets show.
@main
struct SproutApp: App {
    @State private var path = Self.path(to: UserDefaults.standard.string(forKey: "screen"))

    private static func path(to screen: String?) -> [Route] {
        switch screen {
        case "plant": [.plant(Plant.all[0])]
        case "week": [.week]
        case "shelf": [.shelf]
        case "order": [.order]
        case "care": [.care]
        default: []
        }
    }

    init() {
        guard UserDefaults.standard.bool(forKey: "demo") else { return }
        Shared.hasPlants = true
        WidgetCenter.shared.reloadAllTimelines()
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                Today().navigationDestination(for: Route.self) { route in
                    switch route {
                    case .plant(let plant): PlantDetail(plant: plant)
                    case .week: Week()
                    case .shelf: Shelf()
                    case .order: Order()
                    case .care: Care()
                    }
                }
            }
            .tint(.green)
            .onOpenURL { url in
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { path = Self.path(to: url.host()) }
            }
        }
    }
}

enum Route: Hashable { case plant(Plant), week, shelf, order, care }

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
                Button { showsReminder = true; Chime.shared.play() } label: {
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

/// Two soft notes, for a recording to have a sound.
@MainActor final class Chime {
    static let shared = Chime()
    private let engine = AVAudioEngine(), player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!

    func play() {
        if !engine.isRunning {
            if player.engine == nil {
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: format)
            }
            guard (try? engine.start()) != nil else { return }
        }
        let count = 44_100
        guard let notes = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
        notes.frameLength = AVAudioFrameCount(count)
        for index in 0..<count {
            func note(_ pitch: Double, from start: Double) -> Double {
                let time = Double(index) / 44_100 - start
                return time < 0 ? 0 : sin(2 * .pi * pitch * time) * min(1, time * 200) * exp(-time * 5)
            }
            notes.floatChannelData![0][index] = Float(0.25 * (note(880, from: 0) + note(1318.5, from: 0.14)))
        }
        player.scheduleBuffer(notes)
        player.play()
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
                    .accessibilityElement(children: .contain).accessibilityIdentifier("week-\(plant.id)")
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Your week")
    }
}

/// Plants in the order they are watered: a list to reorder, which the system's own drag and drop does. `order-<id>` is a row.
struct Order: View {
    @State private var plants = Plant.all

    var body: some View {
        List {
            ForEach(plants) { plant in
                Label { Text(plant.name).font(.title3) } icon: { Image(systemName: plant.symbol).foregroundStyle(plant.color) }
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("order-\(plant.id)")
            }
            .onMove { plants.move(fromOffsets: $0, toOffset: $1) }
        }
        .navigationTitle("Water first")
    }
}

/// What was done for a plant, chosen in each kind of menu: `care.log` is a `Menu`, `care.light` a `Picker`, and `care.plant` has a context
/// menu. iOS drops the identifiers of items in a section or in another menu, so there they have none.
struct Care: View {
    private let plant = Plant.all[0]
    @State private var done: LocalizedStringResource = "Nothing yet"
    @State private var light = 1

    var body: some View {
        List {
            Label { Text(plant.name).font(.title3) } icon: { Image(systemName: plant.symbol).foregroundStyle(plant.color) }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("care.plant")
                .contextMenu {
                    Button("Move to the shelf", systemImage: "books.vertical") { done = "Moved" }
                    Button("Repot", systemImage: "arrow.up.bin") { done = "Repotted" }
                }
            Picker("Light", selection: $light) {
                Text("Shade").tag(0)
                Text("Half shade").tag(1)
                Text("Sun").tag(2)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("care.light")
            LabeledContent("Last care") { Text(done) }
            Menu {
                Section("This morning") {
                    Button { done = "Watered" } label: { Text("Watered"); Text("Next time in three days"); Image(systemName: "drop.fill") }
                    Button { done = "Skipped" } label: { Text("Skipped"); Text("Ask again tomorrow") }
                }
                Menu("More") {
                    Button("Fertilised") { done = "Fertilised" }
                    Button("Pruned") { done = "Pruned" }
                }
                Button("Clear", role: .destructive) { done = "Nothing yet" }.accessibilityIdentifier("care.clear")
            } label: {
                Label("Log care", systemImage: "checklist").font(.headline).frame(maxWidth: .infinity).padding(8)
            }
            .accessibilityIdentifier("care.log")
        }
        .navigationTitle("Care")
    }
}

/// Plants to drag to a place on the shelf. `plant-<id>` is a plant, `place-<number>` a place.
struct Shelf: View {
    private nonisolated static let space = "shelf"
    @State private var placed: [Int: Plant] = [:]
    @State private var places: [Int: CGRect] = [:]
    @State private var dragged: (plant: Plant, by: CGSize, at: CGPoint)?

    private var over: Int? { dragged.flatMap { dragged in places.first { $0.value.contains(dragged.at) }?.key } }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            HStack(spacing: 16) { ForEach(0..<3, id: \.self) { place($0) } }
            RoundedRectangle(cornerRadius: 6).fill(.brown.gradient).frame(height: 14).padding(.top, 10)
            Spacer()
            Text("Drag a plant to its place").font(.headline).foregroundStyle(.secondary).padding(.bottom, 20)
            HStack(spacing: 24) { ForEach(Plant.all) { waiting($0) } }
            Spacer()
        }
        .frame(maxWidth: 420, maxHeight: 640)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(.named(Self.space))
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Your shelf")
    }

    private func place(_ number: Int) -> some View {
        RoundedRectangle(cornerRadius: 22)
            .fill(over == number ? AnyShapeStyle(.green.opacity(0.25)) : AnyShapeStyle(Color(.secondarySystemGroupedBackground)))
            .strokeBorder(over == number ? AnyShapeStyle(.green) : AnyShapeStyle(.quaternary), style: StrokeStyle(lineWidth: 3, dash: over == number ? [] : [8]))
            .overlay { if let plant = placed[number] { picture(plant).transition(.scale) } }
            .frame(height: 120)
            .animation(.easeOut(duration: 0.2), value: over)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { places[number] = $0 }
            .accessibilityElement()
            .accessibilityLabel(placed[number].map { Text($0.name) } ?? Text(verbatim: "\(number + 1)"))
            .accessibilityIdentifier("place-\(number)")
    }

    private func waiting(_ plant: Plant) -> some View {
        let isDragged = dragged?.plant == plant, isPlaced = placed.values.contains(plant)
        return picture(plant)
            .scaleEffect(isDragged ? 1.15 : 1)
            .shadow(color: .black.opacity(isDragged ? 0.3 : 0), radius: 12, y: 8)
            .animation(.easeOut(duration: 0.2), value: isDragged)
            .offset(isDragged ? dragged!.by : .zero)
            .opacity(isPlaced ? 0 : 1)
            .gesture(DragGesture(minimumDistance: 7, coordinateSpace: .named(Self.space))
                .onChanged { dragged = (plant, $0.translation, $0.location) }
                .onEnded { _ in
                    withAnimation(.spring(duration: 0.35)) {
                        if let over { placed[over] = plant }
                        dragged = nil
                    }
                }, isEnabled: !isPlaced)
            .zIndex(isDragged ? 1 : 0)
            .accessibilityElement()
            .accessibilityLabel(Text(plant.name))
            .accessibilityIdentifier("plant-\(plant.id)")
    }

    private func picture(_ plant: Plant) -> some View {
        Image(systemName: plant.symbol).font(.system(size: 34)).foregroundStyle(.white)
            .frame(width: 76, height: 76).background(plant.color.gradient, in: .rect(cornerRadius: 22))
    }
}
