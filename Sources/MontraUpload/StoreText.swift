import Foundation
import MontraCore

/// The store page's texts, in the app's repo: `store/app-store/<language>.json`. A field is looked up in the store
/// language's file, then in the app locale's, then in `default.json`.
/// Keep `schema/text.schema.json` in step (a test compares the fields).
struct StoreText {
    /// Named as in App Store Connect's API. Another store has its own fields, and its own folder.
    enum Field: String, CaseIterable, Codable, Sendable {
        case name, subtitle, description, keywords, promotionalText, whatsNew, supportUrl, marketingUrl, privacyPolicyUrl, privacyChoicesUrl, copyright

        /// In characters, as the store counts them: 99 Chinese ones in `keywords`, 235 bytes, are accepted.
        var limit: Int? {
            switch self {
            case .name, .subtitle: 30
            case .keywords: 100
            case .promotionalText: 170
            case .description, .whatsNew: 4000
            default: nil
            }
        }
        var isAddress: Bool { [.supportUrl, .marketingUrl, .privacyPolicyUrl, .privacyChoicesUrl].contains(self) }
        /// The app's, whatever the version. The others belong to one version.
        var belongsToApp: Bool { [.name, .subtitle, .privacyPolicyUrl, .privacyChoicesUrl].contains(self) }
    }
    struct Wanted {
        /// Nil for the copyright, which has no language.
        var language: String?
        var field: Field
        var text: String
    }

    static let folder = "store/app-store"
    /// The file with what every language shares.
    static let shared = "default"
    static func path(_ file: String) -> String { "\(folder)/\(file).json" }

    var locales: [Config.Locale]
    /// By file name, without `.json`.
    var files: [String: [Field: String]] = [:]
    /// What is wrong with the files themselves, whatever is asked for.
    var problems: [MontraError] = []
    /// Words that the app never wants in its keywords.
    var avoid: [String] = []
    var exists: Bool { !files.isEmpty || !problems.isEmpty }

    static func languages(_ locale: Config.Locale) -> [String] { locale.store ?? [locale.id] }

