import AppKit
import Foundation
import Observation
import os
import SingLiteCore

struct LRCLibTrack: Identifiable, Decodable, Equatable, Sendable {
    let id: Int
    let trackName: String?
    let artistName: String?
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?

    var displayTitle: String {
        let t = trackName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? "未知曲目" : t
    }

    var displayArtist: String {
        artistName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var hasSynced: Bool {
        guard let syncedLyrics else { return false }
        return !syncedLyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasAnyLyrics: Bool {
        if hasSynced { return true }
        guard let plainLyrics else { return false }
        return !plainLyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

@Observable
final class LyricsController {
    private static let logger = Logger(subsystem: "com.singlite.app", category: "LyricsController")

    var searchQuery: String = ""
    var searchResults: [LRCLibTrack] = []
    var isSearching = false
    var showingResults = false
    var errorMessage: String?

    var activeDocument: LyricsDocument?
    /// Manual sync offset in seconds (useful if a karaoke intro is slightly longer/shorter than studio version).
    var timeOffsetSeconds: Double = 0.0
    /// Toggle between live auto-scrolling synced mode and free manual-scroll lyric sheet mode.
    var autoScrollEnabled = true

    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var lastAutoMatchedTrackName: String?

    /// Silently matches and loads the best duration-aligned synced lyrics in the background when a backing track is imported.
    func autoMatchForBackingTrack(named filename: String, duration: TimeInterval) {
        guard filename != lastAutoMatchedTrackName else { return }
        lastAutoMatchedTrackName = filename

        let parsed = LRCParser.splitArtistAndTitle(from: filename)
        let cleaned = LRCParser.cleanTrackQuery(from: filename)
        guard !cleaned.isEmpty else { return }
        searchQuery = cleaned

        searchTask?.cancel()
        searchTask = Task {
            await performSearch(
                query: cleaned,
                parsedArtist: parsed.artist,
                parsedTitle: parsed.title,
                targetDuration: duration > 1 ? duration : nil,
                autoSelectSilent: true
            )
        }
    }

    func searchForBackingTrack(named filename: String, duration: TimeInterval? = nil) {
        lastAutoMatchedTrackName = filename
        let parsed = LRCParser.splitArtistAndTitle(from: filename)
        let cleaned = LRCParser.cleanTrackQuery(from: filename)
        searchQuery = cleaned
        searchTask?.cancel()
        searchTask = Task {
            await performSearch(
                query: cleaned,
                parsedArtist: parsed.artist,
                parsedTitle: parsed.title,
                targetDuration: duration,
                autoSelectSilent: false
            )
        }
    }

    func search(query rawQuery: String? = nil) {
        let raw = (rawQuery ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let parsed = LRCParser.splitArtistAndTitle(from: raw)
        let cleaned = LRCParser.cleanTrackQuery(from: raw)
        let effectiveQuery = cleaned.isEmpty ? raw : cleaned
        searchQuery = effectiveQuery

        searchTask?.cancel()
        searchTask = Task {
            await performSearch(
                query: effectiveQuery,
                parsedArtist: parsed.artist,
                parsedTitle: parsed.title,
                targetDuration: nil,
                autoSelectSilent: false
            )
        }
    }

    func selectResult(_ track: LRCLibTrack) {
        timeOffsetSeconds = 0.0
        if let synced = track.syncedLyrics, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lines = LRCParser.parseSynced(synced)
            if !lines.isEmpty {
                activeDocument = LyricsDocument(
                    title: track.displayTitle,
                    artist: track.displayArtist,
                    lines: lines,
                    isSynced: true
                )
                showingResults = false
                return
            }
        }
        if let plain = track.plainLyrics, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            activeDocument = LyricsDocument(
                title: track.displayTitle,
                artist: track.displayArtist,
                lines: LRCParser.parsePlain(plain),
                isSynced: false
            )
            showingResults = false
        }
    }

    func importLRCFile(from url: URL) {
        errorMessage = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let raw = try String(contentsOf: url, encoding: .utf8)
            let title = url.deletingPathExtension().lastPathComponent
            let doc = LRCParser.parseAuto(title: title, raw: raw)
            guard !doc.lines.isEmpty else {
                errorMessage = "歌词文件内容为空"
                return
            }
            activeDocument = doc
            timeOffsetSeconds = 0.0
            showingResults = false
        } catch {
            errorMessage = "读取歌词文件失败：\(error.localizedDescription)"
        }
    }

    func applyManualLyrics(title: String, rawText: String) {
        let doc = LRCParser.parseAuto(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "手动歌词" : title,
            raw: rawText
        )
        guard !doc.lines.isEmpty else { return }
        activeDocument = doc
        timeOffsetSeconds = 0.0
        showingResults = false
        errorMessage = nil
    }

    func nudgeOffset(by delta: Double) {
        timeOffsetSeconds = min(max(timeOffsetSeconds + delta, -30.0), 30.0)
    }

    func resetOffset() {
        timeOffsetSeconds = 0.0
    }

    func clearLyrics() {
        activeDocument = nil
        searchResults = []
        showingResults = false
        timeOffsetSeconds = 0.0
        errorMessage = nil
    }

    func pasteFromClipboard(defaultTitle: String) -> Bool {
        guard let raw = NSPasteboard.general.string(forType: .string),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "剪贴板里还没有文字，请先复制歌词"
            return false
        }
        applyManualLyrics(title: defaultTitle, rawText: raw)
        return true
    }

    func webSearchURL(for fallbackQuery: String? = nil) -> URL? {
        let raw = (fallbackQuery ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let hasCJK = raw.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let q = hasCJK ? "\(raw) 歌词" : "\(raw) lyrics"
        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: q)]
        return components?.url
    }

