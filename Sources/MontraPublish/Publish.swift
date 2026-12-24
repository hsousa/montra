import Foundation
import MontraCore

/// `screenshots/published.json`: the finished slides that were kept. Git holds this list, the store the images.
/// Keep `schema/published.schema.json` in step.
public struct PublishedSets: Codable, Sendable {
    public struct File: Codable, Sendable, Equatable {
        /// `<locale>/<set>/<slide>.png`
        public var path, sha256: String
        public var bytes: Int
    }
    public struct Entry: Codable, Sendable {
        public var name: String
        public var date: Date
        /// Of the built app, when it was there.
        public var appVersion: String?
        public var files: [File]
    }
    public var schema: String?
    public var published: [Entry] = []
    enum CodingKeys: String, CodingKey { case schema = "$schema", published }
}

/// Keeps finished slides under a name, for as long as the store exists, and exports them as a plain folder.
public struct Publish: Sendable {
    public var project: Project
    public var store: Store
    public init(project: Project, store: Store) { (self.project, self.store) = (project, store) }

    static let path = "screenshots/published.json"
    private var file: URL { project.root.appending(path: Self.path) }

    public func list() throws -> [PublishedSets.Entry] { try load().published }

    private func load() throws -> PublishedSets {
        guard let data = try? Data(contentsOf: file) else { return PublishedSets() }
        return try Strict.decode(PublishedSets.self, from: data, file: Self.path)
    }

    /// Keeps what `.montra/out` holds now. The same slides under the same name again change nothing.
    public func keep(_ name: String, sets: [String]? = nil, locales: [String]? = nil, replace: Bool = false) throws -> PublishedSets.Entry {
        guard name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil else {
            throw MontraError(.badConfig, "\"\(name)\" can't be a file name", field: "name", fix: "Use letters, digits, '.', '-' and '_'.")
        }
        var files: [PublishedSets.File] = []
        let edited = project.lastEdit(), found = layouts()
        for (option, wanted, all) in [("sets", sets, found.map(\.set)), ("locales", locales, found.map(\.locale))] {
            if let unknown = wanted?.first(where: { !all.contains($0) }) {
                throw MontraError(.missing, "no slides drawn for \"\(unknown)\"", field: "--\(option)", fix: "Run montra compose, or correct the name.")
            }
        }
        for layout in found where sets?.contains(layout.set) ?? true && locales?.contains(layout.locale) ?? true {
            let folder = "\(layout.locale)/\(layout.set)", drawn = Project.modified(project.out.appending(path: "\(folder)/layout.json"))
            if let edited, edited > drawn ?? .distantPast {
                throw MontraError(.checkFailed, "something in screenshots/, or a capture, changed after these slides were drawn", file: folder, fix: "Run montra compose, and look at the slides again.")
            }
            for slide in layout.slides {
                guard slide.problems.isEmpty else {
                    throw MontraError(.checkFailed, "slide \(slide.id) failed a check", file: folder, fix: "Run montra compose to see it, and fix it.")
                }
                let path = "\(folder)/\(slide.file)"
                guard let data = try? Data(contentsOf: project.out.appending(path: path)) else {
                    throw MontraError(.missing, "the image is missing", file: path, fix: "Run montra compose.")
                }
                files.append(.init(path: path, sha256: try store.add(data), bytes: data.count))
            }
        }
        guard !files.isEmpty else { throw MontraError(.missing, "there are no slides to keep", file: ".montra/out", fix: "Run montra compose.") }

        var list = try load()
        if let index = list.published.firstIndex(where: { $0.name == name }) {
            if list.published[index].files == files {
                try store.protect(files.map(\.sha256))
                return list.published[index]
            }
            guard replace else {
                throw MontraError(.badConfig, "\"\(name)\" is already kept, with other slides", file: Self.path, fix: "Use another name, or pass --replace.")
            }
            list.published.remove(at: index)
        }
        let info = NSDictionary(contentsOf: project.product.appending(path: "Info.plist"))
        let entry = PublishedSets.Entry(name: name, date: Date(), appVersion: info?["CFBundleShortVersionString"] as? String, files: files)
        list.published.append(entry)
        // The images first: a list naming files that can be pruned is worse than files no list names.
        try store.protect(files.map(\.sha256))
        try JSON.encoder().encode(list).write(to: file, options: .atomic)
        return entry
    }

    /// Writes a kept set to `folder`, which must be new or empty.
    public func export(_ name: String, to folder: URL) throws -> PublishedSets.Entry {
        let all = try load().published
        guard let entry = all.first(where: { $0.name == name }) else {
            throw MontraError(.missing, "nothing kept as \"\(name)\"", file: Self.path,
                              fix: all.isEmpty ? "Run `montra publish keep \(name)` first." : "Use one of: \(all.map(\.name).joined(separator: ", ")).")
        }
        if let there = try? FileManager.default.contentsOfDirectory(atPath: folder.path), !there.isEmpty {
            throw MontraError(.badConfig, "the folder isn't empty", file: folder.path, fix: "Name a new one.")
        }
        let gone = entry.files.filter { !store.has($0.sha256) }
        guard gone.isEmpty else {
            throw MontraError(.missing, "\(gone.count) of \(entry.files.count) images aren't in this Mac's store, such as \(gone[0].path)", file: Self.path,
                              fix: "Export it on the Mac that kept it.")
        }
        for file in entry.files { try store.clone(file.sha256, to: folder.appending(path: file.path)) }
        return entry
    }

    /// In the config's order of locales.
    private func layouts() -> [Layout] {
        project.config.locales.flatMap { locale in
            let folder = project.out.appending(path: locale.id)
            return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().compactMap { set in
                // One whose set file was deleted is left over.
                FileManager.default.fileExists(atPath: project.screenshots.appending(path: "sets/\(set).json").path) ? Layout.load(folder.appending(path: set)) : nil
            }
        }
    }
}
