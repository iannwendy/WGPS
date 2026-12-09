import Foundation

/// Detected serialization format of a validated RPPairing plist.
public enum PairingPlistFormat: String, Equatable, Codable, Sendable {
    case xml
    case binary
}

/// Summary metadata extracted from a validated RPPairing plist.
public struct ValidatedPairingInfo: Equatable, Codable, Sendable {
    public let format: PairingPlistFormat
    public let identifier: String?
    public let hostname: String?
    public let keyCount: Int
    public let hasAltIRK: Bool

    public init(
        format: PairingPlistFormat,
        identifier: String?,
        hostname: String?,
        keyCount: Int,
        hasAltIRK: Bool
    ) {
        self.format = format
        self.identifier = identifier
        self.hostname = hostname
        self.keyCount = keyCount
        self.hasAltIRK = hasAltIRK
    }
}

/// Validation errors returned when checking an imported or pasted pairing plist.
public enum PairingValidationError: Error, Equatable, Sendable, LocalizedError {
    case emptyData
    case malformedPlist
    case unexpectedRootType
    case lockdownPairingUnsupported
    case missingRequiredFields(String)

    public var errorDescription: String? {
        switch self {
        case .emptyData:
            return "Pairing file is empty."
        case .malformedPlist:
            return "File is not a valid XML or binary property list."
        case .unexpectedRootType:
            return "Pairing plist root must be a dictionary."
        case .lockdownPairingUnsupported:
            return "USB lockdown pairing file detected (HostCertificate/DeviceCertificate/EscrowBag). Use iOS 27 Pair on this iPhone or generate an RPPairing file with idevice_pair."
        case .missingRequiredFields(let detail):
            return "Not a valid RPPairing file: \(detail)"
        }
    }
}

/// Pure-Swift validator for RPPairing plists that rejects legacy USB lockdown files and malformed plists early.
public enum PairingValidator {
    /// Keys specific to legacy usbmuxd / lockdownd USB pairing files (incompatible with iOS 17.4+ RemoteXPC tunnels).
    private static let lockdownIndicatorKeys: Set<String> = [
        "HostCertificate",
        "DeviceCertificate",
        "EscrowBag",
        "RootCertificate",
        "HostPrivateKey",
        "RootPrivateKey",
    ]

    /// Validates XML or binary plist `Data`, rejecting USB lockdown files and malformed/incomplete plists.
    @discardableResult
    public static func validate(_ data: Data) throws -> ValidatedPairingInfo {
        guard !data.isEmpty else {
            throw PairingValidationError.emptyData
        }

        var rawFormat = PropertyListSerialization.PropertyListFormat.xml
        let decoded: Any
        do {
            decoded = try PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: &rawFormat
            )
        } catch {
            throw PairingValidationError.malformedPlist
        }

        guard let dict = decoded as? [String: Any] else {
            throw PairingValidationError.unexpectedRootType
        }

        guard !dict.isEmpty else {
            throw PairingValidationError.missingRequiredFields("dictionary is empty.")
        }

        let keys = Set(dict.keys)

        // Reject legacy USB lockdown pairing files with explicit guidance.
        if !lockdownIndicatorKeys.isDisjoint(with: keys) {
            throw PairingValidationError.lockdownPairingUnsupported
        }

        let format: PairingPlistFormat = rawFormat == .binary ? .binary : .xml

        // Schema A: `idevice` / `idevice_pair` / iOS 27 `PairOnDeviceService` RpPairingFile
        // Expected keys: `public_key` (Data), `private_key` (Data), `identifier` (String/Data), optional `alt_irk` (Data).
        let hasIdeviceKeys = keys.contains("public_key")
            || keys.contains("private_key")
            || keys.contains("identifier")
            || keys.contains("alt_irk")

        if hasIdeviceKeys {
            guard let pubKey = dict["public_key"] as? Data, !pubKey.isEmpty else {
                throw PairingValidationError.missingRequiredFields("missing non-empty 'public_key' bytes.")
            }
            guard let privKey = dict["private_key"] as? Data, !privKey.isEmpty else {
                throw PairingValidationError.missingRequiredFields("missing non-empty 'private_key' bytes.")
            }

            let identifier = extractNonEmptyString(dict["identifier"])
            let identifierData = dict["identifier"] as? Data
            guard identifier != nil || (identifierData != nil && !(identifierData?.isEmpty ?? true)) else {
                throw PairingValidationError.missingRequiredFields("missing non-empty 'identifier'.")
            }

            let hasAltIRK: Bool
            if let altIRKValue = dict["alt_irk"] {
                guard let altIRKData = altIRKValue as? Data, !altIRKData.isEmpty else {
                    throw PairingValidationError.missingRequiredFields("'alt_irk' must be non-empty bytes.")
                }
                hasAltIRK = true
            } else {
                hasAltIRK = false
            }

            let hostname = extractNonEmptyString(dict["hostname"])
                ?? extractNonEmptyString(dict["service_name"])
                ?? extractNonEmptyString(dict["model"])

            return ValidatedPairingInfo(
                format: format,
                identifier: identifier ?? identifierData?.base64EncodedString(),
                hostname: hostname,
                keyCount: dict.count,
                hasAltIRK: hasAltIRK
            )
        }

        // Schema B: Alternate RemotePairing plist variants (e.g. `remoteUnlockHostKey` / `peer_info` / `local_key` + `remote_key`).
        let hasRemoteUnlockKeys = isNonEmptyBytesOrString(dict["remoteUnlockHostKey"])
            || isNonEmptyBytesOrString(dict["remoteDeviceKey"])
        let hasKeyPairKeys = isNonEmptyBytesOrString(dict["local_key"])
            && isNonEmptyBytesOrString(dict["remote_key"])
        let hasPeerInfo = (dict["peer_info"] as? [String: Any])?.isEmpty == false
            && isNonEmptyBytesOrString(dict["client_id"])

        if hasRemoteUnlockKeys || hasKeyPairKeys || hasPeerInfo {
            let identifier = extractNonEmptyString(dict["client_id"])
                ?? extractNonEmptyString(dict["remotepairing_udid"])
                ?? extractNonEmptyString(dict["udid"])
            let hostname = extractNonEmptyString(dict["hostname"])
                ?? extractNonEmptyString(dict["service_name"])
                ?? extractNonEmptyString(dict["model"])
            let hasAltIRK = isNonEmptyBytesOrString(dict["altIRK"]) || isNonEmptyBytesOrString(dict["alt_irk"])

            return ValidatedPairingInfo(
                format: format,
                identifier: identifier,
                hostname: hostname,
                keyCount: dict.count,
                hasAltIRK: hasAltIRK
            )
        }

        throw PairingValidationError.missingRequiredFields(
            "expected RPPairing keys (public_key, private_key, identifier)."
        )
    }

    /// Convenience predicate returning `true` when `data` parses as a legacy USB lockdown pairing plist.
    public static func isLockdownPlist(_ data: Data) -> Bool {
        do {
            _ = try validate(data)
            return false
        } catch PairingValidationError.lockdownPairingUnsupported {
            return true
        } catch {
            return false
        }
    }

    private static func extractNonEmptyString(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func isNonEmptyBytesOrString(_ value: Any?) -> Bool {
        if let data = value as? Data {
            return !data.isEmpty
        }
        if let str = value as? String {
            return !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }
}
