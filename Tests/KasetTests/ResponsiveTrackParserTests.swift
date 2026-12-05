import Foundation
import Testing
@testable import KasetPlus

/// Tests for `ResponsiveTrackParser`.
@Suite("ResponsiveTrackParser", .tags(.parser))
struct ResponsiveTrackParserTests {
    private static func makeTrackOverlay(videoId: String) -> [String: Any] {
        [
            "musicItemThumbnailOverlayRenderer": [
                "content": [
                    "musicPlayButtonRenderer": [
                        "playNavigationEndpoint": [
                            "watchEndpoint": [
                                "videoId": videoId,
                                "watchEndpointMusicSupportedConfigs": [
                                    "watchEndpointMusicConfig": [
                                        "musicVideoType": "MUSIC_VIDEO_TYPE_OMV",
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ]
    }

    private static func makeTrackMenuItems(creditsVideoId: String?) -> [[String: Any]] {
        var menuItems: [[String: Any]] = [
            [
                "toggleMenuServiceItemRenderer": [
                    "defaultIcon": ["iconType": "LIBRARY_ADD"],
                    "defaultServiceEndpoint": [
                        "feedbackEndpoint": ["feedbackToken": "add-token"],
                    ],
                    "toggledServiceEndpoint": [
                        "feedbackEndpoint": ["feedbackToken": "remove-token"],
                    ],
                    "isToggled": false,
                ],
            ],
        ]

        if let creditsVideoId {
            menuItems.append([
                "menuNavigationItemRenderer": [
                    "icon": ["iconType": "MUSIC_SHUFFLE"],
                    "text": ["runs": [["text": "View song credits"]]],
                    "navigationEndpoint": [
                        "browseEndpoint": [
                            "browseId": "MPTC\(creditsVideoId)",
                            "browseEndpointContextSupportedConfigs": [
                                "browseEndpointContextMusicConfig": [
                                    "pageType": "MUSIC_PAGE_TYPE_TRACK_CREDITS",
                                ],
                            ],
                        ],
                    ],
                ],
            ])
        }

        return menuItems
    }

    private static func makeTrackRenderer(
        videoId: String = "track-1",
        creditsVideoId: String? = nil,
        setVideoId: String? = "set-123"
    ) -> [String: Any] {
        let menuItems = Self.makeTrackMenuItems(creditsVideoId: creditsVideoId)

        var renderer: [String: Any] = [
            "playlistItemData": [
                "videoId": videoId,
                "playlistSetVideoId": setVideoId as Any,
            ].compactMapValues { $0 },
            "overlay": Self.makeTrackOverlay(videoId: videoId),
            "flexColumns": [
                [
                    "musicResponsiveListItemFlexColumnRenderer": [
                        "text": [
                            "runs": [[
                                "text": "Song Title",
                                "navigationEndpoint": [
                                    "watchEndpoint": [
                                        "videoId": videoId,
                                        "watchEndpointMusicSupportedConfigs": [
                                            "watchEndpointMusicConfig": [
                                                "musicVideoType": "MUSIC_VIDEO_TYPE_OMV",
                                            ],
                                        ],
                                    ],
                                ],
                            ]],
                        ],
                    ],
                ],
                [
                    "musicResponsiveListItemFlexColumnRenderer": [
                        "text": [
                            "runs": [
                                [
                                    "text": "The Artist",
                                    "navigationEndpoint": [
                                        "browseEndpoint": ["browseId": "UCartist1"],
                                    ],
                                ],
                                ["text": " • "],
                                [
                                    "text": "The Album",
                                    "navigationEndpoint": [
                                        "browseEndpoint": ["browseId": "MPREalbum1"],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
            "fixedColumns": [
                [
                    "musicResponsiveListItemFixedColumnRenderer": [
                        "text": ["runs": [["text": "4:12"]]],
                    ],
                ],
            ],
            "menu": [
                "menuRenderer": [
                    "items": menuItems,
                ],
            ],
            "badges": [
                [
                    "musicInlineBadgeRenderer": [
                        "icon": ["iconType": "MUSIC_EXPLICIT_BADGE"],
                    ],
                ],
            ],
        ]

        if setVideoId == nil {
            renderer["playlistItemData"] = ["videoId": videoId]
        }
        return renderer
    }

    @Test("Parses basic track without menu or credits")
    func parseBasicTrack() throws {
        let fallbackURL = try #require(URL(string: "https://example.com/fallback.jpg"))
        let renderer = Self.makeTrackRenderer(videoId: "vid-basic", creditsVideoId: "audio-999")

        let song = try #require(
            ResponsiveTrackParser.parseSong(
                from: renderer,
                fallbackThumbnailURL: fallbackURL,
                includeMenuAndCredits: false
            )
        )

        #expect(song.videoId == "vid-basic")
        #expect(song.title == "Song Title")
        #expect(song.artists.map(\.name) == ["The Artist"])
        #expect(song.album?.title == "The Album")
        #expect(song.duration == 252)
        #expect(song.thumbnailURL == fallbackURL)
        #expect(song.isExplicit == true)
        #expect(song.musicVideoType == .omv)
        #expect(song.playlistSetVideoId == nil)
        #expect(song.audioTrackVideoId == nil)
        #expect(song.feedbackTokens == nil)
    }

    @Test("Parses menu, setVideoId, and distinct audioTrackVideoId when includeMenuAndCredits is true")
    func parseTrackWithMenuAndCredits() throws {
        let renderer = Self.makeTrackRenderer(videoId: "omv-1", creditsVideoId: "atv-2", setVideoId: "set-abc")

        let song = try #require(
            ResponsiveTrackParser.parseSong(from: renderer, includeMenuAndCredits: true)
        )

        #expect(song.videoId == "omv-1")
        #expect(song.playlistSetVideoId == "set-abc")
        #expect(song.audioTrackVideoId == "atv-2")
        #expect(song.preferredAudioVideoId == "atv-2")
        #expect(song.isInLibrary == false)
        #expect(song.feedbackTokens?.add == "add-token")
        #expect(song.feedbackTokens?.remove == "remove-token")
    }

    @Test("Ignores credits videoId when it matches the row videoId")
    func ignoresMatchingCreditsVideoId() throws {
        let renderer = Self.makeTrackRenderer(videoId: "same-id", creditsVideoId: "same-id")

        let song = try #require(
            ResponsiveTrackParser.parseSong(from: renderer, includeMenuAndCredits: true)
        )

        #expect(song.audioTrackVideoId == nil)
        #expect(song.preferredAudioVideoId == "same-id")
    }

    @Test("Returns nil when renderer has no videoId")
    func returnsNilWithoutVideoId() {
        let renderer: [String: Any] = [
            "flexColumns": [
                [
                    "musicResponsiveListItemFlexColumnRenderer": [
                        "text": ["runs": [["text": "No Video ID"]]],
                    ],
                ],
            ],
        ]

        #expect(ResponsiveTrackParser.parseSong(from: renderer) == nil)
    }
}
