import Foundation
import MontraCore

/// Writes a crop into a set file, leaving everything else in it exactly as its author wrote it.
public struct CropEditor {
    public var project: Project
    public init(project: Project) { self.project = project }

    /// - layer: its path in the slide, such as `layers.2` or `layers.2.layers.0`.
    /// - locale: change it for this locale alone.
    public func save(_ crop: [Double], set: String, slide: Int, layer: String, locale: String?) throws {
        let name = "screenshots/sets/\(set).json"
        func bad(_ message: String) -> MontraError { MontraError(.badConfig, message, file: name, field: "slides.\(slide).\(layer).crop", fix: "Reload the preview and try again.") }
        guard Compose(project: project, store: .standard()).sets().contains(set) else { throw bad("no such set") }
        guard crop.count == 4, crop.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 100_000 }), crop[2] >= 1, crop[3] >= 1 else { throw bad("not a rectangle") }
        if let locale, !project.config.locales.contains(where: { $0.id == locale }) { throw bad("no locale \"\(locale)\"") }

        let file = project.root.appending(path: name)
        var text = JSONText(bytes: Array(try Data(contentsOf: file)))
        let path = ["slides", String(slide)] + layer.split(separator: ".").map(String.init)
        guard let object = text.find(path), text.bytes[object.lowerBound] == UInt8(ascii: "{") else { throw bad("no such layer") }
        let value = "[" + crop.map { String(Int($0.rounded())) }.joined(separator: ", ") + "]"
        if let locale {
            if text.find(path + ["locales", locale]) != nil { text.set("crop", to: value, in: path + ["locales", locale]) }
            else if text.find(path + ["locales"]) != nil { text.set(locale, to: "{ \"crop\": \(value) }", in: path + ["locales"]) }
            else { text.set("locales", to: "{ \"\(locale)\": { \"crop\": \(value) } }", in: path) }
        } else {
            text.set("crop", to: value, in: path)
        }
        // Never leave a file that can't be read.
        guard (try? JSONSerialization.jsonObject(with: Data(text.bytes))) != nil else { throw bad("the file could not be changed safely") }
        try Data(text.bytes).write(to: file, options: .atomic)
    }
}

/// Finds and replaces values in valid JSON text by their place in it.
struct JSONText {
    var bytes: [UInt8]

    /// The value at a path of keys and indexes.
    func find(_ path: [String]) -> Range<Int>? {
        var here = space(0)
        for step in path {
            guard here < bytes.count, let next = children(here).first(where: { $0.name == step }) else { return nil }
            here = next.value.lowerBound
        }
        return here..<end(here)
    }

    /// Replaces a member of the object at `path`, or adds it at the end in the style of the member before it.
    mutating func set(_ key: String, to value: String, in path: [String]) {
        if let old = find(path + [key]) { bytes.replaceSubrange(old, with: Array(value.utf8)); return }
        guard let object = find(path) else { return }
        let member = "\"\(key)\": \(value)"
        guard let last = children(object.lowerBound).last else {
            bytes.replaceSubrange(object, with: Array("{ \(member) }".utf8))
            return
        }
        // One member per line, or all on one line?
        var separator = ", "
        let line = bytes[..<last.start].lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 }
        if let line, line > object.lowerBound, bytes[line..<last.start].allSatisfy({ $0 == 32 || $0 == 9 }) {
            separator = ",\n" + String(decoding: bytes[line..<last.start], as: UTF8.self)
        }
        bytes.insert(contentsOf: Array((separator + member).utf8), at: last.value.upperBound)
    }

    private func space(_ index: Int) -> Int {
        var index = index
        while index < bytes.count, [32, 9, 10, 13].contains(bytes[index]) { index += 1 }
        return index
    }

    private func children(_ open: Int) -> [(name: String, start: Int, value: Range<Int>)] {
        let isObject = bytes[open] == UInt8(ascii: "{")
        guard isObject || bytes[open] == UInt8(ascii: "[") else { return [] }
        var found: [(String, Int, Range<Int>)] = [], index = space(open + 1)
        while index < bytes.count, bytes[index] != UInt8(ascii: "}"), bytes[index] != UInt8(ascii: "]") {
            let start = index
            var name = String(found.count)
            if isObject {
                let close = end(index)
                name = (try? JSONDecoder().decode(String.self, from: Data(bytes[index..<close]))) ?? ""
                index = space(space(close) + 1) // past the colon
            }
            let value = index..<end(index)
            found.append((name, start, value))
            index = space(value.upperBound)
            if index < bytes.count, bytes[index] == UInt8(ascii: ",") { index = space(index + 1) }
        }
        return found
    }

    /// Just past the value that starts at `index`.
    private func end(_ index: Int) -> Int {
        var index = index, depth = 0, quoted = false
        while index < bytes.count {
            let byte = bytes[index]
            if quoted {
                if byte == UInt8(ascii: "\\") { index += 1 }
                else if byte == UInt8(ascii: "\"") { quoted = false; if depth == 0 { return index + 1 } }
            } else {
                switch byte {
                case UInt8(ascii: "\""): quoted = true
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    if depth == 0 { return index } // a number or word, ended by its container
                    depth -= 1
                    if depth == 0 { return index + 1 }
                case UInt8(ascii: ","), 32, 9, 10, 13: if depth == 0 { return index }
                default: break
                }
            }
            index += 1
        }
        return index
    }
}
