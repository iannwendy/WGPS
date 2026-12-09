import Foundation

/// Parses and formats geographic coordinates across decimal, DMS, `geo:` URI, Apple Maps, and Google Maps URL formats.
public enum CoordinateParser {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    /// Attempts to parse a user-entered string or map URL into a strictly validated `GeoCoordinate`.
    /// Returns `nil` when the text is malformed, non-finite, or out of valid latitude/longitude bounds.
    public static func parse(_ rawInput: String) -> GeoCoordinate? {
        let normalized = normalizeUnicode(rawInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        // 1. RFC 5870 geo: URI (e.g. geo:37.7749,-122.4194 or geo:37.7749,-122.4194,10;u=35)
        if normalized.lowercased().hasPrefix("geo:") {
            return parseGeoURI(normalized)
        }

        // 2. Apple Maps / Google Maps / HTTP(S) / custom map URLs
        if looksLikeURL(normalized), let fromURL = parseMapsURL(normalized) {
            return fromURL
        }

        // 3. DMS / DM / Cardinal-tagged coordinates (e.g. 48°51'29.7"N 2°17'40.2"E or 37.7749° N, 122.4194° W)
        if containsCardinalLetter(normalized) || normalized.contains("°") || normalized.contains("'") || normalized.contains("\"") {
            if let dms = parseDMSOrCardinalPair(normalized) {
                return dms
            }
        }

        // 4. Plain decimal pair ("lat, lon", "lat lon", "lat; lon", "(lat, lon)")
        return parseDecimalPair(normalized)
    }

    /// Formats a coordinate as decimal degrees using POSIX decimal points (e.g. `"37.77490, -122.41940"`).
    public static func formatDecimal(_ coordinate: GeoCoordinate, precision: Int = 5) -> String {
        let clampedPrecision = min(8, max(0, precision))
        let lat = normalizeZero(coordinate.latitude)
        let lon = normalizeZero(coordinate.longitude)
        return String(
            format: "%.*f, %.*f",
            locale: posixLocale,
            clampedPrecision,
            lat,
            clampedPrecision,
            lon
        )
    }

    /// Formats a coordinate with degree symbols and N/S/E/W cardinals (e.g. `"37.7749° N, 122.4194° W"`).
    public static func formatCardinals(_ coordinate: GeoCoordinate, precision: Int = 4) -> String {
        let clampedPrecision = min(8, max(0, precision))
        let lat = normalizeZero(coordinate.latitude)
        let lon = normalizeZero(coordinate.longitude)
        let latCardinal = lat >= 0.0 ? "N" : "S"
        let lonCardinal = lon >= 0.0 ? "E" : "W"
        return String(
            format: "%.*f° %@, %.*f° %@",
            locale: posixLocale,
            clampedPrecision,
            abs(lat),
            latCardinal,
            clampedPrecision,
            abs(lon),
            lonCardinal
        )
    }

    // MARK: - Geo URI

    private static func parseGeoURI(_ input: String) -> GeoCoordinate? {
        let body = String(input.dropFirst(4))
        // Strip URI parameters (`;u=...`) and query/fragment (`?z=...`, `#...`).
        let coordSection = body
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
            .flatMap { $0.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first }
            .flatMap { $0.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first }
            .map(String.init) ?? ""

        let parts = coordSection.split(separator: ",", omittingEmptySubsequences: false)
        // RFC 5870 allows lat,lon or lat,lon,alt (2 or 3 parts).
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let lat = parseStrictDouble(String(parts[0])),
              let lon = parseStrictDouble(String(parts[1])) else {
            return nil
        }
        if parts.count == 3, parseStrictDouble(String(parts[2])) == nil {
            return nil
        }
        return validatedCoordinate(latitude: lat, longitude: lon)
    }

    // MARK: - Apple Maps & Google Maps URLs

    private static func looksLikeURL(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.hasPrefix("http://")
            || lower.hasPrefix("https://")
            || lower.hasPrefix("maps://")
            || lower.hasPrefix("comgooglemaps://")
            || lower.contains("maps.apple.com")
            || lower.contains("google.com/maps")
            || lower.contains("maps.google.")
    }

    private static func parseMapsURL(_ input: String) -> GeoCoordinate? {
        let candidateURLString: String
        if input.contains("://") {
            candidateURLString = input
        } else {
            candidateURLString = "https://" + input
        }

        guard let components = URLComponents(string: candidateURLString) else {
            return parseURLFallbackPatterns(input)
        }

        // Priority query parameters used by Apple Maps (`ll`, `coordinate`, `sll`, `q`)
        // and Google Maps (`query`, `q`, `center`, `destination`, `daddr`, `saddr`).
        let queryPriority = ["ll", "coordinate", "query", "q", "sll", "center", "destination", "daddr", "saddr"]
        if let items = components.queryItems, !items.isEmpty {
            for key in queryPriority {
                for item in items where item.name.lowercased() == key {
                    guard let value = item.value else { continue }
                    let cleaned = value
                        .replacingOccurrences(of: "+", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    // Handle prefixes like "loc:37.7749,-122.4194"
                    let stripped = cleaned.lowercased().hasPrefix("loc:")
                        ? String(cleaned.dropFirst(4))
                        : cleaned
                    if let coord = parseDecimalPair(stripped) ?? parseDMSOrCardinalPair(stripped) {
                        return coord
                    }
                }
            }
        }

        // Path / raw URL patterns: Google Maps `@lat,lon` (e.g. /maps/@37.7749,-122.4194,15z)
        if let atCoord = extractAtLatLon(from: candidateURLString) {
            return atCoord
        }

        // Google Maps `/search/lat,lon` or `/place/lat,lon` or `/dir/.../lat,lon`
        let decodedPath = components.path
        for segment in decodedPath.split(separator: "/") {
            let segmentText = String(segment).replacingOccurrences(of: "+", with: " ")
            if let coord = parseDecimalPair(segmentText) ?? parseDMSOrCardinalPair(segmentText) {
                return coord
            }
        }

        // Google Maps data parameter `!3d<lat>!4d<lon>` fallback
        return extractGoogleDataPin(from: candidateURLString)
    }

    private static func parseURLFallbackPatterns(_ input: String) -> GeoCoordinate? {
        if let queryCoord = extractQueryLatLon(from: input) {
            return queryCoord
        }
        if let coord = extractAtLatLon(from: input) {
            return coord
        }
        return extractGoogleDataPin(from: input)
    }

    private static func extractQueryLatLon(from text: String) -> GeoCoordinate? {
        let pattern = #"(?:[?&](?:ll|coordinate|query|q|sll|center|destination|daddr|saddr)=)(?:loc:)?([+-]?\d+(?:\.\d+)?)(?:,|%2[Cc])(?:\+|%20|\s)*([+-]?\d+(?:\.\d+)?)(?:[&#\s]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in regex.matches(in: text, range: range) {
            guard let latRange = Range(match.range(at: 1), in: text),
                  let lonRange = Range(match.range(at: 2), in: text),
                  let lat = parseStrictDouble(String(text[latRange])),
                  let lon = parseStrictDouble(String(text[lonRange])),
                  let coord = validatedCoordinate(latitude: lat, longitude: lon) else {
                continue
            }
            return coord
        }
        return nil
    }

    private static func extractAtLatLon(from text: String) -> GeoCoordinate? {
        let pattern = #"@([+-]?\d+(?:\.\d+)?),([+-]?\d+(?:\.\d+)?)(?:[,/?&#]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in regex.matches(in: text, range: range) {
            guard let latRange = Range(match.range(at: 1), in: text),
                  let lonRange = Range(match.range(at: 2), in: text),
                  let lat = parseStrictDouble(String(text[latRange])),
                  let lon = parseStrictDouble(String(text[lonRange])),
                  let coord = validatedCoordinate(latitude: lat, longitude: lon) else {
                continue
            }
            return coord
        }
        return nil
    }

