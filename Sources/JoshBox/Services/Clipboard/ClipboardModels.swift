import AppKit
import CryptoKit
import Foundation
import ImageIO

enum ClipboardItemKind: Hashable, Codable {
    case text
    case image
    case file
    case unknown(String)

    var rawValue: String {
        switch self {
        case .text: return "text"
        case .image: return "image"
        case .file: return "file"
        case .unknown(let s): return s
        }
    }

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "text"
        switch raw {
        case "text": self = .text
        case "image": self = .image
        case "file": self = .file
        default: self = .unknown(raw)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    var displayName: String {
        switch self {
        case .text: return "文字"
        case .image: return "图片"
        case .file, .unknown: return "文件"
        }
    }

    var systemImage: String {
        switch self {
        case .text: return "doc.text"
        case .image: return "photo"
        case .file, .unknown: return "doc.fill"
        }
    }
}

struct CloudClipboardItem: Codable, Identifiable, Hashable {
    let id: String
    let kind: ClipboardItemKind
    let title: String
    let mimeType: String
    let textContent: String?
    let sizeBytes: Int64
    let deviceId: String
    let deviceName: String
    let createdAt: Int64

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var createdDate: Date {
        Date(timeIntervalSince1970: TimeInterval(createdAt) / 1000.0)
    }

    var detectedURL: URL? {
        guard kind == .text, let text = textContent?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.contains("\n"), !text.contains(" "),
              (text.hasPrefix("http://") || text.hasPrefix("https://")),
              let url = URL(string: text) else {
            return nil
        }
        return url
    }
}

struct ClipboardFavorite: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var textContent: String
    var isPinned: Bool
    var sortOrder: Int
    var createdAt: Int64
    var updatedAt: Int64

    init(
        id: String,
        title: String,
        textContent: String,
        isPinned: Bool = false,
        sortOrder: Int = 0,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.title = title
        self.textContent = textContent
        self.isPinned = isPinned
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, title, textContent, isPinned, sortOrder, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        textContent = (try? c.decode(String.self, forKey: .textContent)) ?? ""
        let order = (try? c.decode(Int.self, forKey: .sortOrder)) ?? 0
        sortOrder = order
        isPinned = (try? c.decode(Bool.self, forKey: .isPinned)) ?? (order > 0)
        createdAt = (try? c.decode(Int64.self, forKey: .createdAt)) ?? 0
        updatedAt = (try? c.decode(Int64.self, forKey: .updatedAt)) ?? createdAt
    }

    /// 当用户填写了不同于正文首行的自定义备注标题时，在卡片顶部单独展示标题
    var hasCustomTitle: Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return false }
        let firstLine = textContent
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedTitle != String(firstLine.prefix(120))
    }
}

struct LocalClipboardCache: Codable {
    var items: [CloudClipboardItem]
    var favorites: [ClipboardFavorite]
}

enum ClipboardPayloadUtils {
    static let maxRecentItems = 20
    static let maxBlobBytes = 12 * 1024 * 1024
    static let maxTextBytes = 512 * 1024
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic", "tiff", "tif", "bmp"]

    static func sortedFavorites(_ list: [ClipboardFavorite]) -> [ClipboardFavorite] {
        list.sorted { a, b in
            if a.sortOrder != b.sortOrder {
                return a.sortOrder > b.sortOrder
            }
            return a.updatedAt > b.updatedAt
        }
    }

    /// 使用 ImageIO 在解码阶段直接降采样，避免将 4K 原图展开成 32MB 位图驻留内存
    static func makeDownsampledThumbnail(from data: Data, maxPixelSize: Int) -> NSImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, srcOpts as CFDictionary) else {
            return NSImage(data: data)
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return NSImage(data: data)
        }
        return NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
    }

    static func prepareImagePayload(rawData: Data) -> (Data, String, String) {
        if rawData.count <= 1_800_000 {
            return (rawData, "image/png", "png")
        }
        if let rep = NSBitmapImageRep(data: rawData),
           let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.86]),
           jpeg.count < rawData.count {
            return (jpeg, "image/jpeg", "jpg")
        }
        return (rawData, "image/png", "png")
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func timestampFilename(prefix: String, ext: String) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMdd-HHmmss"
        return "\(prefix)-\(fmt.string(from: Date())).\(ext)"
    }
}
