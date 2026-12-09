import Foundation
import Testing
@testable import WGPSCore

@Suite("TunnelRoutePlanner and Backend Error Details")
struct TunnelRoutePlannerTests {

    @Test("fastRoutes puts cached lastGood route first without duplicating defaults")
    func fastRoutesOrdering() {
        #expect(TunnelRoutePlanner.fastRoutes(lastGood: nil) == [
            .rppairing(49152),
            .remotexpc(58783),
        ])

        #expect(TunnelRoutePlanner.fastRoutes(lastGood: .remotexpc(58783)) == [
            .remotexpc(58783),
            .rppairing(49152),
        ])

        #expect(TunnelRoutePlanner.fastRoutes(lastGood: .rppairing(50412)) == [
            .rppairing(50412),
            .rppairing(49152),
            .remotexpc(58783),
        ])

        // Port 0 is never attempted.
        #expect(TunnelRoutePlanner.fastRoutes(lastGood: .rppairing(0)) == [
            .rppairing(49152),
            .remotexpc(58783),
        ])
    }

    @Test("fallbackRoutes prioritizes local-device ports, deduplicates, and excludes tried routes")
    func fallbackRoutesPrioritization() {
        let tried: Set<TunnelRoute> = [.rppairing(49152), .remotexpc(58783)]
        let routes = TunnelRoutePlanner.fallbackRoutes(
            discoveredPairingPorts: [
                DiscoveredServicePort(port: 51000, isLocalDevice: false),
                DiscoveredServicePort(port: 49152, isLocalDevice: true), // already tried
                DiscoveredServicePort(port: 50123, isLocalDevice: true),
                DiscoveredServicePort(port: 0, isLocalDevice: true),     // invalid port 0
                DiscoveredServicePort(port: 50123, isLocalDevice: false), // duplicate
            ],
            discoveredRSDPorts: [
                DiscoveredServicePort(port: 61000, isLocalDevice: false),
                DiscoveredServicePort(port: 59412, isLocalDevice: true),
                DiscoveredServicePort(port: 58783, isLocalDevice: true), // already tried
            ],
            excluding: tried
        )

        #expect(routes == [
            .rppairing(50123),
            .rppairing(51000),
            .remotexpc(59412),
            .remotexpc(61000),
        ])
    }

    @Test("TunnelRoute descriptions match diagnostic format")
    func routeDescriptions() {
        #expect(TunnelRoute.rppairing(49152).description == "pairing:49152")
        #expect(TunnelRoute.remotexpc(58783).description == "rsd:58783")
        #expect(TunnelRoute.rppairing(50123).port == 50123)
        #expect(TunnelRoute.remotexpc(59412).port == 59412)
    }

    @Test("LocationBackendError.detailed preserves base error text and appends non-empty detail")
    func backendErrorDetailedFormatting() {
        #expect(LocationBackendError.detailed(.tunnelCreate, detail: nil) == .tunnelCreate)
        #expect(LocationBackendError.detailed(.tunnelCreate, detail: "   \n ") == .tunnelCreate)

        let detailed = LocationBackendError.detailed(
            .tunnelCreate,
            detail: "IP 10.7.0.1: pairing:49152 → connection refused"
        )
        let text = detailed.localizedDescription
        #expect(text.contains("Could not open the developer tunnel"))
        #expect(text.contains("Detail: IP 10.7.0.1: pairing:49152 → connection refused"))
    }
}
