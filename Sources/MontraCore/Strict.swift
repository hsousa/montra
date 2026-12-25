import Foundation

/// Reads the JSON people and agents write: every mistake is an error naming the file, the field and the fix.
public enum Strict {
    /// - prefix: where the data sits in the file, when it is a part of it.
    /// - unknown: gets every unknown field, and reading goes on. Without it, the first one is thrown.
    public static func decode<T: Codable>(_ type: T.Type, from data: Data, file: String, prefix: String? = nil,
                                          unknown: ((MontraError) -> Void)? = nil) throws -> T {
        func bad(_ message: String, _ field: String?, _ fix: String) -> MontraError {
            let place = [prefix, field].compactMap { $0 }.joined(separator: ".")
            return MontraError(.badConfig, message, file: file, field: place.isEmpty ? nil : place, fix: fix)
        }
        func path(_ keys: [any CodingKey]) -> String {
            keys.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        }
        let value: T
        do {
            value = try JSON.decoder().decode(T.self, from: data)
        } catch let DecodingError.keyNotFound(key, context) {
            throw bad("missing field", path(context.codingPath + [key]), "Add \"\(key.stringValue)\".")
        } catch let DecodingError.typeMismatch(type, context) {
            throw bad("wrong type, expected \(type)", path(context.codingPath), "Change the value to match the schema.")
        } catch let DecodingError.valueNotFound(type, context) {
            throw bad("null, expected \(type)", path(context.codingPath), "Give it a value.")
        } catch let DecodingError.dataCorrupted(context) {
            let detail = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            throw bad(detail ?? context.debugDescription, context.codingPath.isEmpty ? nil : path(context.codingPath),
                      "Correct the value; the files in schema/ list what is allowed.")
        }
        // A misspelt field would otherwise be ignored: every key must survive a round trip.
        let given = try JSONSerialization.jsonObject(with: data)
        let known = try JSONSerialization.jsonObject(with: JSON.encoder().encode(value))
        for field in unknownKeys(given, known, []) {
            let error = bad("unknown field", field, "Remove it or correct its spelling.")
            guard let unknown else { throw error }
            unknown(error)
        }
        return value
    }

    private static func unknownKeys(_ given: Any, _ known: Any, _ path: [String]) -> [String] {
        if let given = given as? [String: Any], let known = known as? [String: Any] {
            return given.sorted { $0.key < $1.key }.filter { !($0.value is NSNull) }.flatMap { key, value in
                known[key].map { unknownKeys(value, $0, path + [key]) } ?? [(path + [key]).joined(separator: ".")]
            }
        }
        if let given = given as? [Any], let known = known as? [Any] {
            return zip(given, known).enumerated().flatMap { unknownKeys($1.0, $1.1, path + [String($0)]) }
        }
        return []
    }
}
