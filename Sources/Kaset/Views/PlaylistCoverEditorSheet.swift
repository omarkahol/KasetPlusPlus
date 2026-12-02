import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - PlaylistCoverImageRenderer

/// Renders a cropped and resized square JPEG from a source `NSImage`.
enum PlaylistCoverImageRenderer {
    static func renderSquareJPEG(
        image: NSImage,
        zoom: CGFloat,
        offset: CGSize,
        cropSize: CGFloat,
        outputDimension: Int
    ) -> Data? {
        guard outputDimension > 0, cropSize > 0, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        let sourceWidth = CGFloat(cgImage.width)
        let sourceHeight = CGFloat(cgImage.height)
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }

        let outputSize = CGFloat(outputDimension)
        let baseScale = max(cropSize / sourceWidth, cropSize / sourceHeight)
        let effectiveScale = baseScale * max(1.0, zoom)
        let outputRatio = outputSize / cropSize

        let drawWidth = sourceWidth * effectiveScale * outputRatio
        let drawHeight = sourceHeight * effectiveScale * outputRatio
        let centerX = (outputSize / 2.0) + (offset.width * outputRatio)
        let centerY = (outputSize / 2.0) - (offset.height * outputRatio)

        let drawRect = CGRect(
            x: centerX - (drawWidth / 2.0),
            y: centerY - (drawHeight / 2.0),
            width: drawWidth,
            height: drawHeight
        )

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: outputDimension,
                  height: outputDimension,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return nil
        }

        context.interpolationQuality = .high
        context.setFillColor(CGColor.black)
        context.fill(CGRect(x: 0, y: 0, width: outputSize, height: outputSize))
        context.draw(cgImage, in: drawRect)

        guard let outputCGImage = context.makeImage() else { return nil }
        let bitmapRep = NSBitmapImageRep(cgImage: outputCGImage)
        return bitmapRep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
    }
}

// MARK: - PlaylistCoverEditorSheet

