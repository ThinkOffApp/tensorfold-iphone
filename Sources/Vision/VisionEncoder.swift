#if os(iOS)
import Foundation
import PhotosUI
import SwiftUI
import UIKit

enum VisionResolutionPreset: String, CaseIterable, Identifiable, Sendable {
    case fast
    case detail

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fast: return "Fast (108 tok)"
        case .detail: return "OCR (192 tok)"
        }
    }

    /// Target `(longSide, shortSide)` — both multiples of 32 for Qwen4 ViT (`32x32 px = 1 visual token`).
    var dimensions: (long: Int, short: Int) {
        switch self {
        case .fast: return (384, 288)
        case .detail: return (512, 384)
        }
    }
}

struct QuickPhotoAction: Identifiable {
    let id: String
    let title: String
    let icon: String
    let prompt: String

    static let defaults: [QuickPhotoAction] = [
        QuickPhotoAction(
            id: "event",
            title: "Add Event",
            icon: "calendar.badge.plus",
            prompt: "Read the event name, date, and time from this photo and add it to my calendar."
        ),
        QuickPhotoAction(
            id: "note",
            title: "Save Note",
            icon: "note.text.badge.plus",
            prompt: "Extract the key facts (or receipt total, date, and merchant) from this photo and save a short note."
        ),
        QuickPhotoAction(
            id: "translate",
            title: "Translate",
            icon: "character.book.closed",
            prompt: "Translate all visible text in this photo into clear English."
        ),
        QuickPhotoAction(
            id: "describe",
            title: "Describe",
            icon: "eye",
            prompt: "Describe what is in this photo concisely."
        ),
    ]
}

struct PreparedPhoto: Sendable {
    let width: Int
    let height: Int
    let rgbBytes: Data
    var gridH: UInt32 { UInt32(height / 16) }
    var gridW: UInt32 { UInt32(width / 16) }
    var visualTokens: Int { (width / 32) * (height / 32) }
}

struct EncodedPhoto: Sendable {
    let bf16Rows: [UInt16]
    let gridH: UInt32
    let gridW: UInt32
    let visualTokens: Int
    let encodeSeconds: Double
}

enum VisionError: Error, LocalizedError {
    case imageRenderFailed
    case encodeFailed(String)

    var errorDescription: String? {
        switch self {
        case .imageRenderFailed: return "Could not prepare photo pixels"
        case .encodeFailed(let msg): return "Vision encode failed: \(msg)"
        }
    }
}

enum VisionEncoder {
    /// Scales and center-crops `image` (respecting EXIF orientation) to exact multiples of 32,
    /// returning tightly packed 8-bit RGB pixels.
    static func prepareRGB(image: UIImage, preset: VisionResolutionPreset) throws -> PreparedPhoto {
        let dims = preset.dimensions
        let isPortrait = image.size.height > image.size.width
        let targetW = isPortrait ? dims.short : dims.long
        let targetH = isPortrait ? dims.long : dims.short

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: targetW, height: targetH), format: format)

        let rendered = renderer.image { _ in
            // Aspect-fill center crop so text/subjects fill the visual token budget cleanly
            let srcW = max(1, image.size.width)
            let srcH = max(1, image.size.height)
            let scale = max(CGFloat(targetW) / srcW, CGFloat(targetH) / srcH)
            let drawW = srcW * scale
            let drawH = srcH * scale
            let dx = (CGFloat(targetW) - drawW) * 0.5
            let dy = (CGFloat(targetH) - drawH) * 0.5
            image.draw(in: CGRect(x: dx, y: dy, width: drawW, height: drawH))
        }

        guard let cg = rendered.cgImage else { throw VisionError.imageRenderFailed }

        var rgba = [UInt8](repeating: 0, count: targetW * targetH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drew = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let ptr = raw.baseAddress,
                  let ctx = CGContext(
                    data: ptr,
                    width: targetW,
                    height: targetH,
                    bitsPerComponent: 8,
                    bytesPerRow: targetW * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            return true
        }
        guard drew else { throw VisionError.imageRenderFailed }

        var rgb = Data(count: targetW * targetH * 3)
        rgb.withUnsafeMutableBytes { dstRaw in
            let dst = dstRaw.bindMemory(to: UInt8.self)
            var j = 0
            for i in stride(from: 0, to: rgba.count, by: 4) {
                dst[j] = rgba[i]
                dst[j + 1] = rgba[i + 1]
                dst[j + 2] = rgba[i + 2]
                j += 3
            }
        }

        return PreparedPhoto(width: targetW, height: targetH, rgbBytes: rgb)
    }

    /// Runs the block-streaming Qwen4 ViT encoder (`tf_qwen4_vit_encode_bf16`) on `prepared`.
    static func encode(modelDir: URL, prepared: PreparedPhoto) throws -> EncodedPhoto {
        let count = prepared.visualTokens * 2048
        var bf16 = [UInt16](repeating: 0, count: count)
        var stats = TFQwen4VitStats()
        var errBuf = [CChar](repeating: 0, count: 256)

        let rc: Int32 = modelDir.path.withCString { dirPtr in
            prepared.rgbBytes.withUnsafeBytes { rgbRaw in
                let rgbPtr = rgbRaw.bindMemory(to: UInt8.self).baseAddress
                return bf16.withUnsafeMutableBufferPointer { outBuf in
                    tf_qwen4_vit_encode_bf16(
                        dirPtr,
                        rgbPtr,
                        Int32(prepared.width),
                        Int32(prepared.height),
                        outBuf.baseAddress,
                        &stats,
                        &errBuf,
                        errBuf.count
                    )
                }
            }
        }
        guard rc == 0 else {
            let msg = String(cString: errBuf)
            throw VisionError.encodeFailed(msg.isEmpty ? "rc=\(rc)" : msg)
        }
        return EncodedPhoto(
            bf16Rows: bf16,
            gridH: prepared.gridH,
            gridW: prepared.gridW,
            visualTokens: prepared.visualTokens,
            encodeSeconds: stats.encode_seconds
        )
    }
}

// MARK: - Camera & Photo Library Sheets

struct CameraCaptureSheet: UIViewControllerRepresentable {
    /// The front camera (a selfie) when the phone has one.
    var front = false
    let onImage: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onImage: onImage) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        if front, picker.sourceType == .camera, UIImagePickerController.isCameraDeviceAvailable(.front) {
            picker.cameraDevice = .front
        }
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onImage: (UIImage?) -> Void
        init(onImage: @escaping (UIImage?) -> Void) { self.onImage = onImage }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let img = (info[.editedImage] ?? info[.originalImage]) as? UIImage
            onImage(img)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onImage(nil)
        }
    }
}

struct PhotoLibrarySheet: UIViewControllerRepresentable {
    let onImage: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onImage: onImage) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onImage: (UIImage?) -> Void
        init(onImage: @escaping (UIImage?) -> Void) { self.onImage = onImage }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
                onImage(nil)
                return
            }
            provider.loadObject(ofClass: UIImage.self) { obj, _ in
                DispatchQueue.main.async {
                    self.onImage(obj as? UIImage)
                }
            }
        }
    }
}
#endif
