import Foundation

public struct LyricLine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let time: TimeInterval?
    public let text: String

    public init(id: Int, time: TimeInterval?, text: String) {
        self.id = id
        self.time = time
        self.text = text
    }
}

public struct LyricsDocument: Equatable, Sendable {
    public let title: String
    public let artist: String
    public let lines: [LyricLine]
    public let isSynced: Bool

    public init(title: String, artist: String, lines: [LyricLine], isSynced: Bool) {
        self.title = title
        self.artist = artist
        self.lines = lines
        self.isSynced = isSynced
    }

    /// Returns the index of the currently active lyric line for `currentTime` (with optional offset).
    public func activeLineIndex(at currentTime: TimeInterval, offset: TimeInterval = 0) -> Int? {
        guard isSynced, !lines.isEmpty else { return nil }
        let adjusted = currentTime + offset
        var activeIdx: Int?
        for (idx, line) in lines.enumerated() {
            guard let t = line.time else { continue }
            if t <= adjusted {
                activeIdx = idx
            } else {
                break
            }
        }
        return activeIdx
    }
}

public enum LRCParser {
    /// Parses standard LRC synced lyrics (`[mm:ss.xx]` or `[mm:ss.xxx]`, including multiple tags per line).
    public static func parseSynced(_ raw: String) -> [LyricLine] {
        let tagRegex = /\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]/
        var entries: [(time: TimeInterval, text: String)] = []

        for rawLine in raw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let matches = trimmed.matches(of: tagRegex)
            guard !matches.isEmpty else { continue }

            let lyricText = trimmed
                .replacing(tagRegex, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyricText.isEmpty else { continue }

            for match in matches {
                let mins = Double(match.1) ?? 0
                let secs = Double(match.2) ?? 0
                let fracStr = match.3.map(String.init) ?? ""
                let frac: Double
                switch fracStr.count {
                case 1: frac = (Double(fracStr) ?? 0) / 10.0
                case 2: frac = (Double(fracStr) ?? 0) / 100.0
                case 3: frac = (Double(fracStr) ?? 0) / 1000.0
                default: frac = 0
                }
                entries.append((time: mins * 60.0 + secs + frac, text: lyricText))
            }
        }

        entries.sort { $0.time < $1.time }
        return entries.enumerated().map { idx, entry in
            LyricLine(id: idx, time: entry.time, text: entry.text)
        }
    }

    /// Parses plain (unsynced) lyrics text into clean lines.
    public static func parsePlain(_ raw: String) -> [LyricLine] {
        raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { idx, text in
                LyricLine(id: idx, time: nil, text: text)
            }
    }

    /// Auto-detects synced LRC vs plain text and builds a `LyricsDocument`.
    public static func parseAuto(title: String, artist: String = "", raw: String) -> LyricsDocument {
        let synced = parseSynced(raw)
        if !synced.isEmpty {
            return LyricsDocument(title: title, artist: artist, lines: synced, isSynced: true)
        }
        return LyricsDocument(title: title, artist: artist, lines: parsePlain(raw), isSynced: false)
    }

    /// Extracts a cleaned `(artist, title)` pair when a filename uses `"Artist - Title"` format.
    public static func splitArtistAndTitle(from raw: String) -> (artist: String?, title: String) {
        let stripped = stripBracketedMetadata(raw)
        let separators = [" - ", " — ", " – "]
        for sep in separators {
            if let range = stripped.range(of: sep) {
                let left = cleanNoiseTokens(String(stripped[..<range.lowerBound]))
                let right = cleanNoiseTokens(String(stripped[range.upperBound...]))
                if !left.isEmpty && !right.isEmpty {
                    return (artist: left, title: right)
                }
            }
        }
        return (artist: nil, title: cleanNoiseTokens(stripped))
    }

    /// Smartly cleans karaoke/stem-separator noise (e.g. `(Mel-RoFormer by Gabox flowers v10)`,
    /// `(Instrumental)`, `[Official MV]`, `纯伴奏`) from a backing track filename for LRCLIB search.
    public static func cleanTrackQuery(from filename: String) -> String {
        let stripped = stripBracketedMetadata(filename)
        let cleaned = cleanNoiseTokens(stripped)
        return cleaned.isEmpty ? filename : cleaned
    }

    private static func stripBracketedMetadata(_ input: String) -> String {
        var s = input
        // Remove all (...), [...], 【...】, （...） metadata segments (stem models, remixes, MV tags, etc.)
        let bracketPatterns = [
            /\([^)]*\)/,
            /\[[^\]]*\]/,
            /【[^】]*】/,
            /（[^）]*）/
        ]
        for pattern in bracketPatterns {
            s = s.replacing(pattern, with: " ")
        }
        return s
    }

    private static func cleanNoiseTokens(_ input: String) -> String {
        var s = input
        let stripTokens = [
            "纯伴奏", "伴奏", "消音", "原版伴奏", "高音质", "无损",
            "ktv版", "ktv", "karaoke", "instrumental", "off vocal",
            "no vocals", "backing track", "official audio", "official video",
            "official mv", "lyric video", "lyrics"
        ]
        for token in stripTokens {
            s = s.replacingOccurrences(of: token, with: " ", options: .caseInsensitive)
        }
        s = s.replacingOccurrences(of: "_", with: " ")
        s = s.replacingOccurrences(of: "-", with: " ")
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
