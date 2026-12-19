import Foundation
import CoreGraphics
import CryptoKit
import PicnicCore

/// One folder per page image, with one or more translation versions inside it.
/// `Pages/<imageID>/page.png` is addressed by the PNG's SHA-256, so retranslating
/// the same image adds a version instead of duplicating the picture.
actor PageStore {
    struct Entry: Identifiable, Sendable, Equatable {
        let imageID: String
        let versionID: String
        let date: Date
        var id: String { "\(imageID)/\(versionID)" }
    }

    struct Content: Codable, Sendable {
        let region: Region
        let silent: Bool
        let lines: [Line]
    }

    struct StoredPage: Sendable {
        let image: CGImage
        let png: Data
        let content: Content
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
        try migrateLegacy()
        return directory
    }

    func entries() throws -> [Entry] {
        guard files.fileExists(atPath: directory.path) else { return [] }
        try migrateLegacy()
        let folders = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                   options: .skipsHiddenFiles)
        var result: [Entry] = []
        for folder in folders {
            let imageID = folder.lastPathComponent
            guard files.fileExists(atPath: folder.appending(path: "page.png").path) else { continue }
            let versions = folder.appending(path: "translations", directoryHint: .isDirectory)
            guard let versionFiles = try? self.files.contentsOfDirectory(at: versions,
                                                                         includingPropertiesForKeys: nil,
                                                                         options: .skipsHiddenFiles) else { continue }
            for file in versionFiles where file.pathExtension == "json" {
                let versionID = file.deletingPathExtension().lastPathComponent
                guard let date = date(from: versionID) else { continue }
                result.append(Entry(imageID: imageID, versionID: versionID, date: date))
            }
        }
        return result.sorted { left, right in
            left.date == right.date ? left.id > right.id : left.date > right.date
        }
    }

    private func date(from versionID: String) -> Date? {
        let prefix = String(versionID.prefix { $0 != "_" })
        return prefix.isEmpty ? nil : stamp.date(from: prefix)
    }

    func trash(_ page: Entry) throws {
        let files = try locations(for: page)
        let versions = try self.files.contentsOfDirectory(at: files.versions, includingPropertiesForKeys: nil,
                                                          options: .skipsHiddenFiles)
        let translations = versions.filter { $0.pathExtension == "json" }
        if translations.count > 1 {
            try moveToTrash(files.translation)
        } else {
            try moveToTrash(files.image)
        }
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
        let imageID = Self.hash(png)
        let versionID = stamp.string(from: date) + "_\(UUID().uuidString.prefix(8))"
        let root = try folder()
        try Task.checkCancellation()
        let image = root.appending(path: imageID, directoryHint: .isDirectory)
        let versions = image.appending(path: "translations", directoryHint: .isDirectory)
        let picture = image.appending(path: "page.png")
        let translation = versions.appending(path: versionID + ".json")
        let madeImage = !files.fileExists(atPath: image.path)
        var madeVersions = false
        var wrotePicture = false
        do {
            if madeImage {
                try files.createDirectory(at: image, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
            }
            if !files.fileExists(atPath: versions.path) {
                try files.createDirectory(at: versions, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
                madeVersions = true
            }
            if !files.fileExists(atPath: picture.path) {
                try png.write(to: picture, options: .atomic)
                wrotePicture = true
            }
            try Task.checkCancellation()
            try data.write(to: translation, options: .atomic)
            return Entry(imageID: imageID, versionID: versionID, date: date)
        } catch {
            try? files.removeItem(at: translation)
            if wrotePicture { try? files.removeItem(at: picture) }
            if madeVersions { try? files.removeItem(at: versions) }
            if madeImage { try? files.removeItem(at: image) }
            throw error
        }
    }

    func read(_ entry: Entry) throws -> StoredPage {
        let files = try locations(for: entry)
        let data = try Data(contentsOf: files.translation)
        let content = try JSONDecoder().decode(Content.self, from: data)
        let png = try Data(contentsOf: files.picture)
        guard content.silent == content.lines.isEmpty,
              content.lines.enumerated().allSatisfy({ $0.element.order == $0.offset + 1 }),
              let image = Frame.load(files.picture) else {
            throw TranslationError.incomplete
        }
        return StoredPage(image: image, png: png, content: content)
    }

    private struct Locations {
        let image: URL
        let versions: URL
        let picture: URL
        let translation: URL
    }

    private func locations(for entry: Entry) throws -> Locations {
        func safe(_ component: String) -> Bool {
            !component.isEmpty && component != "." && component != ".." && !component.contains("/")
        }
        guard safe(entry.imageID), safe(entry.versionID) else { throw CocoaError(.fileNoSuchFile) }
        let image = directory.appending(path: entry.imageID, directoryHint: .isDirectory)
        let versions = image.appending(path: "translations", directoryHint: .isDirectory)
        let picture = image.appending(path: "page.png")
        let translation = versions.appending(path: entry.versionID + ".json")
        guard image.standardizedFileURL.deletingLastPathComponent().path == directory.standardizedFileURL.path,
              files.fileExists(atPath: picture.path),
              files.fileExists(atPath: translation.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return Locations(image: image, versions: versions, picture: picture, translation: translation)
    }

    /// Old releases stored one folder per translation. Fold each into the shared
    /// image folder, keeping its timestamp and translation as one version.
    private func migrateLegacy() throws {
        let folders = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                    options: .skipsHiddenFiles)
        for folder in folders {
            let picture = folder.appending(path: "page.png")
            let translation = folder.appending(path: "translation.json")
            guard files.fileExists(atPath: picture.path),
                  files.fileExists(atPath: translation.path),
                  date(from: folder.lastPathComponent) != nil else { continue }
            try migrate(folder, picture: picture, translation: translation)
        }
    }

    private func migrate(_ legacy: URL, picture: URL, translation: URL) throws {
        let png = try Data(contentsOf: picture)
        let imageID = Self.hash(png)
        let image = directory.appending(path: imageID, directoryHint: .isDirectory)
        let versions = image.appending(path: "translations", directoryHint: .isDirectory)
        let sharedPicture = image.appending(path: "page.png")
        let versionID = legacy.lastPathComponent
        let version = versions.appending(path: versionID + ".json")
        let madeImage = !files.fileExists(atPath: image.path)
        var madeVersions = false
        var wrotePicture = false
        do {
            if madeImage {
                try files.createDirectory(at: image, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
            }
            if !files.fileExists(atPath: versions.path) {
                try files.createDirectory(at: versions, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
                madeVersions = true
            }
            if !files.fileExists(atPath: sharedPicture.path) {
                try png.write(to: sharedPicture, options: .atomic)
                wrotePicture = true
            }
            if !files.fileExists(atPath: version.path) {
                try Data(contentsOf: translation).write(to: version, options: .atomic)
            }
        } catch {
            if wrotePicture { try? files.removeItem(at: sharedPicture) }
            if madeVersions { try? files.removeItem(at: versions) }
            if madeImage { try? files.removeItem(at: image) }
            throw error
        }
        // Keep the new copy before removing legacy files, and leave unrelated
        // Finder contents in an old folder untouched.
        try? files.removeItem(at: picture)
        try? files.removeItem(at: translation)
        if let remaining = try? files.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil),
           remaining.isEmpty {
            try? files.removeItem(at: legacy)
        }
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
