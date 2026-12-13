// TextPostProcessor.swift — cleanup and dictionary replacements applied to every transcript.

import Foundation

struct TextPostProcessor {
    let dictionary: [DictionaryEntry]
    private let rules: [(NSRegularExpression, String)]

    init(dictionary: [DictionaryEntry]) {
        self.dictionary = dictionary
        var rules: [(NSRegularExpression, String)] = []
        rules.reserveCapacity(dictionary.count)
        for entry in dictionary {
            let spoken = entry.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !spoken.isEmpty else { continue }
            // Word boundaries as lookarounds so entries that start/end with punctuation ("C++") still match.
            let pattern = "(?<![\\p{L}\\p{N}_])" + NSRegularExpression.escapedPattern(for: spoken) + "(?![\\p{L}\\p{N}_])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                Log.engine.error("Invalid dictionary pattern for entry \(entry.id.uuidString, privacy: .public)")
                continue
            }
            rules.append((regex, NSRegularExpression.escapedTemplate(for: entry.written)))
        }
        self.rules = rules
    }

    /// Trimmed text with every dictionary replacement applied (in dictionary order).
    func process(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return text }
        for (regex, template) in rules {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
