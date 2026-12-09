import Foundation

/// Parsed GPX route/track payload with optional track name and validated coordinates.
public struct GPXTrack: Equatable, Codable, Sendable {
    public let name: String?
    public let coordinates: [GeoCoordinate]

    public init(name: String? = nil, coordinates: [GeoCoordinate]) {
        self.name = name
        self.coordinates = coordinates
    }
}

/// Errors thrown while parsing GPX XML data.
public enum GPXCodecError: Error, Equatable, Sendable, LocalizedError {
    case emptyData
    case invalidXML(String)
    case noValidCoordinates

    public var errorDescription: String? {
        switch self {
        case .emptyData:
            return "GPX file is empty."
        case .invalidXML(let detail):
            return "Invalid GPX XML: \(detail)"
        case .noValidCoordinates:
            return "No valid coordinates found in GPX file."
        }
    }
}

/// Pure-Swift GPX 1.1 XML parser (`<trkpt>`, `<rtept>`, `<wpt>`) and exporter (`creator="WGPS"`).
public enum GPXCodec {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    /// Parses GPX XML bytes into a `GPXTrack`.
    /// Prioritizes `<trkpt>` tracks over `<rtept>` routes over `<wpt>` standalone waypoints
    /// so files containing both POI waypoints and a track path keep the clean track geometry.
    public static func parse(data: Data) throws -> GPXTrack {
        guard !data.isEmpty else {
            throw GPXCodecError.emptyData
        }

        let delegate = GPXXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false

        let succeeded = parser.parse()
        if !succeeded {
            let reason = parser.parserError?.localizedDescription ?? "Malformed XML document"
            throw GPXCodecError.invalidXML(reason)
        }

        let coords: [GeoCoordinate]
        let name: String?
        if !delegate.trackPoints.isEmpty {
            coords = delegate.trackPoints
            name = delegate.trackName ?? delegate.metadataName ?? delegate.fallbackName
        } else if !delegate.routePoints.isEmpty {
            coords = delegate.routePoints
            name = delegate.routeName ?? delegate.metadataName ?? delegate.fallbackName
        } else {
            coords = delegate.waypoints
            name = delegate.metadataName ?? delegate.fallbackName
        }

        guard !coords.isEmpty else {
            throw GPXCodecError.noValidCoordinates
        }

        return GPXTrack(name: name, coordinates: coords)
    }

    /// Convenience overload parsing a UTF-8 GPX XML string.
    public static func parse(xmlString: String) throws -> GPXTrack {
        guard let data = xmlString.data(using: .utf8), !data.isEmpty else {
            throw GPXCodecError.emptyData
        }
        return try parse(data: data)
    }

    /// Exports validated coordinates as a valid GPX 1.1 document with `creator="WGPS"`.
    public static func export(_ coordinates: [GeoCoordinate], name: String = "WGPS Route") -> String {
        let validCoords = coordinates.filter(\.isValid)
        let escapedName = xmlEscape(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "WGPS Route" : name)

        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="WGPS" xmlns="http://www.topografix.com/GPX/1/1">
          <trk>
            <name>\(escapedName)</name>
            <trkseg>

        """
        for coord in validCoords {
            let lat = coord.latitude == 0.0 ? 0.0 : coord.latitude
            let lon = coord.longitude == 0.0 ? 0.0 : coord.longitude
            xml += String(
                format: "      <trkpt lat=\"%.6f\" lon=\"%.6f\"></trkpt>\n",
                locale: posixLocale,
                lat,
                lon
            )
        }
        xml += """
            </trkseg>
          </trk>
        </gpx>
        """
        return xml
    }

    /// Exports coordinates as UTF-8 encoded GPX 1.1 `Data`.
    public static func exportData(_ coordinates: [GeoCoordinate], name: String = "WGPS Route") -> Data {
        Data(export(coordinates, name: name).utf8)
    }

    private static func xmlEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

private final class GPXXMLParserDelegate: NSObject, XMLParserDelegate {
    var trackPoints: [GeoCoordinate] = []
    var routePoints: [GeoCoordinate] = []
    var waypoints: [GeoCoordinate] = []

    var trackName: String?
    var routeName: String?
    var metadataName: String?
    var fallbackName: String?

    private var elementStack: [String] = []
    private var currentNameBuffer: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let localName = stripPrefix(elementName).lowercased()
        elementStack.append(localName)

        switch localName {
        case "trkpt":
            if let coord = coordinate(from: attributeDict) {
                trackPoints.append(coord)
            }
        case "rtept":
            if let coord = coordinate(from: attributeDict) {
                routePoints.append(coord)
            }
        case "wpt":
            if let coord = coordinate(from: attributeDict) {
                waypoints.append(coord)
            }
        case "name":
            currentNameBuffer = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentNameBuffer != nil {
            currentNameBuffer?.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let localName = stripPrefix(elementName).lowercased()

        if localName == "name", let raw = currentNameBuffer {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let parent = elementStack.count >= 2 ? elementStack[elementStack.count - 2] : nil
                switch parent {
                case "trk":
                    if trackName == nil { trackName = trimmed }
                case "rte":
                    if routeName == nil { routeName = trimmed }
                case "metadata":
                    if metadataName == nil { metadataName = trimmed }
                case "gpx":
                    if fallbackName == nil { fallbackName = trimmed }
                default:
                    break
                }
            }
            currentNameBuffer = nil
        }

        if let last = elementStack.last, last == localName {
            elementStack.removeLast()
        }
    }

    private func coordinate(from attributes: [String: String]) -> GeoCoordinate? {
        var latString: String?
        var lonString: String?
        for (key, value) in attributes {
            switch key.lowercased() {
            case "lat": latString = value
            case "lon": lonString = value
            default: break
            }
        }
        guard let latString,
              let lonString,
              let lat = Double(latString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let lon = Double(lonString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        let coord = GeoCoordinate(latitude: lat, longitude: lon)
        return coord.isValid ? coord : nil
    }

    private func stripPrefix(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...])
        }
        return elementName
    }
}
