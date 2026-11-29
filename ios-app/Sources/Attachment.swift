import Foundation
import UIKit

// MARK: - 消息附件（v30）
//
// 只存"文件名 + 元信息"，真正的字节放在 Documents/Attachments/ 下。
// 这样 chat.json 不会被 base64 撑爆，删除消息也不会把整个 json 拖慢。

struct Attachment: Identifiable, Codable, Equatable {
    enum Kind: String, Codable {
        case image, file
    }

    var id = UUID()
    var kind: Kind
    /// 显示用的名字（相册图就叫「图片」，文件用原文件名）
    var name: String
    /// Documents/Attachments/ 下的实际文件名
    var storedName: String
    var mime: String

    private static let cache = NSCache<NSString, UIImage>()

    static var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Attachments", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    var url: URL { Attachment.directory.appendingPathComponent(storedName) }

    func image() -> UIImage? {
        guard kind == .image else { return nil }
        let key = storedName as NSString
        if let cached = Attachment.cache.object(forKey: key) { return cached }
        guard let loaded = UIImage(contentsOfFile: url.path) else { return nil }
        Attachment.cache.setObject(loaded, forKey: key)
        return loaded
    }

    /// 文本类文件才读内容塞进提示词；图片/PDF/压缩包一律只报文件名
    func textContent(limit: Int = 6000) -> String? {
        guard kind == .file else { return nil }
        guard let data = try? Data(contentsOf: url), data.count <= 2_000_000 else { return nil }
        let textual = mime.hasPrefix("text/") || mime == "application/json" || mime == "application/xml"
        guard textual, let raw = String(data: data, encoding: .utf8) else { return nil }
        return String(raw.prefix(limit))
    }

    static func saveImage(_ image: UIImage) -> Attachment? {
        guard let data = image.jpegData(compressionQuality: 0.82) else { return nil }
        let name = UUID().uuidString + ".jpg"
        let target = directory.appendingPathComponent(name)
        guard (try? data.write(to: target, options: .atomic)) != nil else { return nil }
        return Attachment(kind: .image, name: "图片", storedName: name, mime: "image/jpeg")
    }

    static func saveFile(at source: URL) -> Attachment? {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: source), data.count <= 20_000_000 else { return nil }
        let ext = source.pathExtension
        let name = UUID().uuidString + (ext.isEmpty ? "" : "." + ext)
        let target = directory.appendingPathComponent(name)
        guard (try? data.write(to: target, options: .atomic)) != nil else { return nil }
        return Attachment(kind: .file,
                          name: source.lastPathComponent,
                          storedName: name,
                          mime: mimeType(for: ext))
    }

    static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "txt": return "text/plain"
        case "md", "markdown": return "text/markdown"
        case "json": return "application/json"
        case "csv": return "text/csv"
        case "swift", "js", "ts", "py", "c", "h", "cpp", "hpp", "java", "kt", "go", "rs",
             "rb", "php", "html", "css", "xml", "yml", "yaml", "sh", "sql", "ini", "log", "toml":
            return "text/plain"
        case "pdf": return "application/pdf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "heic": return "image/heic"
        case "gif": return "image/gif"
        case "zip": return "application/zip"
        default: return "application/octet-stream"
        }
    }

    /// 气泡里的小图标
    var systemIcon: String {
        if kind == .image { return "photo.fill" }
        let ext = (storedName as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return "doc.richtext.fill"
        case "zip": return "archivebox.fill"
        case "swift", "js", "ts", "py", "c", "h", "java", "kt", "go", "rs", "sh":
            return "chevron.left.forwardslash.chevron.right"
        default: return "doc.text.fill"
        }
    }
}
