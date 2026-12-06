import Foundation

// MARK: - MediaType

/// Media type of a downloaded item (audio or video).
enum MediaType: String, Codable, Sendable, Equatable, CaseIterable {
    case audio
    case video
}

// MARK: - DownloadedPlaylistRef

/// Lightweight playlist reference stored on a `DownloadedSong` for offline playlist grouping.
struct DownloadedPlaylistRef: Codable, Hashable, Sendable, Identifiable {
    let id: String
    var title: String
    var artworkPath: String?

    init(id: String, title: String, artworkPath: String? = nil) {
        self.id = id
        self.title = title
        self.artworkPath = artworkPath
    }
}

// MARK: - DownloadedSong

/// Represents a locally saved offline track or video with its metadata index.
struct DownloadedSong: Identifiable, Codable, Hashable, Sendable {
    let id: String // videoId
    let videoId: String
    let title: String
    let artists: [Artist]
    let albumTitle: String?
    let duration: TimeInterval?
    let artworkPath: String? // relative to downloads folder
    let localRelativePath: String // relative to downloads folder
    let fileSize: Int64?
    let downloadDate: Date
    let audioFormat: String
    var likeStatus: LikeStatus?
    var mediaType: MediaType
    var playlistId: String?
    var playlistTitle: String?
    var playlists: [DownloadedPlaylistRef]

    /// Canonicalizes YouTube Music playlist IDs so `VLLM` / `LM` and `VLPL...` / `PL...`
    /// resolve to the same playlist instead of creating duplicate groups.
    static func canonicalPlaylistId(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("VL"), trimmed.count > 2 else { return trimmed }
        return String(trimmed.dropFirst(2))
    }

    init(
        id: String,
        videoId: String,
        title: String,
        artists: [Artist],
        albumTitle: String?,
        duration: TimeInterval?,
        artworkPath: String?,
        localRelativePath: String,
        fileSize: Int64?,
        downloadDate: Date,
        audioFormat: String,
        likeStatus: LikeStatus? = nil,
        mediaType: MediaType = .audio,
        playlistId: String? = nil,
        playlistTitle: String? = nil,
        playlists: [DownloadedPlaylistRef]? = nil
    ) {
        self.id = id
        self.videoId = videoId
        self.title = title
        self.artists = artists
        self.albumTitle = albumTitle
        self.duration = duration
        self.artworkPath = artworkPath
        self.localRelativePath = localRelativePath
        self.fileSize = fileSize
        self.downloadDate = downloadDate
        self.audioFormat = audioFormat
        self.likeStatus = likeStatus
        self.mediaType = mediaType
        if let playlists {
            let deduped = Self.deduplicatePlaylists(playlists)
            self.playlists = deduped
            self.playlistId = deduped.first?.id ?? playlistId.map(Self.canonicalPlaylistId)
            self.playlistTitle = deduped.first?.title ?? playlistTitle
        } else if let playlistId, !playlistId.isEmpty {
            let canonicalId = Self.canonicalPlaylistId(playlistId)
            let title = (playlistTitle?.isEmpty == false ? playlistTitle : nil) ?? ""
            self.playlists = [DownloadedPlaylistRef(id: canonicalId, title: title)]
            self.playlistId = canonicalId
            self.playlistTitle = playlistTitle
        } else {
            self.playlists = []
            self.playlistId = nil
            self.playlistTitle = playlistTitle
        }
    }

    /// Returns `true` if this song belongs to the given playlist (canonicalized).
    func belongsToPlaylist(id: String) -> Bool {
        let canonicalId = Self.canonicalPlaylistId(id)
        guard !canonicalId.isEmpty else { return false }
        if self.playlists.contains(where: { Self.canonicalPlaylistId($0.id) == canonicalId }) {
            return true
        }
        if let playlistId = self.playlistId {
            return Self.canonicalPlaylistId(playlistId) == canonicalId
        }
        return false
    }

