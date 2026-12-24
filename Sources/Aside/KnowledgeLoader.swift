import AppKit
import AsideCore
import Foundation
import PDFKit

/// Reads the user's knowledge folder into text. Anything that exports files works as a
/// source: Plaud, Granola, Otter and Fireflies exports, research notes, decks saved as PDF.
enum KnowledgeLoader {
    static let defaultFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Aside/Knowledge", isDirectory: true)

    private static let plainText: Set<String> = ["txt", "md", "markdown", "srt", "vtt", "csv", "json"]
    private static let richText: Set<String> = ["docx", "doc", "rtf", "html", "htm"]

    /// The folder chosen in the app, or the default one (created on first use).
    static func folder() -> URL {
        if let path = UserDefaults.standard.string(forKey: "knowledgeFolder"), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: defaultFolder, withIntermediateDirectories: true)
        return defaultFolder
    }

    /// Loads every supported file in the folder and its subfolders. Runs off the main thread.
    static func load(from folder: URL) async -> KnowledgeBase {
        await Task.detached(priority: .userInitiated) {
            var files: [KnowledgeFile] = []
            let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
            let walker = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
            while let url = walker?.nextObject() as? URL {
                let values = try? url.resourceValues(forKeys: Set(keys))
                guard values?.isRegularFile == true else { continue }
                let ext = url.pathExtension.lowercased()
                guard plainText.contains(ext) || richText.contains(ext) || ext == "pdf" else { continue }
                // Title relative to the folder, so two files with the same name in different subfolders stay distinct.
                let title = url.path.replacingOccurrences(of: folder.path + "/", with: "")
                files.append(KnowledgeFile(
                    title: title,
                    text: text(of: url, ext: ext) ?? "",
                    modified: values?.contentModificationDate ?? .distantPast
                ))
            }
            return KnowledgeBase(files: files)
        }.value
    }

    private static func text(of url: URL, ext: String) -> String? {
        if plainText.contains(ext) {
            if let utf8 = try? String(contentsOf: url, encoding: .utf8) { return utf8 }
            return try? String(contentsOf: url, encoding: .isoLatin1)
        }
        if ext == "pdf" {
            return PDFDocument(url: url)?.string
        }
        // Word, RTF and HTML through AppKit's document reader.
        return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
    }

    /// Lets the user pick a different folder. Returns nil when cancelled.
    @MainActor
    static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use this folder"
        panel.message = "Choose the folder of files Aside may draw on during calls."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        UserDefaults.standard.set(url.path, forKey: "knowledgeFolder")
        return url
    }
}
