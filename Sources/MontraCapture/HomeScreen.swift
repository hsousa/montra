import Foundation
import MontraCore
import MontraSimulator

/// What SpringBoard keeps of its Home Screen. UNDOCUMENTED: it is written while the simulator is shut down, and may
/// change with any iOS version, so what SpringBoard made of it is read back.
enum HomeScreen {
    static func file(_ data: String) -> URL { URL(filePath: data, directoryHint: .isDirectory).appending(path: "Library/SpringBoard/IconState.plist") }

    /// - others: apps that would otherwise fill what is left of the page. They stay in the App Library.
    static func layout(_ home: Config.Home, app: String, widgets: [URL: String], others: [String]) throws -> [String: Any] {
        func id() -> String { UUID().uuidString }
        let dock = home.dock?.map { $0 == "app" ? app : $0 } ?? ["com.apple.mobilesafari", "com.apple.MobileSMS"]
        var used = Set(dock)
        let page: [Any] = try home.items.enumerated().map { index, item in
            guard let kind = item.widget, let size = item.size else {
                let bundle = item.app == "app" ? app : item.app!
                used.insert(bundle)
                return bundle
            }
            let bundle: String
            if let named = item.extension { bundle = named } else {
                guard widgets.count == 1 else {
                    throw MontraError(.badConfig, widgets.isEmpty ? "the app has no widget extension" : "the app has \(widgets.count) widget extensions",
                                      field: "home.items", fix: widgets.isEmpty ? "Build the app with its widgets." : "Add \"extension\" to each widget: \(widgets.values.sorted().joined(separator: ", ")).")
                }
                bundle = widgets.first!.value
            }
            // An extension's id starts with its app's.
            let owner = bundle.hasPrefix(app + ".") ? app : bundle.split(separator: ".").dropLast().joined(separator: ".")
            return ["elementType": "widget", "iconType": "custom", "gridSize": size.rawValue, "widgetIdentifier": kind, "bundleIdentifier": bundle,
                    "containerBundleIdentifier": owner, "displayIdentifier": identifier(item, index), "uniqueIdentifier": id(),
                    "allowsSuggestions": false, "allowsExternalSuggestions": false] as [String: Any]
        }
        let rest = others.filter { !used.contains($0) }.sorted()
        return ["buttonBar": dock,
                "iconLists": [page], "ignored": rest, "listUniqueIdentifiers": [id()], "today": [Any](), "displayName": "Folder", "defaultDisplayName": "Folder"]
    }

    /// What widgets.m knows a widget by.
    static func identifier(_ item: Config.Home.Item, _ index: Int) -> String { item.name.map { "montra-" + $0 } ?? "montra:\(index)" }

    /// The widget extensions in a built app, with their bundle ids.
    static func widgets(in app: URL) -> [URL: String] {
        let folder = app.appending(path: "PlugIns")
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).reduce(into: [:]) { found, item in
            guard let info = NSDictionary(contentsOf: item.appending(path: "Info.plist")),
                  (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension" else { return }
            found[item] = info["CFBundleIdentifier"] as? String
        }
    }

    /// Every app on it, in folders too, and those only in the App Library.
    static func apps(_ data: String) -> [String] {
        func look(_ value: Any?) -> [String] {
            if let list = value as? [Any] { return list.flatMap { ($0 as? String).map { [$0] } ?? look($0) } }
            return (value as? [String: Any])?["iconLists"].map { look($0) } ?? []
        }
        let state = NSDictionary(contentsOf: file(data))
        return look(state?["iconLists"]) + look(state?["buttonBar"]) + look(state?["ignored"])
    }

    /// Where the named widgets are on a screen, as SpringBoard draws them, in points.
    struct Measured: Decodable, Equatable {
        var size: [Double]
        var parts: [String: [Double]]
        var radii: [String: Double]
        /// The widgets that still show a placeholder, or nothing, and those this iOS doesn't say it of. By identifier, as the rest.
        var waiting, unclear: [String]?
        /// The widgets that iOS hasn't given the glass it wants for them.
        var bare: [String]?
        var isFinished: Bool { (waiting ?? []).isEmpty && (bare ?? []).isEmpty }
        /// The App Intent with a widget's settings, and what came of setting them: `set`, or what is wrong.
        var intents, settings: [String: String]?
    }
    /// Where widgets.m writes them.
    static func measures(_ data: String) -> URL { URL(filePath: data, directoryHint: .isDirectory).appending(path: "Library/SpringBoard/montra-widgets.json") }

    /// Where montra writes the settings that widgets.m gives them.
    static func wanted(_ data: String) -> URL { URL(filePath: measures(data).path + ".settings") }

    /// The screen with this shape: a Duo has one for each side.
    static func measured(_ all: [Measured], width: Int, height: Int) -> Measured? {
        let shape = Double(width) / Double(height)
        return all.filter { $0.size.count == 2 && $0.size[1] > 0 && abs($0.size[0] / $0.size[1] / shape - 1) < 0.01 }.first
    }

    /// The widgets and apps of the first page, as SpringBoard has them now.
    static func shown(_ data: String) -> [String] {
        let page = (NSDictionary(contentsOf: file(data))?["iconLists"] as? [[Any]])?.first ?? []
        return page.compactMap { $0 as? String ?? ($0 as? [String: Any])?["widgetIdentifier"] as? String }
    }
}
