import Foundation
import CoreGraphics
import PicnicCore

/// One folder per completed translation. Listing the menu never decodes a page image.
actor PageStore {
    struct Entry: Identifiable, Sendable {
        let folder: URL
        let date: Date
        var id: String { folder.lastPathComponent }
    }

    struct Content: Codable, Sendable {
        let region: Region
        let silent: Bool
        let lines: [Line]
    }

    private let directory: URL
    private let moveToTrash: @Sendable (URL) throws -> Void
    private let stamp: DateFormatter
    private let files = FileManager.default

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Picnic/Pages"),
         moveToTrash: @escaping @Sendable (URL) throws -> Void = { url in
             try FileManager.default.trashItem(at: url, resultingItemURL: nil)
         }) {
        self.directory = directory
        self.moveToTrash = moveToTrash
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS Z"
        self.stamp = stamp
    }

    func folder() throws -> URL {
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        return directory
    }

    func entries() throws -> [Entry] {
        guard files.fileExists(atPath: directory.path) else { return [] }
        let folders = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                   options: .skipsHiddenFiles)
        return folders.compactMap(entry(at:)).sorted { $0.date > $1.date }
    }

    private func entry(at url: URL) -> Entry? {
        let name = url.lastPathComponent.components(separatedBy: "_")[0]
        guard let date = stamp.date(from: name),
              files.fileExists(atPath: url.appending(path: "page.png").path),
              files.fileExists(atPath: url.appending(path: "translation.json").path) else { return nil }
        return Entry(folder: url, date: date)
    }

    func trash(_ page: Entry) throws {
        let url = page.folder.standardizedFileURL
        guard url.deletingLastPathComponent().path == directory.standardizedFileURL.path,
              entry(at: url) != nil else { throw CocoaError(.fileNoSuchFile) }
        try moveToTrash(url)
    }

    func save(png: Data, page: Page, region: Region, date: Date = .now) throws -> Entry {
        let content: Content
        switch page {
        case .silent: content = Content(region: region, silent: true, lines: [])
        case .lines(let lines):
            guard !lines.isEmpty else { throw TranslationError.incomplete }
            content = Content(region: region, silent: false, lines: lines)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(content)
        try Task.checkCancellation()
        let name = stamp.string(from: date) + "_\(UUID().uuidString.prefix(8))"
        let root = try folder()
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try files.createDirectory(at: url, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        do {
            try png.write(to: url.appending(path: "page.png"), options: .atomic)
            try Task.checkCancellation()
            try data.write(to: url.appending(path: "translation.json"), options: .atomic)
            return Entry(folder: url, date: date)
        } catch {
            try? files.removeItem(at: url)
            throw error
        }
    }

    func read(_ entry: Entry) throws -> (CGImage, Content) {
        let data = try Data(contentsOf: entry.folder.appending(path: "translation.json"))
        let content = try JSONDecoder().decode(Content.self, from: data)
        guard content.silent == content.lines.isEmpty,
              content.lines.enumerated().allSatisfy({ $0.element.order == $0.offset + 1 }),
              let image = Frame.load(entry.folder.appending(path: "page.png")) else {
            throw TranslationError.incomplete
        }
        return (image, content)
    }
}
