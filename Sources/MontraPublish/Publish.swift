import Foundation
import MontraCore

public struct PublishResult: Codable, Sendable, Equatable {
    public var folder: String
    /// `<locale>/<set>/<slide>.png`, or `<set>.mp4` for a video, in `folder`.
    public var files: [String]
}

/// Writes the finished slides as a plain folder. Storing them is up to the user.
public struct Publish: Sendable {
    public var project: Project
    public init(project: Project) { self.project = project }

    /// Copies what `.montra/out` holds now to `folder`, which must be new or empty. Writes nothing when a slide isn't finished.
    public func write(to folder: URL, sets: [String]? = nil, locales: [String]? = nil) throws -> PublishResult {
        let manager = FileManager.default
        if manager.fileExists(atPath: folder.path) {
            guard let there = try? manager.contentsOfDirectory(atPath: folder.path) else {
                throw MontraError(.badConfig, "this isn't a folder that can be read", file: folder.path, fix: "Name a new one.")
            }
            guard there.isEmpty else { throw MontraError(.badConfig, "the folder isn't empty", file: folder.path, fix: "Name a new one.") }
        }
        let files = try finished(sets: sets, locales: locales)
        do {
            for file in files {
                let target = folder.appending(path: file)
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: project.out.appending(path: file), to: target)
            }
        } catch {
            // Half a set looks like a whole one, and would be in the way of the next try. The folder was empty before.
            for locale in Set(files.compactMap { $0.split(separator: "/").first }) { try? manager.removeItem(at: folder.appending(path: String(locale))) }
            throw MontraError(.runFailed, "can't write the slides: \(error.localizedDescription)", file: folder.path, fix: "Check the folder's permissions and the free space.")
        }
        return PublishResult(folder: folder.path, files: files)
    }

    /// The images to write, once every one of them is there, passed its checks and is newer than its sources.
    private func finished(sets: [String]?, locales: [String]?) throws -> [String] {
        var files: [String] = []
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
                guard FileManager.default.fileExists(atPath: project.out.appending(path: path).path) else {
                    throw MontraError(.missing, "the image is missing", file: path, fix: "Run montra compose.")
                }
                if layout.video == nil { files.append(path) }
            }
            if let video = layout.video {
                let path = "\(folder)/\(video.file)"
                guard FileManager.default.fileExists(atPath: project.out.appending(path: path).path) else {
                    throw MontraError(.missing, "the video isn't drawn", file: path, fix: "Run montra video.")
                }
                files.append(path)
            }
        }
        guard !files.isEmpty else { throw MontraError(.missing, "there are no slides to write", file: ".montra/out", fix: "Run montra compose.") }
        return files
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
