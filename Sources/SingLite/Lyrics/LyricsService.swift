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

    @ObservationIgnored private var searchTask: Task<Void, Never>?

    func search(query rawQuery: String? = nil) {
        let q = (rawQuery ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchQuery = q

        searchTask?.cancel()
        searchTask = Task {
            await performSearch(query: q)
        }
    }

    func searchForBackingTrack(named filename: String) {
        let cleaned = LRCParser.cleanTrackQuery(from: filename)
        search(query: cleaned)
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

    // MARK: - LRCLIB Network Request

    private func performSearch(query: String) async {
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }

        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else {
            errorMessage = "搜索关键词无效"
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("SingLite/3.1 (https://singlite.local)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled else { return }

            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                errorMessage = "LRCLIB 服务返回错误 (HTTP \(http.statusCode))"
                return
            }

            let decoded = try JSONDecoder().decode([LRCLibTrack].self, from: data)
            // Keep tracks with actual lyrics and prioritize synced LRC results first
            let usable = decoded
                .filter(\.hasAnyLyrics)
                .sorted { lhs, rhs in
                    if lhs.hasSynced != rhs.hasSynced { return lhs.hasSynced }
                    return false
                }

            searchResults = usable
            showingResults = true

            if usable.isEmpty {
                errorMessage = "未搜到「\(query)」的歌词，可以换个关键词或手动粘贴歌词"
            } else if usable.count == 1 {
                selectResult(usable[0])
            }
            Self.logger.info("LRCLIB search '\(query, privacy: .public)' returned \(usable.count) usable results")
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = "搜索歌词失败：\(error.localizedDescription)"
            Self.logger.error("LRCLIB search failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
