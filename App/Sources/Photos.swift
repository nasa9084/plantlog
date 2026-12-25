import Domain
import ImageIO
import Photos
import PhotosUI
import Store
import SwiftUI
import UniformTypeIdentifiers

/// Turns picked photos into what the app keeps: the photo's id in the photo
/// library and a small copy. The picker needs no permission for this.
enum PhotoImport {
    /// Long side of the small copy, in pixels.
    private static let size = 800

    /// Photos that cannot be read are left out.
    static func load(_ items: [PhotosPickerItem]) async -> [NewPhoto] {
        var photos: [NewPhoto] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let photo = await shrink(data, assetId: item.itemIdentifier)
            else { continue }
            photos.append(photo)
        }
        return photos
    }

    private static func shrink(_ data: Data, assetId: String?) async -> NewPhoto? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.7)
        else { return nil }
        return NewPhoto(assetId: assetId, takenOn: takenOn(source), jpeg: jpeg)
    }

    /// The day in the photo's EXIF data (`2026:12:26 10:12:04`).
    private static func takenOn(_ source: CGImageSource) -> LocalDate? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let text = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
        return text.flatMap { LocalDate(rawValue: $0.prefix(10).replacingOccurrences(of: ":", with: "-")) }
    }
}

@MainActor
final class ThumbnailCache {
    private let images = NSCache<NSString, UIImage>()

    subscript(id: ULID) -> UIImage? {
        get { images.object(forKey: id.rawValue as NSString) }
        set {
            if let newValue { images.setObject(newValue, forKey: id.rawValue as NSString) }
        }
    }
}

/// The small copy of a photo, filling its frame; a leaf when there is none.
struct Thumbnail: View {
    @Environment(AppModel.self) private var model
    let photoId: ULID?
    var contentMode = ContentMode.fill
    @State private var image: UIImage?

    var body: some View {
        // The clear color takes the frame's size, so a wide photo does not push the layout
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                } else {
                    Rectangle()
                        .fill(.fill.tertiary)
                        .overlay { Image(systemName: "leaf").foregroundStyle(.tertiary) }
                }
            }
            .clipped()
            .task(id: photoId) { await load() }
    }

    private func load() async {
        guard let photoId else {
            image = nil
            return
        }
        if let cached = model.thumbnails[photoId] {
            image = cached
            return
        }
        let store = model.store
        let loaded = await Task.detached {
            (try? store.thumbnail(photoId)).flatMap { UIImage(data: $0)?.preparingForDisplay() }
        }.value
        guard !Task.isCancelled else { return }
        model.thumbnails[photoId] = loaded
        image = loaded
    }
}

/// One photo, large. The original is read from the photo library when the
/// user asks for it, which is also when iOS asks for permission.
struct PhotoView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let photo: Photo

    @State private var original: UIImage?
    @State private var isLoading = false
    @State private var problem: String?
    @State private var confirmsDelete = false

    var body: some View {
        NavigationStack {
            Group {
                if let original {
                    Image(uiImage: original).resizable().scaledToFit()
                } else {
                    Thumbnail(photoId: photo.id, contentMode: .fit)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(photo.takenOn?.text ?? "写真")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("アプリから外す", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                        .confirmationDialog("写真をアプリから外しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                            Button("外す", role: .destructive) {
                                if model.perform({ try $0.deletePhoto(photo.id) }) { dismiss() }
                            }
                        } message: {
                            Text("写真ライブラリの写真は消えません。")
                        }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                if photo.assetId != nil, original == nil {
                    ToolbarItem(placement: .bottomBar) {
                        Button("元の写真を見る") { Task { await loadOriginal() } }
                            .disabled(isLoading)
                    }
                }
            }
            .alert("元の写真を出せません", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            } message: { Text(problem ?? "") }
        }
    }

    private func loadOriginal() async {
        guard let assetId = photo.assetId else { return }
        isLoading = true
        defer { isLoading = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            problem = "設定アプリで、このアプリに写真へのアクセスを許可してください。"
            return
        }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil).firstObject else {
            problem = "写真ライブラリに見つかりません。消したか、アクセスを許可した写真に入っていません。"
            return
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        // High quality delivery calls back exactly once
        options.deliveryMode = .highQualityFormat
        original = await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: 2400, height: 2400), contentMode: .aspectFit, options: options
            ) { image, _ in
                continuation.resume(returning: image)
            }
        }
        if original == nil { problem = "写真を読み込めませんでした。通信できる場所でもう一度試してください。" }
    }
}
