import AppKit
import Foundation
import KasetWidgetShared

// MARK: - WidgetSnapshotReader

/// Reads the shared playback snapshot and downscaled artwork from the user's
/// real Application Support directory inside the sandboxed widget extension.
enum WidgetSnapshotReader {
    static func load() -> (snapshot: WidgetPlaybackSnapshot, artwork: NSImage?) {
        let homeURL = WidgetIPC.realHomeDirectoryURL()
        let snapshotURL = WidgetIPC.snapshotFileURL(homeDirectoryURL: homeURL)

        guard let data = try? Data(contentsOf: snapshotURL),
              let snapshot = try? WidgetPlaybackSnapshot.makeDecoder().decode(
                  WidgetPlaybackSnapshot.self,
                  from: data
              )
        else {
            return (.empty, nil)
        }

        var artworkImage: NSImage?
        if let artworkFileName = snapshot.artworkFileName, !artworkFileName.isEmpty {
            let artworkURL = WidgetIPC.artworkFileURL(
                fileName: artworkFileName,
                homeDirectoryURL: homeURL
            )
            if let imageData = try? Data(contentsOf: artworkURL) {
                artworkImage = NSImage(data: imageData)
            }
        }

        return (snapshot, artworkImage)
    }
}
