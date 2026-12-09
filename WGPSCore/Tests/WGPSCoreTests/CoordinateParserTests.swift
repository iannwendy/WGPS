import Foundation
import Testing
@testable import WGPSCore

@Suite("CoordinateParser")
struct CoordinateParserTests {

    // MARK: - Decimal Formats

    @Test("Parses decimal comma, space, semicolon, parenthesized, negative, and cardinal coordinates")
    func parsesDecimalFormats() throws {
        let comma = try #require(CoordinateParser.parse("48.85826, 2.29449"))
        #expect(abs(comma.latitude - 48.85826) < 1e-6)
        #expect(abs(comma.longitude - 2.29449) < 1e-6)

        let space = try #require(CoordinateParser.parse("48.85826 2.29449"))
        #expect(abs(space.latitude - 48.85826) < 1e-6)
        #expect(abs(space.longitude - 2.29449) < 1e-6)

        let semicolon = try #require(CoordinateParser.parse("48.85826; 2.29449"))
        #expect(abs(semicolon.latitude - 48.85826) < 1e-6)
        #expect(abs(semicolon.longitude - 2.29449) < 1e-6)

        let parens = try #require(CoordinateParser.parse(" (48.85826, 2.29449) "))
        #expect(abs(parens.latitude - 48.85826) < 1e-6)
        #expect(abs(parens.longitude - 2.29449) < 1e-6)

        let negative = try #require(CoordinateParser.parse("-33.8688, -151.2093"))
        #expect(abs(negative.latitude - (-33.8688)) < 1e-6)
        #expect(abs(negative.longitude - (-151.2093)) < 1e-6)

        // Unicode minus sign (−)
        let unicodeMinus = try #require(CoordinateParser.parse("\u{2212}33.8688, 151.2093"))
        #expect(abs(unicodeMinus.latitude - (-33.8688)) < 1e-6)
        #expect(abs(unicodeMinus.longitude - 151.2093) < 1e-6)

        // Cardinal decimal formats
        let cardinal = try #require(CoordinateParser.parse("48.85826 N, 2.29449 E"))
        #expect(abs(cardinal.latitude - 48.85826) < 1e-6)
        #expect(abs(cardinal.longitude - 2.29449) < 1e-6)

        let cardinalSW = try #require(CoordinateParser.parse("33.8688° S, 151.2093° W"))
        #expect(abs(cardinalSW.latitude - (-33.8688)) < 1e-6)
        #expect(abs(cardinalSW.longitude - (-151.2093)) < 1e-6)

        // Explicit cardinals with longitude first
        let lonFirst = try #require(CoordinateParser.parse("2.29449 E, 48.85826 N"))
        #expect(abs(lonFirst.latitude - 48.85826) < 1e-6)
        #expect(abs(lonFirst.longitude - 2.29449) < 1e-6)
    }

    // MARK: - DMS & DM Formats

    @Test("Parses DMS and DM coordinates with ASCII and Unicode symbols")
    func parsesDMSFormats() throws {
        // 48°51'29.7"N = 48 + 51/60 + 29.7/3600 = 48.85825
        // 2°17'40.2"E  = 2 + 17/60 + 40.2/3600 = 2.2945
        let asciiDMS = try #require(CoordinateParser.parse(#"48°51'29.7"N 2°17'40.2"E"#))
        #expect(abs(asciiDMS.latitude - 48.85825) < 1e-5)
        #expect(abs(asciiDMS.longitude - 2.2945) < 1e-5)

        let unicodeDMS = try #require(CoordinateParser.parse("48°51′29.7″N, 2°17′40.2″E"))
        #expect(abs(unicodeDMS.latitude - 48.85825) < 1e-5)
        #expect(abs(unicodeDMS.longitude - 2.2945) < 1e-5)

        let southWestDMS = try #require(CoordinateParser.parse(#"33°52'07.7"S 151°12'33.5"W"#))
        let expectedLat = -(33.0 + 52.0 / 60.0 + 7.7 / 3600.0)
        let expectedLon = -(151.0 + 12.0 / 60.0 + 33.5 / 3600.0)
        #expect(abs(southWestDMS.latitude - expectedLat) < 1e-5)
        #expect(abs(southWestDMS.longitude - expectedLon) < 1e-5)

        // Degrees + decimal minutes
        let dm = try #require(CoordinateParser.parse("48°51.495'N 2°17.67'E"))
        #expect(abs(dm.latitude - (48.0 + 51.495 / 60.0)) < 1e-5)
        #expect(abs(dm.longitude - (2.0 + 17.67 / 60.0)) < 1e-5)

        // Regression #22.6: Negative zero degrees (-0° 30' 0") preserves southern/western sign
        let negZeroDMS = try #require(CoordinateParser.parse(#"-0°30'0", -0°30'0""#))
        #expect(abs(negZeroDMS.latitude - (-0.5)) < 1e-5)
        #expect(abs(negZeroDMS.longitude - (-0.5)) < 1e-5)
        #expect(CoordinateParser.parse(#"-0°30'0"N, 2°0'0"E"#) == nil)
    }

