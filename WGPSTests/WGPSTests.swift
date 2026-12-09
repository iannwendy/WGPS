import Foundation
import XCTest
@testable import WGPS
import WGPSCore

final class WGPSTests: XCTestCase {
    private var previousTunnelIP: String?

    override func setUp() {
        super.setUp()
        previousTunnelIP = UserDefaults.standard.string(forKey: TunnelConfig.defaultsKey)
    }

    override func tearDown() {
        if let previousTunnelIP {
            UserDefaults.standard.set(previousTunnelIP, forKey: TunnelConfig.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: TunnelConfig.defaultsKey)
        }
        super.tearDown()
    }

    func testLocalDevVPNReturnSchemeIsWGPS() {
        XCTAssertEqual(LocalDevVPN.enableURL.absoluteString, "localdevvpn://enable?scheme=wgps")
        XCTAssertEqual(LocalDevVPN.detectURL.absoluteString, "localdevvpn://")
    }

    func testTunnelConfigDefaultsAndCIDRNormalization() {
        XCTAssertEqual(TunnelConfig.defaultsKey, "wgps.targetDeviceIP")
        UserDefaults.standard.removeObject(forKey: TunnelConfig.defaultsKey)
        XCTAssertEqual(TunnelConfig.targetIP, "10.7.0.1")

        TunnelConfig.setTargetIP(" 10.7.0.5/32 ")
        XCTAssertEqual(TunnelConfig.targetIP, "10.7.0.5")
    }

    func testSavedPlaceKeysAndRoundTrip() {
        XCTAssertEqual(SavedPlace.favoritesKey, "wgps.favorites")
        XCTAssertEqual(SavedPlace.recentsKey, "wgps.recents")

        let key = "wgps.tests.savedPlaces.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }

        let sample = [
            SavedPlace(name: "Cupertino", latitude: 37.3349, longitude: -122.0090),
            SavedPlace(name: "Ho Chi Minh City", latitude: 10.7769, longitude: 106.7009)
        ]
        SavedPlace.save(sample, key: key)
        XCTAssertEqual(SavedPlace.load(key: key), sample)
    }

    func testImportGPXNotificationNameRebranded() {
        XCTAssertEqual(Notification.Name.wgpsImportGPX.rawValue, "wgpsImportGPX")
    }

    func testAppBundleInfoRebranded() {
        let bundle = Bundle(for: PairCallbackBox.self)
        if let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String {
            XCTAssertEqual(displayName, "WGPS")
        }
        if let bundleID = bundle.bundleIdentifier {
            XCTAssertEqual(bundleID, "com.iannwendy.wgps")
        }
    }
}
