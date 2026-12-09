import Foundation
import Testing
@testable import WGPSCore

@Suite("GPXCodec & PairingValidator")
struct GPXAndPairingValidatorTests {

    // MARK: - GPXCodec

    @Test("GPX 1.1 export -> parse round-trip preserves coordinates, escaped name, and creator=\"WGPS\"")
    func gpxExportParseRoundTrip() throws {
        let coords = [
            GeoCoordinate(latitude: 48.858260, longitude: 2.294490),
            GeoCoordinate(latitude: 48.860611, longitude: 2.337644),
            GeoCoordinate(latitude: 48.852968, longitude: 2.349902),
        ]
        let specialName = #"Paris "River & Bridges" <1>"#

        let xml = GPXCodec.export(coords, name: specialName)
        #expect(xml.contains(#"version="1.1""#))
        #expect(xml.contains(#"creator="WGPS""#))
        #expect(xml.contains("&amp;"))
        #expect(xml.contains("&lt;1&gt;"))

        let parsedFromString = try GPXCodec.parse(xmlString: xml)
        #expect(parsedFromString.name == specialName)
        #expect(parsedFromString.coordinates.count == coords.count)
        for (expected, actual) in zip(coords, parsedFromString.coordinates) {
            #expect(abs(expected.latitude - actual.latitude) < 1e-6)
            #expect(abs(expected.longitude - actual.longitude) < 1e-6)
        }

        let data = GPXCodec.exportData(coords, name: "Data Roundtrip")
        let parsedFromData = try GPXCodec.parse(data: data)
        #expect(parsedFromData.name == "Data Roundtrip")
        #expect(parsedFromData.coordinates.count == coords.count)
    }

