import Foundation
import Photos
import UIKit

/// What Blinder may read in the photo library.
nonisolated enum PhotoAccess: Sendable, Equatable {
    case notDetermined
    /// "Limited access": only the photos the person picked.
    case limited
    case full
    case denied
}

/// The photo library, behind a protocol so the tests can stand in for PhotoKit.
protocol PhotoLibraryReading: AnyObject {
    var access: PhotoAccess { get }
    /// Shows the system's permission prompt (once); returns what the person chose.
    func requestAccess() async -> PhotoAccess
    /// The most recent image's data (HEIC, JPEG, PNG…), downloaded from iCloud if needed; nil when
    /// there is none Blinder may read.
    func latestImageData() async -> Data?
}

/// The clipboard (UIPasteboard), behind a protocol for the tests.
protocol PasteboardReading: AnyObject {
    /// Whether an image is on the clipboard. Does not show iOS's "Allow Paste" prompt.
    var hasImage: Bool { get }
    /// The image's data. iOS asks "Allow Paste?" the first time (VoiceOver reads the prompt).
    func imageData() -> Data?
}

/// PhotoKit: read access only ("readWrite" is the level iOS asks about; Blinder never writes).
final class SystemPhotoLibrary: PhotoLibraryReading {
    var access: PhotoAccess {
        Self.access(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func requestAccess() async -> PhotoAccess {
        Self.access(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    func latestImageData() async -> Data? {
        await Self.fetchLatestImageData()
    }

    /// Off the main actor: PhotoKit calls its result handler on a queue of its own.
    @concurrent nonisolated private static func fetchLatestImageData() async -> Data? {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 1
        guard let asset = PHAsset.fetchAssets(with: .image, options: options).firstObject else { return nil }
        let request = PHImageRequestOptions()
        request.isNetworkAccessAllowed = true // a photo kept only in iCloud
        request.deliveryMode = .highQualityFormat // one call of the handler, the full photo
        request.version = .current
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: request) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private static func access(_ status: PHAuthorizationStatus) -> PhotoAccess {
        switch status {
        case .notDetermined: .notDetermined
        case .limited: .limited
        case .authorized: .full
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }
}

final class SystemPasteboard: PasteboardReading {
    var hasImage: Bool { UIPasteboard.general.hasImages }

    func imageData() -> Data? {
        let board = UIPasteboard.general
        for type in ["public.heic", "public.jpeg", "public.png"] {
            if let data = board.data(forPasteboardType: type) { return data }
        }
        return board.image?.jpegData(compressionQuality: 0.9)
    }
}
