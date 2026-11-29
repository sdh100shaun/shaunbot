import Foundation

/// Shared byte-formatting helpers used by the UI and the log.
enum HexFormatter {

    /// "AA 01 FF"
    static func spaced(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// "AA01FF"
    static func compact(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    /// Printable ASCII with "." substituted for control/non-ASCII bytes.
    static func ascii(_ data: Data) -> String {
        String(data.map { byte in
            (byte >= 0x20 && byte < 0x7F) ? Character(UnicodeScalar(byte)) : "."
        })
    }

    /// Parses a user-entered hex string into bytes.
    ///
    /// Accepts space-, comma- or colon-separated bytes, an optional `0x`
    /// prefix per byte, and unseparated even-length runs ("AA01FF").
    ///
    /// - Returns: the parsed bytes, or `nil` with a human-readable reason.
    static func parse(_ input: String) -> Result<[UInt8], ParseError> {
        let cleaned = input
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: ":", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty else { return .failure(.empty) }

        let tokens = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)

        // Unseparated run, e.g. "AA01FF"
        if tokens.count == 1, tokens[0].count > 2 {
            let run = tokens[0]
            guard run.count % 2 == 0 else { return .failure(.oddLengthRun) }
            var bytes: [UInt8] = []
            var index = run.startIndex
            while index < run.endIndex {
                let next = run.index(index, offsetBy: 2)
                guard let byte = UInt8(run[index..<next], radix: 16) else {
                    return .failure(.invalidToken(String(run[index..<next])))
                }
                bytes.append(byte)
                index = next
            }
            return .success(bytes)
        }

        var bytes: [UInt8] = []
        for token in tokens {
            guard token.count <= 2, let byte = UInt8(token, radix: 16) else {
                return .failure(.invalidToken(token))
            }
            bytes.append(byte)
        }
        return .success(bytes)
    }

    enum ParseError: LocalizedError, Equatable {
        case empty
        case oddLengthRun
        case invalidToken(String)

        var errorDescription: String? {
            switch self {
            case .empty:
                return "Enter at least one hex byte."
            case .oddLengthRun:
                return "An unseparated hex run needs an even number of digits."
            case .invalidToken(let token):
                return "'\(token)' is not a hex byte (00–FF)."
            }
        }
    }
}
