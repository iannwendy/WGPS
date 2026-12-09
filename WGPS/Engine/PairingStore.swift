import Combine
import Foundation
import UIKit
import UniformTypeIdentifiers
import WGPSCore

@MainActor
final class PairingStore: ObservableObject {
    @Published private(set) var hasPairingFile = false
    @Published private(set) var pairingInfo: ValidatedPairingInfo?
    @Published var lastError: String?

    /// Convenience alias matching the unified Engine interface.
    var hasPairing: Bool { hasPairingFile }

    static let fileName = "rp_pairing_file.plist"
    static let supportedTypes: [UTType] = {
        var types: [UTType] = [
            .item,          // sideloaded plists often lack a registered UTI
            .data,
            .propertyList,
            .xml,
        ]
        for ext in ["plist", "mobiledevicepairing", "mobiledevicepair"] {
            if let type = UTType(filenameExtension: ext) {
                types.append(type)
            }
        }
        if let custom = UTType("com.iannwendy.wgps.rppairing") {
            types.append(custom)
        }
        return types
    }()

    private let customDirectoryURL: URL?

    private var directoryURL: URL {
        if let customDirectoryURL {
            return customDirectoryURL
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WGPS", isDirectory: true)
            .appendingPathComponent("Pairing", isDirectory: true)
    }

    var pairingURL: URL {
        directoryURL.appendingPathComponent(Self.fileName)
    }

    var pairingPath: String {
        pairingURL.path
    }

    /// Returns the on-disk pairing file URL when a valid file is installed (ready for ShareLink export).
    var exportablePairingURL: URL? {
        guard hasPairingFile, FileManager.default.fileExists(atPath: pairingURL.path) else {
            return nil
        }
        return pairingURL
    }

    init(directoryURL: URL? = nil) {
        self.customDirectoryURL = directoryURL
        refresh()
    }

    func refresh() {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let exists = FileManager.default.fileExists(atPath: pairingURL.path)
        hasPairingFile = exists
        if exists, let data = try? Data(contentsOf: pairingURL) {
            pairingInfo = try? PairingValidator.validate(data)
        } else {
            pairingInfo = nil
        }
    }

    /// Validates and persists an RPPairing file from a security-scoped or local URL.
    func importFile(from sourceURL: URL) throws {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: sourceURL)
            try importData(data)
        } catch {
            lastError = L10n.localizedErrorMessage(for: error)
            throw error
        }
    }

    /// Compatibility alias used by `WGPSApp.swift` and Setup/Settings views.
    func importPairing(from sourceURL: URL) throws {
        try importFile(from: sourceURL)
    }

    /// Validates raw RPPairing plist bytes with `WGPSCore.PairingValidator` BEFORE persisting.
    /// Rejects legacy USB lockdown `.mobiledevicepairing` plists immediately with guidance.
    func importData(_ data: Data) throws {
        do {
            let info = try PairingValidator.validate(data)
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: pairingURL.path) {
                try FileManager.default.removeItem(at: pairingURL)
            }
            try data.write(to: pairingURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pairingURL.path)
            hasPairingFile = true
            pairingInfo = info
            lastError = nil
        } catch {
            lastError = L10n.localizedErrorMessage(for: error)
            throw error
        }
    }

    /// Imports an RPPairing file URL or plist text from the system clipboard (useful for LiveContainer / AirDrop).
    func importFromClipboard() throws {
        let board = UIPasteboard.general

        if let url = board.url ?? board.urls?.first, url.isFileURL {
            try importFile(from: url)
            return
        }

        let trimmedStringData: Data? = board.string
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0.data(using: .utf8) }

        let candidates: [Data?] = [
            board.data(forPasteboardType: "com.apple.property-list"),
            board.data(forPasteboardType: UTType.propertyList.identifier),
            board.data(forPasteboardType: UTType.xml.identifier),
            trimmedStringData,
            board.data(forPasteboardType: UTType.data.identifier),
        ]

        guard let data = candidates.compactMap({ $0 }).first(where: { !$0.isEmpty }) else {
            let error = PairingImportError.emptyClipboard
            lastError = L10n.localizedErrorMessage(for: error)
            throw error
        }

        try importData(data)
    }

    /// Compatibility alias used by Setup/Settings views.
    func importPairingFromClipboard() throws {
        try importFromClipboard()
    }

    /// Removes the stored RPPairing file without throwing.
    func clearPairing() {
        do {
            try removePairing()
        } catch {
            lastError = L10n.localizedErrorMessage(for: error)
        }
    }

    /// Throwing removal variant used by Settings confirmation actions.
    func removePairing() throws {
        if FileManager.default.fileExists(atPath: pairingURL.path) {
            try FileManager.default.removeItem(at: pairingURL)
        }
        hasPairingFile = false
        pairingInfo = nil
        lastError = nil
    }
}

enum PairingImportError: LocalizedError {
    case emptyClipboard

    var errorDescription: String? {
        switch self {
        case .emptyClipboard:
            return L10n.tr("error.clipboard_empty_pairing")
        }
    }
}
