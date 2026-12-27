import AVFAudio
import SwiftUI
import WidgetKit

/// A small app for montra to capture. `-screen today|plant|week` opens a screen; the reminder sheet takes a tap.
/// So does `sprout://plant` in the running app.
/// `-demo YES` saves the plants the widgets show.
@main
struct SproutApp: App {
    @State private var path = Self.path(to: UserDefaults.standard.string(forKey: "screen"))

    private static func path(to screen: String?) -> [Route] {
        switch screen {
        case "plant": [.plant(Plant.all[0])]
        case "week": [.week]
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

enum Route: Hashable { case plant(Plant), week }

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