/// Modal sheet for choosing, resizing/cropping, and uploading a custom playlist cover image.
struct PlaylistCoverEditorSheet: View {
    let playlistId: String
    let playlistTitle: String
    let client: any YTMusicClientProtocol
    var onUploaded: ((NSImage) -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var selectedImage: NSImage?
    @State private var zoom: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var dragStartOffset: CGSize?
    @State private var outputDimension = 1080
    @State private var isShowingFileImporter = false
    @State private var isUploading = false
    @State private var errorMessage: String?

    private let cropSize: CGFloat = 260

    var body: some View {
        VStack(spacing: 0) {
            self.headerView
            Divider()
            self.contentView
            Divider()
            self.footerView
        }
        .frame(width: 480, height: 500)
        .fileImporter(
            isPresented: self.$isShowingFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            self.handleFileSelection(result)
        }
    }

    private var headerView: some View {
        HStack(spacing: 10) {
            Image(systemName: "photo")
                .font(.title3)
                .foregroundStyle(.tint)

            Text(String(localized: "Change Playlist Cover"))
                .font(.headline)

            Spacer()

            Button {
                self.dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Close"))
        }
        .padding()
    }

    private var contentView: some View {
        VStack(spacing: 16) {
            if let image = self.selectedImage {
                self.cropPreview(image: image)
                self.resizeControls(image: image)
            } else {
                self.emptyPickerView
            }

            if let errorMessage = self.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyPickerView: some View {
        VStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                .foregroundStyle(.secondary.opacity(0.5))
                .frame(width: self.cropSize, height: self.cropSize)
                .overlay {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                        Text(String(localized: "Choose an image from your Mac"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(.rect)
                .onTapGesture {
                    self.isShowingFileImporter = true
                }

            Button(String(localized: "Choose Image…")) {
                self.isShowingFileImporter = true
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func cropPreview(image: NSImage) -> some View {
        let baseScale = self.baseScale(for: image)
        let effectiveScale = baseScale * self.zoom
        let drawWidth = image.size.width * effectiveScale
        let drawHeight = image.size.height * effectiveScale

        return ZStack {
            Color.black
            Image(nsImage: image)
                .resizable()
                .frame(width: drawWidth, height: drawHeight)
                .offset(self.offset)
        }
        .frame(width: self.cropSize, height: self.cropSize)
        .clipShape(.rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.white.opacity(0.25), lineWidth: 1)
        }
        .contentShape(.rect)
        .gesture(
            DragGesture()
                .onChanged { value in
                    let start = self.dragStartOffset ?? self.offset
                    if self.dragStartOffset == nil {
                        self.dragStartOffset = start
                    }
                    let proposed = CGSize(
                        width: start.width + value.translation.width,
                        height: start.height + value.translation.height
                    )
                    self.offset = self.clampedOffset(proposed, for: image, zoom: self.zoom)
                }
                .onEnded { _ in
                    self.dragStartOffset = nil
                }
        )
        .help(String(localized: "Drag to reposition"))
    }

    private func resizeControls(image: NSImage) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "minus.magnifyingglass")
                    .foregroundStyle(.secondary)

                Slider(value: self.$zoom, in: 1.0 ... 3.0) {
                    Text(String(localized: "Zoom"))
                }
                .onChange(of: self.zoom) { _, newZoom in
                    self.offset = self.clampedOffset(self.offset, for: image, zoom: newZoom)
                }

                Image(systemName: "plus.magnifyingglass")
                    .foregroundStyle(.secondary)

                Button(String(localized: "Reset")) {
                    withAnimation(AppAnimation.quick) {
                        self.zoom = 1.0
                        self.offset = .zero
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack {
                Button(String(localized: "Choose Another…")) {
                    self.isShowingFileImporter = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Picker(String(localized: "Output Size"), selection: self.$outputDimension) {
                    Text("640 × 640").tag(640)
                    Text("1080 × 1080").tag(1080)
                    Text("1440 × 1440").tag(1440)
                }
                .pickerStyle(.menu)
                .frame(width: 190)
            }
        }
        .frame(maxWidth: 360)
    }

    private var footerView: some View {
        HStack {
            Button(String(localized: "Cancel")) {
                self.dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(self.isUploading)

            Spacer()

            if self.isUploading {
                ProgressView()
                    .controlSize(.small)
                    .padding(.trailing, 4)
            }

            Button(String(localized: "Save Cover")) {
                Task {
                    await self.uploadCover()
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(self.selectedImage == nil || self.isUploading)
        }
        .padding(16)
    }

    // MARK: - Helpers

    private func baseScale(for image: NSImage) -> CGFloat {
        let width = max(1, image.size.width)
        let height = max(1, image.size.height)
        return max(self.cropSize / width, self.cropSize / height)
    }

    private func clampedOffset(_ proposed: CGSize, for image: NSImage, zoom: CGFloat) -> CGSize {
        let effectiveScale = self.baseScale(for: image) * zoom
        let drawWidth = image.size.width * effectiveScale
        let drawHeight = image.size.height * effectiveScale
        let maxOffsetX = max(0, (drawWidth - self.cropSize) / 2.0)
        let maxOffsetY = max(0, (drawHeight - self.cropSize) / 2.0)
        return CGSize(
            width: min(maxOffsetX, max(-maxOffsetX, proposed.width)),
            height: min(maxOffsetY, max(-maxOffsetY, proposed.height))
        )
    }

    private func handleFileSelection(_ result: Result<[URL], any Error>) {
        self.errorMessage = nil
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            let didStartAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            guard let image = NSImage(contentsOf: url) else {
                self.errorMessage = String(localized: "Could not open the selected image file.")
                return
            }
            self.selectedImage = image
            self.zoom = 1.0
            self.offset = .zero
        case let .failure(error):
            self.errorMessage = error.localizedDescription
        }
    }

    private func uploadCover() async {
        guard let image = self.selectedImage,
              let jpegData = PlaylistCoverImageRenderer.renderSquareJPEG(
                  image: image,
                  zoom: self.zoom,
                  offset: self.offset,
                  cropSize: self.cropSize,
                  outputDimension: self.outputDimension
              )
        else {
            self.errorMessage = String(localized: "Failed to process image.")
            return
        }

        self.isUploading = true
        self.errorMessage = nil
        defer { self.isUploading = false }

        do {
            try await self.client.setPlaylistThumbnail(
                playlistId: self.playlistId,
                imageData: jpegData,
                mimeType: "image/jpeg"
            )
            // Give YouTube Music's backend a moment to propagate the new thumbnail URL.
            try? await Task.sleep(for: .milliseconds(1200))
            SongActionsHelper.invalidateLibraryResponseCaches()
            await ImageCache.shared.clearMemoryCache()
            let uploadedImage = NSImage(data: jpegData) ?? image
            self.onUploaded?(uploadedImage)
            self.dismiss()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }
}