    /// The store and editors don't agree on the end of a line, or of a text.
    static func clean(_ text: String) -> String { text.replacing("\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }

    init(_ project: Project) {
        locales = project.config.locales
        avoid = project.config.avoidKeywords ?? []
        let folder = project.root.appending(path: Self.folder)
        for file in ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() where file.hasSuffix(".json") && !file.hasPrefix(".") {
            let name = String(file.dropLast(5))
            do {
                let given = try Strict.decode([String: String].self, from: Data(contentsOf: folder.appending(path: file)), file: Self.path(name))
                files[name] = [:]
                for (key, text) in given.sorted(by: { $0.key < $1.key }) where key != "$schema" {
                    if let field = Field(rawValue: key) { files[name]![field] = Self.clean(text) }
                    else { problems.append(MontraError(.badConfig, "unknown field", file: Self.path(name), field: key, fix: "Use some of: \(Field.allCases.map(\.rawValue).joined(separator: ", ")).")) }
                }
            } catch {
                problems.append(error as? MontraError ?? MontraError(.badConfig, error.localizedDescription, file: Self.path(name), fix: "Check that the file can be read."))
            }
        }
        checkNames()
    }

    private mutating func checkNames() {
        guard exists else { return }
        var filledBy: [String: String] = [:]
        for locale in locales {
            for language in Self.languages(locale) {
                if let other = filledBy.updateValue(locale.id, forKey: language) { problems.append(Self.filledTwice(language, other, locale.id)) }
            }
        }
        let ids = Set(locales.map(\.id))
        for name in files.keys.sorted() where name != Self.shared {
            if let locale = filledBy[name], locale != name, ids.contains(name) {
                problems.append(MontraError(.badConfig, "is the file of the app locale \(name), and of the store language \(name), which \(locale) fills", file: Self.path(name),
                                            fix: "Give the app locale another id in \(Project.configPath)."))
            } else if filledBy[name] == nil, !ids.contains(name) {
                problems.append(MontraError(.badConfig, "no app locale or store language is called \(name)", file: Self.path(name),
                                            fix: "Rename the file, or add \(name) to a locale's `store` in \(Project.configPath). There are: \(ids.union(filledBy.keys).sorted().joined(separator: ", "))."))
            }
        }
    }

    static func filledTwice(_ language: String, _ one: String, _ other: String) -> MontraError {
        MontraError(.badConfig, "\(language) is filled by both \(one) and \(other)", file: Project.configPath, field: "locales", fix: "Keep it in one `store` list.")
    }

    /// The files a language's texts come from, the first that has a field winning.
    private func sources(_ language: String, _ locale: Config.Locale) -> [String] { [language, locale.id, Self.shared] }

    func text(_ field: Field, _ language: String, _ locale: Config.Locale) -> String? {
        sources(language, locale).lazy.compactMap { files[$0]?[field] }.first
    }

    /// What the store should hold. A field that no file has isn't in it, and is left alone.
    func wanted(_ fields: Set<Field>, locales only: [String]? = nil) -> [Wanted] {
        var wanted: [Wanted] = []
        // It is the version's, so not part of what one language needs.
        if fields.contains(.copyright), only == nil, let text = files[Self.shared]?[.copyright] { wanted.append(Wanted(field: .copyright, text: text)) }
        for locale in locales where only?.contains(locale.id) ?? true {
            for language in Self.languages(locale) {
                for field in Field.allCases where field != .copyright && fields.contains(field) {
                    if let text = text(field, language, locale) { wanted.append(Wanted(language: language, field: field, text: text)) }
                }
            }
        }
        return wanted
    }

    /// Everything wrong with these fields, without asking the store.
    func check(_ fields: Set<Field> = Set(Field.allCases), locales only: [String]? = nil) -> [MontraError] {
        var problems = problems
        let chosen = locales.filter { only?.contains($0.id) ?? true }
        let used = Set(chosen.flatMap { locale in Self.languages(locale).flatMap { sources($0, locale) } })
        for (name, texts) in files.sorted(by: { $0.key < $1.key }) where used.contains(name) {
            for field in Field.allCases where fields.contains(field) {
                if let text = texts[field] { problems += Self.check(text, field, name) }
            }
        }
        if fields.contains(.keywords) { problems += checkKeywords(locales: only).problems }
        for field in Field.allCases where field != .copyright && fields.contains(field) && files.values.contains(where: { $0[field] != nil }) {
            for locale in chosen {
                let missing = Self.languages(locale).filter { text(field, $0, locale) == nil }
                guard !missing.isEmpty else { continue }
                problems.append(MontraError(.missing, "no text for \(missing.joined(separator: ", ")), and other languages have one", file: Self.path(locale.id), field: field.rawValue,
                                            fix: "Write it there, or in \(Self.path(Self.shared)) if every language shares it."))
            }
        }
        return problems
    }

    /// What wastes room in the keywords, or shouldn't be there, on the texts as each language gets them.
    func checkKeywords(locales only: [String]? = nil) -> (problems: [MontraError], warnings: [String]) {
        var problems: [MontraError] = [], repeats: [(file: String, terms: [String], languages: [String])] = []
        for locale in locales where only?.contains(locale.id) ?? true {
            for language in Self.languages(locale) {
                // An empty text is a problem already.
                guard let file = sources(language, locale).first(where: { files[$0]?[.keywords] != nil }), let text = files[file]![.keywords], !text.isEmpty else { continue }
                let pieces = text.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                let trimmed = pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }, terms = trimmed.filter { !$0.isEmpty }
                func names(_ terms: [String]) -> String { terms.map { "\"\($0)\"" }.joined(separator: ", ") }
                // Languages that share the file have it once.
                func add(_ message: String, _ fix: String) {
                    let problem = MontraError(.checkFailed, message, file: Self.path(file), field: Field.keywords.rawValue, fix: fix)
                    if !problems.contains(problem) { problems.append(problem) }
                }
                for (index, term) in terms.enumerated() {
                    let same = terms.indices.filter { Self.isSame(terms[$0], term, language) }, count = same.count
                    if count > 1, same.first == index { add("\"\(term)\" is there \(count == 2 ? "twice" : "\(count) times")", "Keep it once.") }
                }
                let spaced = zip(pieces, trimmed).filter { $0 != $1 && !$1.isEmpty }.map(\.1)
                if !spaced.isEmpty { add("a space beside a comma, at \(names(spaced))", "Remove it: it is one of the \(Field.keywords.limit!) characters. Spaces inside a term are fine.") }
                if terms.count < pieces.count { add("nothing between two commas, or after the last", "Remove the extra comma.") }
                let unwanted = terms.filter { term in avoid.contains { Self.holds(term, $0, language) } }
                if !unwanted.isEmpty { add("\(names(unwanted)) \(unwanted.count == 1 ? "has" : "have") a word from avoidKeywords", "Write other words, or change avoidKeywords in \(Project.configPath).") }

                let known = [Field.name, .subtitle].compactMap { self.text($0, language, locale) }
                let repeated = terms.filter { term in known.contains { Self.holds($0, term, language) } }
                guard !repeated.isEmpty else { continue }
                if let same = repeats.firstIndex(where: { $0.file == file && $0.terms == repeated }) { repeats[same].languages.append(language) } else { repeats.append((file, repeated, [language])) }
            }
        }
        return (problems, repeats.map { file, terms, languages in
            "\(Self.path(file)): keywords: \(terms.map { "\"\($0)\"" }.joined(separator: ", ")) \(terms.count == 1 ? "is" : "are") in the name or subtitle of \(languages.joined(separator: ", ")) already, and the store searches those too. Other words would add more"
        })
    }

    /// In the language's own lower case, and in everybody's: an I in Turkish becomes another letter, but not in a name from elsewhere.
    private static func lowercased(_ text: String, _ language: String) -> [String] { [text.lowercased(with: Locale(identifier: language)), text.lowercased()] }
    private static func isSame(_ one: String, _ other: String, _ language: String) -> Bool { zip(lowercased(one, language), lowercased(other, language)).contains { $0 == $1 } }

    /// Whether `text` has all the words of `phrase`, one after another. Japanese, Chinese and Thai write no spaces between
    /// words, so there it is enough that the text has the phrase, but not inside a word in Latin letters.
    static func holds(_ text: String, _ phrase: String, _ language: String) -> Bool {
        zip(lowercased(text, language), lowercased(phrase.trimmingCharacters(in: .whitespacesAndNewlines), language)).contains { has($0, $1, language) }
    }

    private static func has(_ text: String, _ phrase: String, _ language: String) -> Bool {
        if ["ja", "zh", "th"].contains(language.prefix { $0 != "-" }) {
            func isLatin(_ character: Character?) -> Bool { character.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false }
            return text.ranges(of: phrase).contains { range in
                let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil, after = range.upperBound < text.endIndex ? text[range.upperBound] : nil
                return !(isLatin(before) && isLatin(phrase.first)) && !(isLatin(after) && isLatin(phrase.last))
            }
        }
        func words(_ text: String) -> [String] { text.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let all = words(text), wanted = words(phrase)
        guard !wanted.isEmpty, all.count >= wanted.count else { return false }
        return (0...all.count - wanted.count).contains { all[$0..<$0 + wanted.count].elementsEqual(wanted) }
    }

    private static func check(_ text: String, _ field: Field, _ name: String) -> [MontraError] {
        func problem(_ status: ExitStatus, _ message: String, _ fix: String) -> [MontraError] { [MontraError(status, message, file: path(name), field: field.rawValue, fix: fix)] }
        if text.isEmpty { return problem(.checkFailed, "empty", "Write the text, or remove the field to leave what the store has. montra doesn't clear a field.") }
        if field == .copyright, name != shared { return problem(.badConfig, "the copyright has no language", "Move it to \(path(shared)).") }
        let count = text.unicodeScalars.count
        if let limit = field.limit, count > limit { return problem(.checkFailed, "\(count) characters, and the store takes \(limit)", "Shorten it.") }
        if field.isAddress {
            let address = URLComponents(string: text)
            if !["http", "https"].contains(address?.scheme?.lowercased()) || address?.host?.isEmpty != false || text.contains(where: \.isWhitespace) {
                return problem(.checkFailed, "not a web address", "Write one like https://example.com/support.")
            }
        }
        return []
    }
}

