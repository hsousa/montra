import Foundation

/// Arithmetic in a motion's file, such as `"0.3 * cos(tau * t)"`. It has numbers, names and a fixed list of functions, and
/// nothing else: no loops, clock or chance, so one from elsewhere always ends, and always gives the same.
struct Formula: Codable {
    let text: String
    private let root: Node

    /// Knows its numbers' names; what each is worth comes with every use.
    private indirect enum Node {
        case number(Double), name(String), call(Function, [Node])
    }
    private struct Function: Sendable {
        var counts: ClosedRange<Int>
        var work: @Sendable ([Double]) -> Double
        init(_ counts: ClosedRange<Int>, _ work: @escaping @Sendable ([Double]) -> Double) { (self.counts, self.work) = (counts, work) }
    }
    static let constants = ["pi": Double.pi, "tau": 2 * Double.pi]
    static var functions: [String] { known.keys.sorted() }
    private static func within(_ share: Double) -> Double { min(1, max(0, share)) }
    private static let known: [String: Function] = [
        "sin": .init(1...1) { sin($0[0]) }, "cos": .init(1...1) { cos($0[0]) }, "tan": .init(1...1) { tan($0[0]) },
        "asin": .init(1...1) { asin($0[0]) }, "acos": .init(1...1) { acos($0[0]) }, "atan2": .init(2...2) { atan2($0[0], $0[1]) },
        "sqrt": .init(1...1) { sqrt($0[0]) }, "hypot": .init(2...2) { hypot($0[0], $0[1]) }, "abs": .init(1...1) { abs($0[0]) },
        "floor": .init(1...1) { $0[0].rounded(.down) }, "round": .init(1...1) { $0[0].rounded() },
        "min": .init(2...20) { $0.min()! }, "max": .init(2...20) { $0.max()! }, "clamp": .init(3...3) { min($0[2], max($0[1], $0[0])) },
        "mix": .init(3...3) { $0[0] + ($0[1] - $0[0]) * $0[2] }, "if": .init(3...3) { $0[0] != 0 ? $0[1] : $0[2] },
        "easeIn": .init(1...1) { Easing.easeIn(within($0[0])) }, "easeOut": .init(1...1) { Easing.easeOut(within($0[0])) }, "easeInOut": .init(1...1) { Easing.easeInOut(within($0[0])) },
        "smooth": .init(1...1) { let share = within($0[0]); return share * share * (3 - 2 * share) },
        // The same for the same number, always.
        "random": .init(1...1) {
            var bits = ($0[0] + 0).bitPattern &+ 0x9E37_79B9_7F4A_7C15
            bits = (bits ^ bits >> 30) &* 0xBF58_476D_1CE4_E5B9
            bits = (bits ^ bits >> 27) &* 0x94D0_49BB_1331_11EB
            return Double((bits ^ bits >> 31) >> 11) / Double(1 << 53)
        },
    ]
    private static let signs: [String: Function] = [
        "+": .init(2...2) { $0[0] + $0[1] }, "-": .init(2...2) { $0[0] - $0[1] }, "*": .init(2...2) { $0[0] * $0[1] }, "/": .init(2...2) { $0[0] / $0[1] },
        "^": .init(2...2) { pow($0[0], $0[1]) },
        // Never below zero for a divisor above it, unlike in most languages: for going round and round.
        "%": .init(2...2) { $0[0] - $0[1] * ($0[0] / $0[1]).rounded(.down) },
        "<": .init(2...2) { $0[0] < $0[1] ? 1 : 0 }, ">": .init(2...2) { $0[0] > $0[1] ? 1 : 0 },
        "<=": .init(2...2) { $0[0] <= $0[1] ? 1 : 0 }, ">=": .init(2...2) { $0[0] >= $0[1] ? 1 : 0 },
    ]

    struct Mistake: Error { var message: String }