    // MARK: - geo: URI, Apple Maps & Google Maps URLs

    @Test("Parses RFC 5870 geo: URIs")
    func parsesGeoURIs() throws {
        let basic = try #require(CoordinateParser.parse("geo:48.85826,2.29449"))
        #expect(abs(basic.latitude - 48.85826) < 1e-6)
        #expect(abs(basic.longitude - 2.29449) < 1e-6)

        let withAltAndUncertainty = try #require(CoordinateParser.parse("GEO:37.7749,-122.4194,12.5;u=35"))
        #expect(abs(withAltAndUncertainty.latitude - 37.7749) < 1e-6)
        #expect(abs(withAltAndUncertainty.longitude - (-122.4194)) < 1e-6)

        #expect(CoordinateParser.parse("geo:91.0,2.0") == nil)
        #expect(CoordinateParser.parse("geo:48.85826") == nil)
        #expect(CoordinateParser.parse("geo:48.85826,2.29449,notalt") == nil)
    }

    @Test("Parses Apple Maps URLs (?ll=, ?q=, ?coordinate=, maps://)")
    func parsesAppleMapsURLs() throws {
        let llURL = try #require(CoordinateParser.parse("https://maps.apple.com/?ll=48.85826,2.29449"))
        #expect(abs(llURL.latitude - 48.85826) < 1e-6)
        #expect(abs(llURL.longitude - 2.29449) < 1e-6)

        let namedLL = try #require(CoordinateParser.parse("https://maps.apple.com/?q=Eiffel+Tower&ll=48.85826,2.29449"))
        #expect(abs(namedLL.latitude - 48.85826) < 1e-6)
        #expect(abs(namedLL.longitude - 2.29449) < 1e-6)

        let qOnly = try #require(CoordinateParser.parse("https://maps.apple.com/?q=48.85826,2.29449"))
        #expect(abs(qOnly.latitude - 48.85826) < 1e-6)
        #expect(abs(qOnly.longitude - 2.29449) < 1e-6)

        let schemeURL = try #require(CoordinateParser.parse("maps://?ll=37.7749,-122.4194"))
        #expect(abs(schemeURL.latitude - 37.7749) < 1e-6)
        #expect(abs(schemeURL.longitude - (-122.4194)) < 1e-6)

        let coordParam = try #require(CoordinateParser.parse("https://maps.apple.com/place?coordinate=10.7769,106.7009"))
        #expect(abs(coordParam.latitude - 10.7769) < 1e-6)
        #expect(abs(coordParam.longitude - 106.7009) < 1e-6)
    }

