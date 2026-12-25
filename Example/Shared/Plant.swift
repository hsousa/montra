import SwiftUI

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

/// What the app saves for its widgets.
enum Shared {
    private static let file = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.example.sprout")?.appending(path: "plants")
    static var hasPlants: Bool {
        get { file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
        set { if newValue, let file { try? Data().write(to: file) } }
    }
}
