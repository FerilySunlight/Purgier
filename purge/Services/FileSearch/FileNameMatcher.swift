import Foundation

/// Decides whether a file matches what was typed.
///
/// Words separated by spaces must all match, in any order, and quotes keep a
/// space inside a word. `*` and `?` make a word a pattern for the whole name.
/// A word with a slash in it is looked for in the path.
nonisolated struct FileNameMatcher: @unchecked Sendable {
    private enum Term {
        case bytes([UInt8])
        /// Compared as text, since "й" can be stored as one character or as two.
        case text(String)
        case glob([Character])
    }

    private let terms: [(term: Term, usesPath: Bool)]
    private let regex: NSRegularExpression?
    private let matchesCase: Bool
    private let matchesPath: Bool

    /// Nil when the regular expression isn't valid.
    init?(_ query: FileSearchQuery) {
        matchesCase = query.matchesCase
        matchesPath = query.matchesPath
        let text = query.text.trimmingCharacters(in: .whitespaces)
        if query.usesRegex, !text.isEmpty {
            let options: NSRegularExpression.Options = query.matchesCase ? [] : [.caseInsensitive]
            guard let regex = try? NSRegularExpression(pattern: text.precomposedStringWithCanonicalMapping, options: options) else { return nil }
            self.regex = regex
            terms = []
            return
        }
        regex = nil
        terms = Self.words(text).map { word in
            let folded = Self.fold(word, matchesCase: query.matchesCase)
            let usesPath = query.matchesPath || word.contains("/")
            if word.contains("*") || word.contains("?") { return (.glob(Array(folded)), usesPath) }
            return (folded.utf8.allSatisfy { $0 < 0x80 } ? .bytes(Array(folded.utf8)) : .text(folded), usesPath)
        }
    }

    static func words(_ text: String) -> [String] {
        var words: [String] = [], word = "", isQuoted = false
        for character in text {
            if character == "\"" {
                isQuoted.toggle()
            } else if character == " ", !isQuoted {
                if !word.isEmpty { words.append(word) }
                word = ""
            } else {
                word.append(character)
            }
        }
        if !word.isEmpty { words.append(word) }
        return words
    }

    private static func fold(_ text: String, matchesCase: Bool) -> String {
        let composed = text.precomposedStringWithCanonicalMapping
        return matchesCase ? composed : composed.lowercased()
    }

    @inline(__always)
    static func lower(_ byte: UInt8) -> UInt8 {
        byte >= 65 && byte <= 90 ? byte + 32 : byte
    }

    func matches(_ id: FileIndex.ID, in view: FileIndexView, scratch: inout [UInt8]) -> Bool {
        if let regex {
            let text: String
            if matchesPath {
                scratch.removeAll(keepingCapacity: true)
                view.appendPath(id, to: &scratch)
                text = String(decoding: scratch, as: UTF8.self)
            } else {
                text = String(decoding: view.name(id), as: UTF8.self)
            }
            let composed = text.precomposedStringWithCanonicalMapping
            return regex.firstMatch(in: composed, range: NSRange(composed.startIndex..., in: composed)) != nil
        }
        var hasPath = false
        for (term, usesPath) in terms {
            if usesPath {
                if !hasPath {
                    scratch.removeAll(keepingCapacity: true)
                    view.appendPath(id, to: &scratch)
                    hasPath = true
                }
                guard scratch.withUnsafeBufferPointer({ matches(term, $0) }) else { return false }
            } else {
                guard matches(term, view.name(id)) else { return false }
            }
        }
        return true
    }

    private func matches(_ term: Term, _ name: UnsafeBufferPointer<UInt8>) -> Bool {
        switch term {
        case .bytes(let word):
            return word.withUnsafeBufferPointer { contains($0, in: name) }
        case .text(let word):
            // Most names are plain ASCII and can't hold such a word.
            guard name.contains(where: { $0 >= 0x80 }) else { return false }
            return Self.fold(String(decoding: name, as: UTF8.self), matchesCase: matchesCase).contains(word)
        case .glob(let pattern):
            return Self.glob(pattern, Array(Self.fold(String(decoding: name, as: UTF8.self), matchesCase: matchesCase)))
        }
    }

    private func contains(_ word: UnsafeBufferPointer<UInt8>, in name: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let first = word.first else { return true }
        guard name.count >= word.count else { return false }
        for start in 0 ... name.count - word.count {
            guard (matchesCase ? name[start] : Self.lower(name[start])) == first else { continue }
            var i = 1
            while i < word.count, (matchesCase ? name[start + i] : Self.lower(name[start + i])) == word[i] { i += 1 }
            if i == word.count { return true }
        }
        return false
    }

    /// `*` stands for any text and `?` for one character.
    static func glob(_ pattern: [Character], _ text: [Character]) -> Bool {
        var p = 0, t = 0, star = -1, mark = 0
        while t < text.count {
            if p < pattern.count, pattern[p] == "*" {
                star = p; mark = t; p += 1
            } else if p < pattern.count, pattern[p] == "?" || pattern[p] == text[t] {
                p += 1; t += 1
            } else if star >= 0 {
                p = star + 1; mark += 1; t = mark
            } else {
                return false
            }
        }
        while p < pattern.count, pattern[p] == "*" { p += 1 }
        return p == pattern.count
    }
}
