import Foundation

/// The exit codes are part of the interface: a code never changes meaning. 64 is a usage error (ArgumentParser's).
public enum ExitStatus: Int32, Codable, Sendable {
    case success = 0
    case runFailed = 1
    case checkFailed = 2
    case badConfig = 3
    case missing = 4
}

/// An error names what went wrong, where (file and field), and how to fix it.
public struct MontraError: Error, Encodable, Equatable, CustomStringConvertible {
    public var status: ExitStatus
    public var message: String
    public var file: String?
    public var field: String?
    public var fix: String

    public init(_ status: ExitStatus, _ message: String, file: String? = nil, field: String? = nil, fix: String) {
        (self.status, self.message, self.file, self.field, self.fix) = (status, message, file, field, fix)
    }

    public var description: String {
        let place = [file, field].compactMap { $0 }.joined(separator: ": ")
        return (place.isEmpty ? "" : place + ": ") + message + "\n  Fix: " + fix
    }
}

/// Progress goes to stderr, so stdout holds only the result.
public func progress(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

public enum JSON {
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
