import Foundation
import MontraCore

/// What the build says of the settings of the app's widgets. Xcode writes it beside each extension with an App Intent. UNDOCUMENTED:
/// only the few fields read here have to stay as they are, and one that is missing is an error, not a guess.
struct WidgetSettings {
    private var intents: [String: [String: Any]] = [:], records: [String: [String: Any]] = [:], enums: [String: [String]] = [:]

    /// - bundles: the extension and the app. What the first says goes before the second.
    init(_ bundles: [URL]) {
        for bundle in bundles.reversed() {
            guard let data = try? Data(contentsOf: bundle.appending(path: "Metadata.appintents/extract.actionsdata")),
                  let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            intents.merge(all["actions"] as? [String: [String: Any]] ?? [:]) { $1 }
            records.merge(all["entities"] as? [String: [String: Any]] ?? [:]) { $1 }
            for one in all["enums"] as? [[String: Any]] ?? [] {
                guard let name = one["identifier"] as? String else { continue }
                enums[name] = (one["cases"] as? [[String: Any]] ?? []).compactMap { $0["identifier"] as? String }
            }
        }
    }

    /// What widgets.m gets for one widget: the values as iOS keeps them, and the records the widget has to know.
    /// - region: the simulator's: iOS reads a decimal as people there write it, and without a word takes the default for one it can't read.
    /// - field: of the item in the config.
    func request(_ asked: [String: Config.Home.Setting], widget: String, intent: String, bundle: String, region: String, field: String) throws -> [String: Any] {
        guard let parameters = intents[intent]?["parameters"] as? [[String: Any]] else {
            throw MontraError(.badConfig, "the build says nothing of the settings of \(intent)", field: "\(field).settings",
                              fix: "Build the app with Xcode 26 or newer, and keep the widget's WidgetConfigurationIntent in the app or its widget extension.")
        }
        let known = Dictionary(parameters.compactMap { one in (one["name"] as? String).map { ($0, one["valueType"] as? [String: Any] ?? [:]) } }) { first, _ in first }
        var values: [String: Any] = [:], find: [[String: String]] = []
        for (name, value) in asked.sorted(by: { $0.key < $1.key }) {
            let place = "\(field).settings.\(name)"
            guard let type = known[name] else {
                throw MontraError(.badConfig, "the widget has no setting \"\(name)\"", field: place,
                                  fix: known.isEmpty ? "\(intent) has no parameters: remove it." : "Use one of: \(known.keys.sorted().joined(separator: ", ")).")
            }
            func wrong(_ wanted: String) -> MontraError { MontraError(.badConfig, "not a value for the setting \"\(name)\"", field: place, fix: "Write \(wanted).") }
            func inside(_ kind: String) -> [String: Any]? { (type[kind] as? [String: Any])?["wrapper"] as? [String: Any] }
            if let kind = inside("linkEnumeration")?["identifier"] as? String, let cases = enums[kind] {
                guard case .text(let text) = value, cases.contains(text) else { throw wrong("one of: \(cases.joined(separator: ", "))") }
                values[name] = text
            } else if let kind = inside("entity")?["typeName"] as? String, let mangled = records[kind]?["mangledTypeName"] as? String {
                guard case .text(let id) = value, !id.isEmpty else { throw wrong("the id of a \(kind), as text") }
                values[name] = ["identifier": id]
                find.append(["setting": name, "id": id, "type": kind, "mangled": mangled, "bundle": bundle])
            } else {
                switch (inside("primitive")?["typeIdentifier"] as? Int, value) {
                case (0, .text(let text)): values[name] = text
                case (0, _): throw wrong("text")
                case (1, .flag(let flag)): values[name] = flag
                case (1, _): throw wrong("true or false")
                case (2, .number(let number)) where number == number.rounded() && abs(number) < 1e15: values[name] = Int(number)
                case (2, _): throw wrong("a whole number")
                case (7, .number(let number)): values[name] = number == number.rounded() ? number : number.formatted(.number.grouping(.never).precision(.significantDigits(1...15)).locale(Locale(identifier: region)))
                case (7, _): throw wrong("a number")
                default:
                    throw MontraError(.badConfig, "montra can't set \"\(name)\": it is neither text, a number, true or false, an enum nor one record of the app", field: place,
                                      fix: "Remove it. The app can make its default the value you want when it is launched with home.arguments.")
                }
            }
        }
        return ["widget": widget, "values": values, "find": find]
    }
}