    @Test("Parses Google Maps URLs (@lat,lon,15z, ?q=, ?query=, !3d!4d)")
    func parsesGoogleMapsURLs() throws {
        let atURL = try #require(CoordinateParser.parse("https://www.google.com/maps/@48.85826,2.29449,15z"))
        #expect(abs(atURL.latitude - 48.85826) < 1e-6)
        #expect(abs(atURL.longitude - 2.29449) < 1e-6)

        let qURL = try #require(CoordinateParser.parse("https://maps.google.com/?q=48.85826,2.29449"))
        #expect(abs(qURL.latitude - 48.85826) < 1e-6)
        #expect(abs(qURL.longitude - 2.29449) < 1e-6)

        let locPrefix = try #require(CoordinateParser.parse("https://maps.google.com/?q=loc:37.7749,-122.4194"))
        #expect(abs(locPrefix.latitude - 37.7749) < 1e-6)
        #expect(abs(locPrefix.longitude - (-122.4194)) < 1e-6)

        let queryURL = try #require(CoordinateParser.parse("https://www.google.com/maps/search/?api=1&query=48.85826,2.29449"))
        #expect(abs(queryURL.latitude - 48.85826) < 1e-6)
        #expect(abs(queryURL.longitude - 2.29449) < 1e-6)

        let dataPin = try #require(
            CoordinateParser.parse("https://www.google.com/maps/place/Eiffel+Tower/data=!3m1!4b1!4m6!3m5!8m2!3d48.85826!4d2.29449")
        )
        #expect(abs(dataPin.latitude - 48.85826) < 1e-6)
        #expect(abs(dataPin.longitude - 2.29449) < 1e-6)

        // Regression #22.6: Earlier non-coordinate @ segment must not block a valid @lat,lon match
        let multiAtURL = try #require(
            CoordinateParser.parse("https://www.google.com/maps/place/Cafe@Home/@48.85826,2.29449,15z")
        )
        #expect(abs(multiAtURL.latitude - 48.85826) < 1e-6)
        #expect(abs(multiAtURL.longitude - 2.29449) < 1e-6)
    }

    // MARK: - Rejections

    @Test("Rejects out-of-range, non-finite, malformed, and garbage inputs")
    func rejectsInvalidInputs() {
        let invalidInputs = [
            "91, 0",
            "-91, 0",
            "0, 181",
            "0, -181",
            "90.0001, 2.0",
            "0, 180.0001",
            "NaN, 0",
            "0, NaN",
            "Inf, 0",
            "0, -inf",
            "infinity, 2.0",
            "",
            "   \t\n  ",
            "Eiffel Tower, Paris",
            "48.85826",
            "48.85826, 2.29449, 10.0",
            "0x10, 0x20",
            #"48°60'0"N 2°0'0"E"#,
            #"48°10'60"N 2°0'0"E"#,
            "48° N, 2° S",
            "-48° N, 2° E",
            "N 48° N, 2° E",
            "https://maps.apple.com/?ll=91,0",
            "https://www.google.com/maps/@0,181,15z",
        ]

        for input in invalidInputs {
            #expect(CoordinateParser.parse(input) == nil, "Expected nil for input: \(input)")
        }
    }

    // MARK: - POSIX Formatting Stability

    @Test("formatDecimal and formatCardinals produce stable POSIX strings")
    func posixFormattingStability() {
        let paris = GeoCoordinate(latitude: 48.85826, longitude: 2.29449)
        #expect(CoordinateParser.formatDecimal(paris) == "48.85826, 2.29449")
        #expect(CoordinateParser.formatDecimal(paris, precision: 2) == "48.86, 2.29")
        #expect(CoordinateParser.formatCardinals(paris) == "48.8583° N, 2.2945° E")

        let sf = GeoCoordinate(latitude: 37.7749, longitude: -122.4194)
        #expect(CoordinateParser.formatDecimal(sf, precision: 4) == "37.7749, -122.4194")
        #expect(CoordinateParser.formatCardinals(sf, precision: 4) == "37.7749° N, 122.4194° W")

        let sydney = GeoCoordinate(latitude: -33.8688, longitude: 151.2093)
        #expect(CoordinateParser.formatCardinals(sydney, precision: 4) == "33.8688° S, 151.2093° E")

        // Negative zero normalization
        let negZero = GeoCoordinate(latitude: -0.0, longitude: -0.0)
        #expect(CoordinateParser.formatDecimal(negZero) == "0.00000, 0.00000")
        #expect(CoordinateParser.formatCardinals(negZero) == "0.0000° N, 0.0000° E")

        // Precision clamping (0...8)
        #expect(CoordinateParser.formatDecimal(paris, precision: -5) == "49, 2")
        #expect(CoordinateParser.formatDecimal(paris, precision: 20) == "48.85826000, 2.29449000")
    }
}
