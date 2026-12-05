import Foundation
import Testing
@testable import KasetPlus

/// Tests for `ReportFormParser`.
@Suite("ReportFormParser", .tags(.parser))
struct ReportFormParserTests {
    @Test("Parses report modal title, reasons, and deduplicates by submitParams")
    func parseReportModal() {
        let data: [String: Any] = [
            "actions": [
                [
                    "openPopupAction": [
                        "popup": [
                            "reportFormModalRenderer": [
                                "title": ["simpleText": "Report video"],
                                "reasonSelectorRenderer": [
                                    "subReason": [
                                        [
                                            "optionSelectableItemRenderer": [
                                                "itemId": "spam",
                                                "text": ["runs": [["text": "Spam or misleading"]]],
                                                "submitEndpoint": [
                                                    "flagEndpoint": ["params": "params-spam"],
                                                ],
                                            ],
                                        ],
                                        [
                                            "optionSelectableItemRenderer": [
                                                "itemId": "spam-dup",
                                                "text": ["simpleText": "Duplicate spam"],
                                                "submitEndpoint": [
                                                    "flagEndpoint": ["params": "params-spam"],
                                                ],
                                            ],
                                        ],
                                        [
                                            "optionSelectableItemRenderer": [
                                                "reasonId": "hate",
                                                "title": ["simpleText": "Hateful content"],
                                                "serviceEndpoint": [
                                                    "flagAction": ["params": "params-hate"],
                                                ],
                                            ],
                                        ],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ]

        let form = ReportFormParser.parse(data)
        #expect(form.title == "Report video")
        #expect(form.reasons.count == 2)
        #expect(form.reasons[0].id == "spam")
        #expect(form.reasons[0].label == "Spam or misleading")
        #expect(form.reasons[0].submitParams == "params-spam")
        #expect(form.reasons[1].id == "hate")
        #expect(form.reasons[1].label == "Hateful content")
        #expect(form.reasons[1].submitParams == "params-hate")
    }

    @Test("Supports alternative endpoint keys and falls back to submitParams for id")
    func parseAlternativeEndpointKeys() {
        let data: [String: Any] = [
            "reasonSelectorRenderer": [
                "title": ["runs": [["text": "Select a reason"]]],
                "items": [
                    [
                        "optionSelectableItemRenderer": [
                            "text": ["simpleText": "Harassment"],
                            "navigationEndpoint": [
                                "reportEndpoint": ["params": "params-harass"],
                            ],
                        ],
                    ],
                    [
                        "optionSelectableItemRenderer": [
                            "text": ["simpleText": "Missing params"],
                        ],
                    ],
                    [
                        "optionSelectableItemRenderer": [
                            "text": ["simpleText": ""],
                            "flagEndpoint": ["params": "params-empty-label"],
                        ],
                    ],
                ],
            ],
        ]

        let form = ReportFormParser.parse(data)
        #expect(form.title == "Select a reason")
        #expect(form.reasons.count == 1)
        #expect(form.reasons[0].id == "params-harass")
        #expect(form.reasons[0].label == "Harassment")
        #expect(form.reasons[0].submitParams == "params-harass")
    }

    @Test("Handles empty response gracefully")
    func parseEmptyResponse() {
        let form = ReportFormParser.parse([:])
        #expect(form.title == nil)
        #expect(form.reasons.isEmpty)
    }
}