    init(_ text: String) throws {
        self.text = text
        guard text.count <= 2000 else { throw Mistake(message: "longer than 2000 characters: put parts of it in \"let\"") }
        var reader = try Reader(text)
        root = try reader.sum(0, comparing: true)
        if let left = reader.next { throw Mistake(message: "didn't expect \"\(left)\" in \"\(text)\"") }
    }
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer(), text = try container.decode(String.self)
        do { try self.init(text) } catch let mistake as Mistake { throw DecodingError.dataCorruptedError(in: container, debugDescription: mistake.message) }
    }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    var names: Set<String> {
        func look(_ node: Node) -> Set<String> {
            switch node {
            case .number: []
            case .name(let name): [name]
            case .call(_, let inner): inner.reduce(into: []) { $0.formUnion(look($1)) }
            }
        }
        return look(root)
    }

    /// Not a number when a name isn't there.
    func value(_ names: [String: Double]) -> Double {
        func work(_ node: Node) -> Double {
            switch node {
            case .number(let number): number
            case .name(let name): names[name] ?? .nan
            case .call(let function, let inner): function.work(inner.map(work))
            }
        }
        return work(root)
    }

    private struct Reader {
        private var words: [String] = [], at = 0, text: String
        var next: String? { at < words.count ? words[at] : nil }

        init(_ text: String) throws {
            self.text = text
            var rest = Substring(text)
            while let first = rest.first {
                if first.isWhitespace { rest.removeFirst(); continue }
                guard let word = rest.prefixMatch(of: /[0-9]+(\.[0-9]+)?|\.[0-9]+|[A-Za-z][A-Za-z0-9]*|<=|>=|[-+*\/%^(),<>]/)?.0 else { throw Mistake(message: "can't read \"\(first)\" in \"\(text)\"") }
                words.append(String(word))
                rest = rest[word.endIndex...]
            }
        }
        private mutating func take(_ wanted: [String]) -> String? {
            guard let next, wanted.contains(next) else { return nil }
            at += 1
            return next
        }
        private mutating func expect(_ word: String) throws {
            guard take([word]) != nil else { throw Mistake(message: "expected \"\(word)\" \(next.map { "before \"\($0)\"" } ?? "at the end") in \"\(text)\"") }
        }

        /// - depth: a file could have thousands of brackets.
        mutating func sum(_ depth: Int, comparing: Bool) throws -> Node {
            guard depth < 40 else { throw Mistake(message: "too many brackets in each other: put parts of it in \"let\"") }
            if comparing {
                let left = try sum(depth, comparing: false)
                guard let sign = take(["<", ">", "<=", ">="]) else { return left }
                return .call(signs[sign]!, [left, try sum(depth, comparing: false)])
            }
            var left = try product(depth)
            while let sign = take(["+", "-"]) { left = .call(signs[sign]!, [left, try product(depth)]) }
            return left
        }
        private mutating func product(_ depth: Int) throws -> Node {
            var left = try signed(depth)
            while let sign = take(["*", "/", "%"]) { left = .call(signs[sign]!, [left, try signed(depth)]) }
            return left
        }
        private mutating func signed(_ depth: Int) throws -> Node {
            var isMinus = false
            while let sign = take(["-", "+"]) { if sign == "-" { isMinus.toggle() } }
            let base = try single(depth)
            // As in mathematics: -2^2 is -4, and 2^-1 a half.
            guard take(["^"]) != nil else { return isMinus ? .call(signs["-"]!, [.number(0), base]) : base }
            guard depth < 40 else { throw Mistake(message: "too many powers in each other") }
            let power = Node.call(signs["^"]!, [base, try signed(depth + 1)])
            return isMinus ? .call(signs["-"]!, [.number(0), power]) : power
        }
        private mutating func single(_ depth: Int) throws -> Node {
            guard let word = next else { throw Mistake(message: "\"\(text)\" ends too soon") }
            at += 1
            if word == "(" {
                let inner = try sum(depth + 1, comparing: true)
                try expect(")")
                return inner
            }
            if let number = Double(word) { return .number(number) }
            guard word.first!.isLetter else { throw Mistake(message: "didn't expect \"\(word)\" in \"\(text)\"") }
            guard take(["("]) != nil else {
                guard known[word] == nil else { throw Mistake(message: "\(word) needs brackets, such as \(word)(t)") }
                return constants[word].map { .number($0) } ?? .name(word)
            }
            guard let function = known[word] else { throw Mistake(message: "no function \"\(word)\": use \(functions.joined(separator: ", "))") }
            var inner = [try sum(depth + 1, comparing: true)]
            while take([","]) != nil { inner.append(try sum(depth + 1, comparing: true)) }
            try expect(")")
            guard function.counts.contains(inner.count) else { throw Mistake(message: "\(word) takes \(function.counts.lowerBound)\(function.counts.count > 1 ? " or more" : "") numbers, not \(inner.count)") }
            return .call(function, inner)
        }
    }
}

/// A number in a set: `2.0944`, or a formula without anything that changes, `"tau / 3"`.
struct Constant: Codable {
    let value: Double
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let text = try? container.decode(String.self) else { value = try container.decode(Double.self); return }
        func bad(_ message: String) -> DecodingError { .dataCorruptedError(in: container, debugDescription: message) }
        let formula: Formula
        do { formula = try Formula(text) } catch let mistake as Formula.Mistake { throw bad(mistake.message) }
        if let name = formula.names.sorted().first { throw bad("no \"\(name)\" here: a setting in a set is one number, made of numbers, \(Formula.constants.keys.sorted().joined(separator: ", ")) and the functions. What changes goes in the motion's file") }
        value = formula.value([:])
        guard value.isFinite else { throw bad("\"\(text)\" isn't a number") }
    }
    /// As the number it is, by which an image is found again.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}