    /// Deduplicates playlist references by canonical ID, preferring non-placeholder titles and non-nil artwork paths.
    private static func deduplicatePlaylists(_ refs: [DownloadedPlaylistRef]) -> [DownloadedPlaylistRef] {
        var deduped: [DownloadedPlaylistRef] = []
        for ref in refs {
            let canonicalId = Self.canonicalPlaylistId(ref.id)
            guard !canonicalId.isEmpty else { continue }
            if let idx = deduped.firstIndex(where: { $0.id == canonicalId }) {
                let trimmed = ref.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed != "Unknown Playlist" {
                    deduped[idx].title = trimmed
                }
                if deduped[idx].artworkPath == nil, let artworkPath = ref.artworkPath, !artworkPath.isEmpty {
                    deduped[idx].artworkPath = artworkPath
                }
            } else {
                deduped.append(DownloadedPlaylistRef(
                    id: canonicalId,
                    title: ref.title,
                    artworkPath: ref.artworkPath
                ))
            }
        }
        return deduped
    }

    /// Adds or updates a playlist membership on this downloaded song. Returns `true` if modified.
    @discardableResult
    mutating func addPlaylistMembership(id: String, title: String, artworkPath: String? = nil) -> Bool {
        let canonicalId = Self.canonicalPlaylistId(id)
        guard !canonicalId.isEmpty else { return false }
        let normalizedArtwork = (artworkPath?.isEmpty == false) ? artworkPath : nil
        if let idx = self.playlists.firstIndex(where: { Self.canonicalPlaylistId($0.id) == canonicalId }) {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let isBetterTitle = !trimmed.isEmpty && trimmed != "Unknown Playlist"
            let currentIsPlaceholder = self.playlists[idx].title.isEmpty || self.playlists[idx].title == "Unknown Playlist"
            var changed = false
            if self.playlists[idx].id != canonicalId {
                self.playlists[idx] = DownloadedPlaylistRef(
                    id: canonicalId,
                    title: self.playlists[idx].title,
                    artworkPath: self.playlists[idx].artworkPath
                )
                changed = true
            }
            let targetTitle = isBetterTitle ? trimmed : title
            if self.playlists[idx].title != targetTitle, isBetterTitle || currentIsPlaceholder {
                self.playlists[idx].title = targetTitle
                if idx == 0 {
                    self.playlistTitle = targetTitle
                }
                changed = true
            }
            if let normalizedArtwork, self.playlists[idx].artworkPath != normalizedArtwork {
                self.playlists[idx].artworkPath = normalizedArtwork
                changed = true
            }
            return changed
        }
        self.playlists.append(DownloadedPlaylistRef(
            id: canonicalId,
            title: title,
            artworkPath: normalizedArtwork
        ))
        if self.playlistId == nil {
            self.playlistId = canonicalId
            self.playlistTitle = title
        }
        return true
    }

    /// Removes a playlist membership from this downloaded song. Returns `true` if modified.
    @discardableResult
    mutating func removePlaylistMembership(id: String) -> Bool {
        let canonicalId = Self.canonicalPlaylistId(id)
        let before = self.playlists.count
        self.playlists.removeAll { Self.canonicalPlaylistId($0.id) == canonicalId }
        let removed = self.playlists.count != before
        if removed || self.playlistId.map(Self.canonicalPlaylistId) == canonicalId {
            self.playlistId = self.playlists.first?.id
            self.playlistTitle = self.playlists.first?.title
            return true
        }
        return false
    }