extension Upload {
    /// Whether the repo has some of the listing's texts, even ones that can't be read.
    public static func hasTexts(_ project: Project) -> Bool { StoreText(project).exists }

    /// For an app whose texts aren't here: that they could be, and what it has elsewhere. Nothing once the folder exists.
    public static func textsHint(_ project: Project, environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        guard wantsHints(environment), !FileManager.default.fileExists(atPath: project.root.appending(path: StoreText.folder).path) else { return nil }
        func list(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: project.root.appending(path: path).path)) ?? []).filter { !$0.hasPrefix(".") } }
        func hasTexts(_ path: String, _ ending: String) -> Bool { list(path).contains { $0.hasSuffix(ending) } }
        var hint = "montra can keep the App Store listing's texts too, in \(StoreText.folder): name, subtitle, keywords, description, promotional text, What's New. `montra schema text` lists the fields"
        let fastlane = "fastlane/metadata", asc = "metadata"
        if list(fastlane).contains(where: { TextImport.isLanguage($0) && hasTexts("\(fastlane)/\($0)", ".txt") }) { hint += ". \(fastlane) has some: `montra text import \(fastlane)` takes them in" }
        if hasTexts("\(asc)/app-info", ".json") || list("\(asc)/version").contains(where: { hasTexts("\(asc)/version/\($0)", ".json") }) {
            hint += ". \(asc) has some as asc writes them, which `montra text import` can't read. The fields have the same names, so what is in \(asc)/app-info/<language>.json and \(asc)/version/<version>/<language>.json can be copied into one \(StoreText.path("<language>"))"
        }
        return hint
    }
}