    private static func extractGoogleDataPin(from text: String) -> GeoCoordinate? {
        let pattern = #"!3d([+-]?\d+(?:\.\d+)?)!4d([+-]?\d+(?:\.\d+)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in regex.matches(in: text, range: range) {
            guard let latRange = Range(match.range(at: 1), in: text),
                  let lonRange = Range(match.range(at: 2), in: text),
                  let lat = parseStrictDouble(String(text[latRange])),
                  let lon = parseStrictDouble(String(text[lonRange])),
                  let coord = validatedCoordinate(latitude: lat, longitude: lon) else {
                continue
            }
            return coord
        }
        return nil
    }

    // MARK: - DMS / DM / Cardinal Decimal Pairs

    private enum Axis {
        case latitude
        case longitude
    }

    private struct ParsedComponent {
        let value: Double
        let axis: Axis?
    }

    private static func parseDMSOrCardinalPair(_ input: String) -> GeoCoordinate? {
        let unwrapped = stripSurroundingParens(input)
        // Match two coordinate components separated by comma, semicolon, or whitespace.
        // Each component supports:
        // - Optional leading cardinal (N/S/E/W) OR optional trailing cardinal (N/S/E/W)
        // - Degrees with optional minutes and seconds:
        //   e.g. 48°51'29.7"N, 48° 51' 29.7" N, 48°51.495'N, 37.7749° N, 37.7749N, N48°51'29.7"
        let componentPattern = #"(?:([NSEWnsew])\s*)?([+-]?\d+(?:\.\d+)?)(?:\s*°\s*(?:(\d+(?:\.\d+)?)\s*'(?:\s*(\d+(?:\.\d+)?)\s*(?:"|'')?)?)?|\s*°)?(?:\s*([NSEWnsew]))?"#
        let fullPattern = #"^\s*"# + componentPattern + #"\s*(?:[,;]|\s+)\s*"# + componentPattern + #"\s*$"#

        guard let regex = try? NSRegularExpression(pattern: fullPattern) else { return nil }
        let range = NSRange(unwrapped.startIndex..<unwrapped.endIndex, in: unwrapped)
        guard let match = regex.firstMatch(in: unwrapped, range: range) else { return nil }

        guard let first = extractDMSComponent(from: unwrapped, match: match, baseGroup: 1),
              let second = extractDMSComponent(from: unwrapped, match: match, baseGroup: 6) else {
            return nil
        }

        // Determine latitude vs longitude assignment from cardinal axes.
        let lat: Double
        let lon: Double
        switch (first.axis, second.axis) {
        case (.latitude, .longitude):
            lat = first.value
            lon = second.value
        case (.longitude, .latitude):
            lat = second.value
            lon = first.value
        case (.none, .none):
            lat = first.value
            lon = second.value
        default:
            // Reject ambiguous or conflicting axes (e.g. both N/S or only one labeled inconsistently).
            return nil
        }

        return validatedCoordinate(latitude: lat, longitude: lon)
    }

    private static func extractDMSComponent(
        from text: String,
        match: NSTextCheckingResult,
        baseGroup: Int
    ) -> ParsedComponent? {
        let prefixCardinal = capture(text, match, baseGroup)?.uppercased()
        let degreesText = capture(text, match, baseGroup + 1)
        let minutesText = capture(text, match, baseGroup + 2)
        let secondsText = capture(text, match, baseGroup + 3)
        let suffixCardinal = capture(text, match, baseGroup + 4)?.uppercased()

        // Cannot have both prefix and suffix cardinal on the same component.
        if prefixCardinal != nil && suffixCardinal != nil {
            return nil
        }
        let cardinal = prefixCardinal ?? suffixCardinal

        guard let degreesText, let rawDegrees = parseStrictDouble(degreesText) else {
            return nil
        }

        let minutes: Double
        if let minutesText {
            guard let m = parseStrictDouble(minutesText), m >= 0.0, m < 60.0 else { return nil }
            minutes = m
        } else {
            minutes = 0.0
        }

        let seconds: Double
        if let secondsText {
            guard let s = parseStrictDouble(secondsText), s >= 0.0, s < 60.0 else { return nil }
            seconds = s
        } else {
            seconds = 0.0
        }

        // When minutes or seconds are specified, degrees cannot have a fractional part unless minutes == 0 && seconds == 0.
        if (minutesText != nil || secondsText != nil) && floor(abs(rawDegrees)) != abs(rawDegrees) {
            return nil
        }
        if secondsText != nil, let minutesText, let m = parseStrictDouble(minutesText), floor(m) != m {
            return nil
        }

        // Preserve negative zero (`-0° 30' 0"` -> `-0.5°`) using explicit sign bit / leading minus check.
        let isNegativeDegrees = degreesText.trimmingCharacters(in: .whitespaces).hasPrefix("-")
            || rawDegrees.sign == .minus

        // Reject conflicting negative sign + cardinal direction (e.g. "-48°51'N" or "-0°30'N").
        if cardinal != nil && isNegativeDegrees {
            return nil
        }

        let sign: Double
        let axis: Axis?
        if let cardinal {
            switch cardinal {
            case "N":
                axis = .latitude
                sign = 1.0
            case "S":
                axis = .latitude
                sign = -1.0
            case "E":
                axis = .longitude
                sign = 1.0
            case "W":
                axis = .longitude
                sign = -1.0
            default:
                return nil
            }
        } else {
            axis = nil
            sign = isNegativeDegrees ? -1.0 : 1.0
        }

        let magnitude = abs(rawDegrees) + minutes / 60.0 + seconds / 3600.0
        return ParsedComponent(value: sign * magnitude, axis: axis)
    }

    // MARK: - Plain Decimal Pair

    private static func parseDecimalPair(_ input: String) -> GeoCoordinate? {
        let unwrapped = stripSurroundingParens(input)
        let parts: [String]
        if unwrapped.contains(",") {
            parts = unwrapped.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        } else if unwrapped.contains(";") {
            parts = unwrapped.split(separator: ";", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        } else {
            parts = unwrapped.split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
        }

        guard parts.count == 2 else { return nil }
        guard let lat = parseStrictDouble(parts[0]),
              let lon = parseStrictDouble(parts[1]) else {
            return nil
        }
        return validatedCoordinate(latitude: lat, longitude: lon)
    }

    // MARK: - Strict Validation & Helpers

    private static func validatedCoordinate(latitude: Double, longitude: Double) -> GeoCoordinate? {
        let coord = GeoCoordinate(latitude: latitude, longitude: longitude)
        return coord.isValid ? coord : nil
    }

    /// Strict ASCII decimal number parser that rejects `"NaN"`, `"inf"`, hex literals, underscores, and trailing junk.
    private static func parseStrictDouble(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let pattern = #"^[+-]?(?:\d+(?:\.\d+)?|\.\d+)$"#
        guard trimmed.range(of: pattern, options: .regularExpression) != nil else {
            return nil
        }
        guard let value = Double(trimmed), value.isFinite else {
            return nil
        }
        return value
    }

    private static func stripSurroundingParens(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("(") && trimmed.hasSuffix(")") && trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func normalizeUnicode(_ input: String) -> String {
        input
            .replacingOccurrences(of: "\u{2212}", with: "-") // Unicode minus −
            .replacingOccurrences(of: "\u{2013}", with: "-") // en-dash –
            .replacingOccurrences(of: "\u{2032}", with: "'") // prime ′
            .replacingOccurrences(of: "\u{2019}", with: "'") // right single quote ’
            .replacingOccurrences(of: "\u{2018}", with: "'") // left single quote ‘
            .replacingOccurrences(of: "\u{2033}", with: "\"") // double prime ″
            .replacingOccurrences(of: "\u{201D}", with: "\"") // right double quote ”
            .replacingOccurrences(of: "\u{201C}", with: "\"") // left double quote “
            .replacingOccurrences(of: "\u{00BA}", with: "°") // masculine ordinal º
            .replacingOccurrences(of: "\u{02DA}", with: "°") // ring above ˚
    }

    private static func containsCardinalLetter(_ text: String) -> Bool {
        text.range(of: #"[NSEWnsew]"#, options: .regularExpression) != nil
    }

    private static func capture(_ text: String, _ match: NSTextCheckingResult, _ group: Int) -> String? {
        let nsRange = match.range(at: group)
        guard nsRange.location != NSNotFound, let range = Range(nsRange, in: text) else {
            return nil
        }
        return String(text[range])
    }

    private static func normalizeZero(_ value: Double) -> Double {
        value == 0.0 ? 0.0 : value
    }
}