    enum CodingKeys: String, CodingKey {
        case id
        case videoId
        case title
        case artists
        case albumTitle
        case duration
        case artworkPath
        case localRelativePath
        case fileSize
        case downloadDate
        case audioFormat
        case likeStatus
        case mediaType
        case playlistId
        case playlistTitle
        case playlists
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.videoId = try container.decode(String.self, forKey: .videoId)
        self.title = try container.decode(String.self, forKey: .title)
        self.artists = try container.decode([Artist].self, forKey: .artists)
        self.albumTitle = try container.decodeIfPresent(String.self, forKey: .albumTitle)
        self.duration = try container.decodeIfPresent(TimeInterval.self, forKey: .duration)
        self.artworkPath = try container.decodeIfPresent(String.self, forKey: .artworkPath)
        self.localRelativePath = try container.decode(String.self, forKey: .localRelativePath)
        self.fileSize = try container.decodeIfPresent(Int64.self, forKey: .fileSize)
        self.downloadDate = try container.decode(Date.self, forKey: .downloadDate)
        self.audioFormat = try container.decode(String.self, forKey: .audioFormat)
        self.likeStatus = try container.decodeIfPresent(LikeStatus.self, forKey: .likeStatus)
        self.mediaType = try container.decodeIfPresent(MediaType.self, forKey: .mediaType) ?? .audio
        let decodedPlaylistId = try container.decodeIfPresent(String.self, forKey: .playlistId)
            .map(Self.canonicalPlaylistId)
        let decodedPlaylistTitle = try container.decodeIfPresent(String.self, forKey: .playlistTitle)
        if let decodedPlaylists = try container.decodeIfPresent([DownloadedPlaylistRef].self, forKey: .playlists) {
            let deduped = Self.deduplicatePlaylists(decodedPlaylists)
            self.playlists = deduped
            self.playlistId = deduped.first?.id ?? decodedPlaylistId
            self.playlistTitle = deduped.first?.title ?? decodedPlaylistTitle
        } else if let decodedPlaylistId, !decodedPlaylistId.isEmpty {
            let title = decodedPlaylistTitle ?? ""
            self.playlists = [DownloadedPlaylistRef(id: decodedPlaylistId, title: title)]
            self.playlistId = decodedPlaylistId
            self.playlistTitle = decodedPlaylistTitle
        } else {
            self.playlists = []
            self.playlistId = nil
            self.playlistTitle = decodedPlaylistTitle
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.id, forKey: .id)
        try container.encode(self.videoId, forKey: .videoId)
        try container.encode(self.title, forKey: .title)
        try container.encode(self.artists, forKey: .artists)
        try container.encodeIfPresent(self.albumTitle, forKey: .albumTitle)
        try container.encodeIfPresent(self.duration, forKey: .duration)
        try container.encodeIfPresent(self.artworkPath, forKey: .artworkPath)
        try container.encode(self.localRelativePath, forKey: .localRelativePath)
        try container.encodeIfPresent(self.fileSize, forKey: .fileSize)
        try container.encode(self.downloadDate, forKey: .downloadDate)
        try container.encode(self.audioFormat, forKey: .audioFormat)
        try container.encodeIfPresent(self.likeStatus, forKey: .likeStatus)
        try container.encode(self.mediaType, forKey: .mediaType)
        try container.encodeIfPresent(self.playlistId, forKey: .playlistId)
        try container.encodeIfPresent(self.playlistTitle, forKey: .playlistTitle)
        if !self.playlists.isEmpty {
            try container.encode(self.playlists, forKey: .playlists)
        }
    }

    var artistsDisplay: String {
        self.artists.map(\.name).joined(separator: ", ")
    }

    /// Converts this downloaded song record to the app's `Song` model.
    func toSong(baseDirectory: URL) -> Song {
        let artworkURL = self.artworkPath.map { baseDirectory.appendingPathComponent($0) }

        return Song(
            id: self.videoId,
            title: self.title,
            artists: self.artists,
            album: self.albumTitle.map {
                Album(
                    id: "",
                    title: $0,
                    artists: self.artists,
                    thumbnailURL: artworkURL,
                    year: nil,
                    trackCount: nil
                )
            },
            duration: self.duration,
            thumbnailURL: artworkURL,
            videoId: self.videoId,
            isPlayable: true,
            likeStatus: self.likeStatus
        )
    }

    /// Returns the absolute local media file URL given the base downloads directory.
    func fileURL(baseDirectory: URL) -> URL {
        baseDirectory.appendingPathComponent(self.localRelativePath)
    }
}