    // MARK: - Multi-Tier Search (LRCLIB Full -> LRCLIB Title Retry -> lyrics.ovh Fallback)

    private func performSearch(
        query: String,
        parsedArtist: String?,
        parsedTitle: String,
        targetDuration: TimeInterval?,
        autoSelectSilent: Bool
    ) async {
        isSearching = true
        if !autoSelectSilent {
            errorMessage = nil
        }
        defer { isSearching = false }

        do {
            // Tier 1a: LRCLIB full cleaned query
            var usable = try await queryLRCLIB(q: query, targetDuration: targetDuration)
            guard !Task.isCancelled else { return }

            // Tier 1b: If 0 results and we have a distinct title, retry LRCLIB with title only!
            if usable.isEmpty, !parsedTitle.isEmpty, parsedTitle.caseInsensitiveCompare(query) != .orderedSame {
                Self.logger.info("LRCLIB full query empty; retrying with title '\(parsedTitle, privacy: .public)'")
                usable = try await queryLRCLIB(q: parsedTitle, targetDuration: targetDuration)
                guard !Task.isCancelled else { return }
            }

            if !usable.isEmpty {
                searchResults = usable
                errorMessage = nil
                if autoSelectSilent || usable.count == 1 {
                    selectResult(usable[0])
                } else {
                    showingResults = true
                }
                return
            }

            // Tier 2: Free plain-lyrics fallback via lyrics.ovh when artist & title are known
            if let artist = parsedArtist, !artist.isEmpty, !parsedTitle.isEmpty {
                if let ovhLyrics = await queryLyricsOVH(artist: artist, title: parsedTitle) {
                    guard !Task.isCancelled else { return }
                    let doc = LyricsDocument(
                        title: parsedTitle,
                        artist: artist,
                        lines: LRCParser.parsePlain(ovhLyrics),
                        isSynced: false
                    )
                    if !doc.lines.isEmpty {
                        activeDocument = doc
                        timeOffsetSeconds = 0.0
                        showingResults = false
                        searchResults = []
                        errorMessage = nil
                        Self.logger.info("Loaded plain lyrics fallback from lyrics.ovh")
                        return
                    }
                }
            }

            // Tier 3: Offer 1-click web search & clipboard paste (stay quiet if background prefetch)
            if !autoSelectSilent {
                searchResults = []
                showingResults = false
                errorMessage = "未搜到「\(query)」的在线歌词，可去网上复制后一键粘贴"
            }
        } catch {
            guard !Task.isCancelled else { return }
            if !autoSelectSilent {
                errorMessage = "搜索歌词失败：\(error.localizedDescription)"
            }
            Self.logger.error("LRCLIB search failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func queryLRCLIB(q: String, targetDuration: TimeInterval?) async throws -> [LRCLibTrack] {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let url = components?.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("SingLite/3.3 (https://singlite.local)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "com.singlite.lyrics", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }

        let decoded = try JSONDecoder().decode([LRCLibTrack].self, from: data)
        return decoded
            .filter(\.hasAnyLyrics)
            .sorted { lhs, rhs in
                if lhs.hasSynced != rhs.hasSynced { return lhs.hasSynced }
                if let targetDuration, targetDuration > 1,
                   let ld = lhs.duration, let rd = rhs.duration {
                    let lDiff = abs(ld - targetDuration)
                    let rDiff = abs(rd - targetDuration)
                    if abs(lDiff - rDiff) > 1.5 {
                        return lDiff < rDiff
                    }
                }
                return false
            }
    }

    private func queryLyricsOVH(artist: String, title: String) async -> String? {
        struct OVHResponse: Decodable {
            let lyrics: String?
        }
        guard let encodedArtist = artist.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let encodedTitle = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.lyrics.ovh/v1/\(encodedArtist)/\(encodedTitle)") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 4.5
        request.setValue("SingLite/3.1", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(OVHResponse.self, from: data)
            let trimmed = decoded.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        } catch {
            return nil
        }
    }
}