    @Test("Parses <trkpt>, <rtept>, and <wpt> with track > route > waypoint precedence")
    func gpxElementTypesAndPrecedence() throws {
        let rteXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test">
          <rte>
            <name>Commute Route</name>
            <rtept lat="37.7749" lon="-122.4194"/>
            <rtept lat="37.7849" lon="-122.4094"/>
          </rte>
        </gpx>
        """
        let rteTrack = try GPXCodec.parse(xmlString: rteXML)
        #expect(rteTrack.name == "Commute Route")
        #expect(rteTrack.coordinates.count == 2)
        #expect(abs(rteTrack.coordinates[0].latitude - 37.7749) < 1e-6)

        let wptXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test">
          <metadata><name>Landmarks</name></metadata>
          <wpt lat="10.7769" lon="106.7009"/>
          <wpt lat="10.7800" lon="106.7050"/>
        </gpx>
        """
        let wptTrack = try GPXCodec.parse(xmlString: wptXML)
        #expect(wptTrack.name == "Landmarks")
        #expect(wptTrack.coordinates.count == 2)

        // Mixed file: <trkpt> takes priority over <rtept> and <wpt>
        let mixedXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test">
          <wpt lat="1.0" lon="1.0"/>
          <rte><name>Ignored Route</name><rtept lat="2.0" lon="2.0"/></rte>
          <trk>
            <name>Primary Track</name>
            <trkseg>
              <gpx:trkpt lat="48.85826" lon="2.29449"/>
              <gpx:trkpt lat="48.86000" lon="2.30000"/>
            </trkseg>
          </trk>
        </gpx>
        """
        let mixedTrack = try GPXCodec.parse(xmlString: mixedXML)
        #expect(mixedTrack.name == "Primary Track")
        #expect(mixedTrack.coordinates.count == 2)
        #expect(abs(mixedTrack.coordinates[0].latitude - 48.85826) < 1e-6)
    }

    @Test("GPXCodec throws explicit errors for empty data, malformed XML, and missing/invalid coordinates")
    func gpxErrorCases() {
        #expect(throws: GPXCodecError.emptyData) {
            _ = try GPXCodec.parse(data: Data())
        }
        #expect(throws: GPXCodecError.emptyData) {
            _ = try GPXCodec.parse(xmlString: "")
        }

        do {
            _ = try GPXCodec.parse(xmlString: "<gpx><trk><trkseg><trkpt lat=\"10\" lon=\"20\">")
            Issue.record("Expected GPXCodecError.invalidXML for unclosed XML")
        } catch let error as GPXCodecError {
            if case .invalidXML = error {
                // Expected
            } else {
                Issue.record("Expected .invalidXML, got \(error)")
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        let outOfRangeXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
          <trk><trkseg><trkpt lat="99.0" lon="200.0"/></trkseg></trk>
        </gpx>
        """
        #expect(throws: GPXCodecError.noValidCoordinates) {
            _ = try GPXCodec.parse(xmlString: outOfRangeXML)
        }
    }

    // MARK: - PairingValidator

    @Test("Rejects USB lockdown plists (HostCertificate/DeviceCertificate/EscrowBag)")
    func rejectsUSBModemLockdownPlist() throws {
        let lockdownDict: [String: Any] = [
            "HostCertificate": Data([0x30, 0x82, 0x01, 0x01]),
            "DeviceCertificate": Data([0x30, 0x82, 0x02, 0x02]),
            "EscrowBag": Data([0xAA, 0xBB, 0xCC, 0xDD]),
            "HostID": "12345678-1234-1234-1234-1234567890AB",
        ]
        let xmlData = try PropertyListSerialization.data(fromPropertyList: lockdownDict, format: .xml, options: 0)
        let binData = try PropertyListSerialization.data(fromPropertyList: lockdownDict, format: .binary, options: 0)

        #expect(PairingValidator.isLockdownPlist(xmlData))
        #expect(PairingValidator.isLockdownPlist(binData))

        #expect(throws: PairingValidationError.lockdownPairingUnsupported) {
            _ = try PairingValidator.validate(xmlData)
        }
        #expect(throws: PairingValidationError.lockdownPairingUnsupported) {
            _ = try PairingValidator.validate(binData)
        }
    }

    @Test("Accepts valid RPPairing XML and binary plists")
    func acceptsValidRPPairingXMLAndBinary() throws {
        let rpDict: [String: Any] = [
            "public_key": Data(repeating: 0x11, count: 32),
            "private_key": Data(repeating: 0x22, count: 32),
            "identifier": "WGPS-IPHONE-14-PRO-MAX",
            "alt_irk": Data(repeating: 0x33, count: 16),
            "hostname": "WGPS",
        ]

        let xmlData = try PropertyListSerialization.data(fromPropertyList: rpDict, format: .xml, options: 0)
        let xmlInfo = try PairingValidator.validate(xmlData)
        #expect(xmlInfo.format == .xml)
        #expect(xmlInfo.identifier == "WGPS-IPHONE-14-PRO-MAX")
        #expect(xmlInfo.hostname == "WGPS")
        #expect(xmlInfo.hasAltIRK)
        #expect(xmlInfo.keyCount == 5)
        #expect(!PairingValidator.isLockdownPlist(xmlData))

        let binData = try PropertyListSerialization.data(fromPropertyList: rpDict, format: .binary, options: 0)
        let binInfo = try PairingValidator.validate(binData)
        #expect(binInfo.format == .binary)
        #expect(binInfo.identifier == "WGPS-IPHONE-14-PRO-MAX")
        #expect(binInfo.hasAltIRK)
        #expect(!PairingValidator.isLockdownPlist(binData))

        // Also accepts alternate RemotePairing schema (local_key + remote_key)
        let altDict: [String: Any] = [
            "local_key": Data(repeating: 0x44, count: 32),
            "remote_key": Data(repeating: 0x55, count: 32),
            "client_id": "wgps-client",
        ]
        let altData = try PropertyListSerialization.data(fromPropertyList: altDict, format: .xml, options: 0)
        let altInfo = try PairingValidator.validate(altData)
        #expect(altInfo.format == .xml)
        #expect(altInfo.identifier == "wgps-client")
        #expect(!altInfo.hasAltIRK)
    }

    @Test("Rejects empty, corrupt, non-dictionary, and incomplete plists")
    func rejectsMalformedAndIncompletePlists() throws {
        #expect(throws: PairingValidationError.emptyData) {
            _ = try PairingValidator.validate(Data())
        }

        let garbage = Data("not a valid property list at all {{{".utf8)
        #expect(throws: PairingValidationError.malformedPlist) {
            _ = try PairingValidator.validate(garbage)
        }
        #expect(!PairingValidator.isLockdownPlist(garbage))

        let arrayPlist = try PropertyListSerialization.data(fromPropertyList: ["a", "b"], format: .xml, options: 0)
        #expect(throws: PairingValidationError.unexpectedRootType) {
            _ = try PairingValidator.validate(arrayPlist)
        }

        let emptyDict = try PropertyListSerialization.data(fromPropertyList: [String: Any](), format: .xml, options: 0)
        do {
            _ = try PairingValidator.validate(emptyDict)
            Issue.record("Expected missingRequiredFields for empty dictionary")
        } catch let error as PairingValidationError {
            if case .missingRequiredFields = error {
                // Expected
            } else {
                Issue.record("Expected .missingRequiredFields, got \(error)")
            }
        }

        // Missing private_key in Schema A
        let incompleteRP: [String: Any] = [
            "public_key": Data(repeating: 0x11, count: 32),
            "identifier": "WGPS-TEST",
        ]
        let incompleteData = try PropertyListSerialization.data(fromPropertyList: incompleteRP, format: .xml, options: 0)
        do {
            _ = try PairingValidator.validate(incompleteData)
            Issue.record("Expected missingRequiredFields when private_key is absent")
        } catch let error as PairingValidationError {
            if case .missingRequiredFields = error {
                // Expected
            } else {
                Issue.record("Expected .missingRequiredFields, got \(error)")
            }
        }
    }
}