/// Takes in the texts of fastlane's `metadata/<store language>/<field>.txt`.
public struct TextImport: Encodable, Sendable {
    public var files: [String] = []
    /// What it left out, and why.
    public var warnings: [String] = []

    private static let names: [String: StoreText.Field] = [
        "name": .name, "subtitle": .subtitle, "description": .description, "keywords": .keywords, "promotional_text": .promotionalText, "release_notes": .whatsNew,
        "support_url": .supportUrl, "marketing_url": .marketingUrl, "privacy_url": .privacyPolicyUrl, "copyright": .copyright,
    ]

    static func isLanguage(_ folder: String) -> Bool { folder.wholeMatch(of: /[a-z]{2,3}(-[A-Za-z0-9]+)*/) != nil }

    /// Only reads `source`. A text that all the store languages of an app locale share is written once.
    /// - schema: goes in each file, for editors.
    public init(from source: URL, into project: Project, schema: String) throws {
        let manager = FileManager.default, target = project.root.appending(path: StoreText.folder)
        func list(_ folder: URL) -> [String] { ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        guard !list(target).contains(where: { $0.hasSuffix(".json") }) else {
            throw MontraError(.badConfig, "there are texts already", file: StoreText.folder, fix: "Edit those, or delete them to import again.")
        }
        var texts: [String: [StoreText.Field: String]] = [:]
        func read(_ path: String, _ language: String) throws {
            let name = String(path.split(separator: "/").last!.dropLast(4))
            guard path.hasSuffix(".txt"), let field = Self.names[name], (field == .copyright) == (path == "copyright.txt") else {
                warnings.append("not taken: \(path)")
                return
            }
            guard let raw = try? String(contentsOf: source.appending(path: path), encoding: .utf8) else {
                throw MontraError(.badConfig, "not readable as UTF-8 text", file: source.appending(path: path).path, fix: "Correct the file.")
            }
            let text = StoreText.clean(raw)
            if text.isEmpty { warnings.append("empty, so not taken: \(path)") } else { texts[language, default: [:]][field] = text }
        }
        for item in list(source) {
            var isFolder: ObjCBool = false
            _ = manager.fileExists(atPath: source.appending(path: item).path, isDirectory: &isFolder)
            if !isFolder.boolValue { try read(item, StoreText.shared) }
            else if item == StoreText.shared || Self.isLanguage(item) {
                for file in list(source.appending(path: item)) { try read("\(item)/\(file)", item) }
            } else { warnings.append("not taken: \(item)") }
        }
        guard !texts.isEmpty else {
            throw MontraError(.missing, "no texts there", file: source.path, fix: "Give fastlane's metadata folder, the one with a folder per store language.")
        }

        var shared = texts.removeValue(forKey: StoreText.shared) ?? [:]
        // Only addresses: a name that every language has now is still each language's own.
        for field in StoreText.Field.allCases where field.isAddress && shared[field] == nil && texts.count > 1 {
            let values = texts.values.map { $0[field] }
            guard let first = values[0], values.allSatisfy({ $0 == first }) else { continue }
            shared[field] = first
            for language in texts.keys { texts[language]![field] = nil }
        }
        var written: [String: [StoreText.Field: String]] = [StoreText.shared: shared]
        for locale in project.config.locales {
            let languages = StoreText.languages(locale)
            // A language named like the locale has the same file, so its text is the one to share.
            guard let main = languages.contains(locale.id) ? locale.id : languages.first else { continue }
            for field in StoreText.Field.allCases {
                let common = languages.allSatisfy { texts[$0]?[field] != nil } ? texts[main]?[field] : nil
                if let common { written[locale.id, default: [:]][field] = common }
                for language in languages {
                    if let text = texts[language]?[field], text != common { written[language, default: [:]][field] = text }
                }
            }
            languages.forEach { texts[$0] = nil }
        }
        for (language, fields) in texts {
            warnings.append("no locale in \(Project.configPath) fills \(language)")
            written[language, default: [:]].merge(fields) { $1 }
        }
        warnings.sort()
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        for (name, fields) in written.sorted(by: { $0.key < $1.key }) where !fields.isEmpty {
            var object = Dictionary(uniqueKeysWithValues: fields.map { ($0.rawValue, $1) })
            object["$schema"] = schema
            try (JSON.encoder().encode(object) + Data("\n".utf8)).write(to: project.root.appending(path: StoreText.path(name)))
            files.append(StoreText.path(name))
        }
    }
}
