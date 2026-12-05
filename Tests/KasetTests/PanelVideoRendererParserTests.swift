import Foundation
import Testing
@testable import KasetPlus

/// Tests for `PanelVideoRendererParser`.
@Suite("PanelVideoRendererParser", .tags(.parser))
struct PanelVideoRendererParserTests {
    @Test("Unwraps direct and wrapped panel renderers")
    func unwrapDirectAndWrapped() {
        let directRenderer: [String: Any] = ["videoId": "vid-direct"]
        let directItem: [String: Any] = ["playlistPanelVideoRenderer": directRenderer]
        #expect(PanelVideoRendererParser.unwrap(directItem)?["videoId"] as? String == "vid-direct")

        let wrappedItem: [String: Any] = [
            "playlistPanelVideoWrapperRenderer": [
                "primaryRenderer": [
                    "playlistPanelVideoRenderer": ["videoId": "vid-wrapped"],
                ],
            ],
        ]
        #expect(PanelVideoRendererParser.unwrap(wrappedItem)?["videoId"] as? String == "vid-wrapped")

        #expect(PanelVideoRendererParser.unwrap(["otherRenderer": [:]]) == nil)
    }

    @Test("Parses song with artists, duration, thumbnail, and explicit badge")
    func parseSongFullMetadata() throws {
        let item: [String: Any] = [
            "playlistPanelVideoRenderer": [
                "videoId": "abc123",
                "title": [
                    "runs": [["text": "Test Track"]],
                ],
                "longBylineText": [
                    "runs": [
                        [
                            "text": "Artist One",
                            "navigationEndpoint": [
                                "browseEndpoint": ["browseId": "UC111"],
                            ],
                        ],
                        ["text": " & "],
                        ["text": "Artist Two"],
                        ["text": " • "],
                        ["text": "Some Album"],
                        ["text": " • "],
                        ["text": "2025"],
                    ],
                ],
                "lengthText": [
                    "runs": [["text": "3:45"]],
                ],
                "thumbnail": [
                    "thumbnails": [
                        ["url": "//lh3.googleusercontent.com/small.jpg"],
                        ["url": "//lh3.googleusercontent.com/large.jpg"],
                    ],
                ],
                "badges": [
                    [
                        "musicInlineBadgeRenderer": [
                            "icon": ["iconType": "MUSIC_EXPLICIT_BADGE"],
                        ],
                    ],
                ],
            ],
        ]

        let song = try #require(PanelVideoRendererParser.parseSong(from: item))
        #expect(song.id == "abc123")
        #expect(song.videoId == "abc123")
        #expect(song.title == "Test Track")
        #expect(song.artists.count == 2)
        #expect(song.artists[0].id == "UC111")
        #expect(song.artists[0].name == "Artist One")
        #expect(song.artists[1].name == "Artist Two")
        #expect(song.artists[1].id == ParsingHelpers.stableId(title: "artist", components: "Artist Two"))
        #expect(song.duration == 225)
        #expect(song.thumbnailURL?.absoluteString == "https://lh3.googleusercontent.com/large.jpg")
        #expect(song.isExplicit == true)
    }

    @Test("Returns nil when videoId is missing and falls back to Unknown title")
    func parseSongMissingVideoIdAndTitle() throws {
        let missingVideoId: [String: Any] = [
            "playlistPanelVideoRenderer": [
                "title": ["runs": [["text": "No ID"]]],
            ],
        ]
        #expect(PanelVideoRendererParser.parseSong(from: missingVideoId) == nil)

        let minimalItem: [String: Any] = [
            "playlistPanelVideoRenderer": [
                "videoId": "min123",
            ],
        ]
        let song = try #require(PanelVideoRendererParser.parseSong(from: minimalItem))
        #expect(song.title == "Unknown")
        #expect(song.artists.isEmpty)
        #expect(song.duration == nil)
        #expect(song.thumbnailURL == nil)
    }
}
