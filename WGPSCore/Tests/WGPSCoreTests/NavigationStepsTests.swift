import Foundation
import Testing
@testable import WGPSCore

@Suite("Bilingual Turn-by-Turn Navigation Steps & Vietnamese Junction Detection")
struct NavigationStepsTests {

    private static let hcmcOrigin = GeoCoordinate(latitude: 10.7769, longitude: 106.7009)

    // MARK: - SF Symbols

    @Test("Every ManeuverKind maps to its expected iOS 18+ safe SF Symbol")
    func maneuverSFSymbols() {
        #expect(ManeuverKind.depart.sfSymbol == "location.north.fill")
        #expect(ManeuverKind.straight.sfSymbol == "arrow.up")
        #expect(ManeuverKind.slightLeft.sfSymbol == "arrow.up.left")
        #expect(ManeuverKind.left.sfSymbol == "arrow.turn.up.left")
        #expect(ManeuverKind.sharpLeft.sfSymbol == "arrow.turn.down.left")
        #expect(ManeuverKind.slightRight.sfSymbol == "arrow.up.right")
        #expect(ManeuverKind.right.sfSymbol == "arrow.turn.up.right")
        #expect(ManeuverKind.sharpRight.sfSymbol == "arrow.turn.down.right")
        #expect(ManeuverKind.uTurn.sfSymbol == "arrow.uturn.down")
        #expect(ManeuverKind.roundabout.sfSymbol == "arrow.clockwise.circle.fill")
        #expect(ManeuverKind.merge.sfSymbol == "arrow.merge")
        #expect(ManeuverKind.arrive.sfSymbol == "flag.checkered")
        #expect(ManeuverKind.allCases.count == 12)
    }

    // MARK: - English & Vietnamese ManeuverKind.infer

    @Test("Infers English and Vietnamese maneuvers accurately without street-name false positives")
    func bilingualManeuverInference() {
        // Arrival (must take precedence over "right"/"left" side hints)
        #expect(ManeuverKind.infer(from: "Arrive at destination") == .arrive)
        #expect(ManeuverKind.infer(from: "The destination is on your right") == .arrive)
        #expect(ManeuverKind.infer(from: "Arrive at destination on the left") == .arrive)
        #expect(ManeuverKind.infer(from: "Điểm đến ở bên phải của bạn") == .arrive)
        #expect(ManeuverKind.infer(from: "Bạn đã đến nơi") == .arrive)
        #expect(ManeuverKind.infer(from: "Đã tới nơi") == .arrive)

        // NFD decomposed Vietnamese diacritics & ASCII fallback
        let nfdArrival = "Điểm đến ở bên phải".decomposedStringWithCanonicalMapping
        #expect(ManeuverKind.infer(from: nfdArrival) == .arrive)
        #expect(ManeuverKind.infer(from: "Diem den o ben trai") == .arrive)

        // U-turn
        #expect(ManeuverKind.infer(from: "Make a U-turn at Main St") == .uTurn)
        #expect(ManeuverKind.infer(from: "U-turn onto Market St") == .uTurn)
        #expect(ManeuverKind.infer(from: "UTurn ahead") == .uTurn)
        #expect(ManeuverKind.infer(from: "Quay đầu tại đường Nguyễn Huệ") == .uTurn)
        #expect(ManeuverKind.infer(from: "Quay đầu".decomposedStringWithCanonicalMapping) == .uTurn)

        // Roundabout
        #expect(ManeuverKind.infer(from: "At the roundabout, take the 2nd exit") == .roundabout)
        #expect(ManeuverKind.infer(from: "Enter the rotary") == .roundabout)
        #expect(ManeuverKind.infer(from: "Take the 1st exit at the traffic circle") == .roundabout)
        #expect(ManeuverKind.infer(from: "Tại vòng xoay, đi theo lối ra thứ 2") == .roundabout)
        #expect(ManeuverKind.infer(from: "Vào vòng xuyến, rẽ phải") == .roundabout)
        #expect(ManeuverKind.infer(from: "Đi qua bùng binh ngã 6") == .roundabout)

        // Merge
        #expect(ManeuverKind.infer(from: "Merge onto I-280") == .merge)
        #expect(ManeuverKind.infer(from: "Merge left onto Highway 101") == .merge)
        #expect(ManeuverKind.infer(from: "Nhập làn vào đường Võ Văn Kiệt") == .merge)

        // Sharp left / sharp right
        #expect(ManeuverKind.infer(from: "Sharp left onto Pine St") == .sharpLeft)
        #expect(ManeuverKind.infer(from: "Rẽ ngoặt sang trái vào Lê Lợi") == .sharpLeft)
        #expect(ManeuverKind.infer(from: "Rẽ gắt sang trái") == .sharpLeft)
        #expect(ManeuverKind.infer(from: "Sharp right onto Oak Ave") == .sharpRight)
        #expect(ManeuverKind.infer(from: "Rẽ ngoặt sang phải vào Hai Bà Trưng") == .sharpRight)
        #expect(ManeuverKind.infer(from: "Rẽ gắt sang phải") == .sharpRight)

        // Slight / keep / bear left / right
        #expect(ManeuverKind.infer(from: "Slight left onto Broadway") == .slightLeft)
        #expect(ManeuverKind.infer(from: "Keep left to stay on US-101") == .slightLeft)
        #expect(ManeuverKind.infer(from: "Bear left toward Airport") == .slightLeft)
        #expect(ManeuverKind.infer(from: "Chếch sang trái vào đường Trường Chinh") == .slightLeft)
        #expect(ManeuverKind.infer(from: "Đi về phía bên trái") == .slightLeft)
        #expect(ManeuverKind.infer(from: "Giữ làn trái") == .slightLeft)
        #expect(ManeuverKind.infer(from: "Slight right onto Ramp") == .slightRight)
        #expect(ManeuverKind.infer(from: "Keep right at the fork") == .slightRight)
        #expect(ManeuverKind.infer(from: "Bear right onto 5th St") == .slightRight)
        #expect(ManeuverKind.infer(from: "Chếch sang phải vào Cộng Hòa") == .slightRight)
        #expect(ManeuverKind.infer(from: "Đi về phía bên phải") == .slightRight)
        #expect(ManeuverKind.infer(from: "Giữ làn phải") == .slightRight)

        // Left / right (English & Vietnamese, including opposing direction in street name)
        #expect(ManeuverKind.infer(from: "Turn left onto Main St") == .left)
        #expect(ManeuverKind.infer(from: "Turn right onto Left St") == .right)
        #expect(ManeuverKind.infer(from: "Turn left onto Right Ave") == .left)
        #expect(ManeuverKind.infer(from: "Left onto Folsom St") == .left)
        #expect(ManeuverKind.infer(from: "Right onto Mission St") == .right)
        #expect(ManeuverKind.infer(from: "Rẽ phải vào Lê Duẩn") == .right)
        #expect(ManeuverKind.infer(from: "Rẽ trái vào đường Nguyễn Huệ") == .left)
        #expect(ManeuverKind.infer(from: "Quẹo trái vào Võ Văn Tần") == .left)
        #expect(ManeuverKind.infer(from: "Quẹo phải vào Nam Kỳ Khởi Nghĩa") == .right)
        #expect(ManeuverKind.infer(from: "Rẽ phải vào Lê Duẩn".decomposedStringWithCanonicalMapping) == .right)

        // Word-boundary non-false-positives ("Wright St", "Turnberry Ln", "Right Ave", "Left Bank Rd")
        #expect(ManeuverKind.infer(from: "Continue on Wright St") == .straight)
        #expect(ManeuverKind.infer(from: "Continue on Wright St past Turnberry Ln") == .straight)
        #expect(ManeuverKind.infer(from: "Head north on Right Ave") == .straight)
        #expect(ManeuverKind.infer(from: "Continue straight onto Left Bank Rd") == .straight)

        // Straight / continue / head / proceed
        #expect(ManeuverKind.infer(from: "Continue on Market St") == .straight)
        #expect(ManeuverKind.infer(from: "Go straight") == .straight)
        #expect(ManeuverKind.infer(from: "Head north toward Downtown") == .straight)
        #expect(ManeuverKind.infer(from: "Proceed to the route") == .straight)
        #expect(ManeuverKind.infer(from: "Đi thẳng trên đường Lê Lợi") == .straight)
        #expect(ManeuverKind.infer(from: "Tiếp tục trên đường Pasteur") == .straight)
        #expect(ManeuverKind.infer(from: "Đi về hướng Bắc") == .straight)
    }

    @Test("Falls back to signed turn angle classification when instruction is empty or generic")
    func geometricAngleFallback() {
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: 165.0) == .uTurn)
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: -150.0) == .uTurn)
        #expect(ManeuverKind.infer(from: "Take exit 3", turnAngleDegrees: 130.0) == .sharpRight)
        #expect(ManeuverKind.infer(from: "Take exit 3", turnAngleDegrees: -115.0) == .sharpLeft)
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: 90.0) == .right)
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: -90.0) == .left)
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: 45.0) == .right)
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: -45.0) == .left)
        #expect(ManeuverKind.infer(from: "Follow road", turnAngleDegrees: 30.0) == .slightRight)
        #expect(ManeuverKind.infer(from: "Follow road", turnAngleDegrees: -20.0) == .slightLeft)
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: 19.0) == .straight)
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: -10.0) == .straight)
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: 0.0) == .straight)
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: nil) == .straight)
        #expect(ManeuverKind.infer(from: "", turnAngleDegrees: .nan) == .straight)
    }

    // MARK: - Street Name Extraction

    @Test("Extracts street names accurately for English and Vietnamese instructions")
    func streetNameExtraction() {
        #expect(NavigationStepBuilder.extractStreetName(from: "Turn right onto Main St") == "Main St")
        #expect(NavigationStepBuilder.extractStreetName(from: "Turn right onto Main St.") == "Main St")
        #expect(NavigationStepBuilder.extractStreetName(from: "Merge onto I-280 toward San Jose") == "I-280")
        #expect(NavigationStepBuilder.extractStreetName(from: "Head south toward Market St") == "Market St")
        #expect(NavigationStepBuilder.extractStreetName(from: "Rẽ trái vào đường Nguyễn Huệ") == "đường Nguyễn Huệ")
        #expect(NavigationStepBuilder.extractStreetName(from: "Rẽ phải vào Lê Duẩn") == "Lê Duẩn")
        #expect(NavigationStepBuilder.extractStreetName(from: "Đi tiếp trên đường Điện Biên Phủ") == "đường Điện Biên Phủ")
        #expect(NavigationStepBuilder.extractStreetName(from: "Đi về hướng Bắc trên đường Lê Lợi") == "đường Lê Lợi")
        #expect(NavigationStepBuilder.extractStreetName(from: "Đi về hướng Quận 1") == "Quận 1")
        #expect(NavigationStepBuilder.extractStreetName(from: "Rẽ phải vào đường Nguyễn Huệ về hướng Quận 1") == "đường Nguyễn Huệ")

        let nfdStreet = "Rẽ trái vào đường Nguyễn Huệ".decomposedStringWithCanonicalMapping
        #expect(NavigationStepBuilder.extractStreetName(from: nfdStreet) == "đường Nguyễn Huệ")

        #expect(NavigationStepBuilder.extractStreetName(from: "Make a U-turn") == nil)
        #expect(NavigationStepBuilder.extractStreetName(from: "The destination is on your right") == nil)
        #expect(NavigationStepBuilder.extractStreetName(from: "Turn right onto   ") == nil)
        #expect(NavigationStepBuilder.extractStreetName(from: "") == nil)
    }

    // MARK: - Step Building (MapKit Hints + GPX Fallback + No Duplicate Arrive)

    @Test("Builds ordered steps from MapKit hints, skips empty middle hints, sharpens generic hints, and avoids duplicate arrive")
    func buildStepsFromMapKitHints() throws {
        // 3-leg polyline: 450m North -> 90° Right (East) for 450m -> 90° Left (North) for 300m (total 1200m).
        let p0 = Self.hcmcOrigin
        let p1 = p0.destination(distanceMeters: 450.0, bearingDegrees: 0.0)
        let p2 = p1.destination(distanceMeters: 450.0, bearingDegrees: 90.0)
        let p3 = p2.destination(distanceMeters: 300.0, bearingDegrees: 0.0)

        // Intentionally unsorted hints, plus an empty middle hint and a generic hint at the second corner.
        let hints = [
            RouteStepHint(distanceFromStart: 900.0, instructions: "Take ramp", coordinate: p2),
            RouteStepHint(distanceFromStart: 0.0, instructions: "Head north on Lê Lợi", coordinate: p0),
            RouteStepHint(distanceFromStart: 600.0, instructions: "   ", coordinate: p1.destination(distanceMeters: 150.0, bearingDegrees: 90.0)),
            RouteStepHint(distanceFromStart: 450.0, instructions: "Rẽ phải vào Lê Duẩn", coordinate: p1),
        ]

        let route = SimulatedRoute.build(
            rawCoordinates: [p0, p1, p2, p3],
            stepHints: hints,
            expectedTravelTime: 180.0,
            name: "Lê Duẩn"
        )

        #expect(route.name == "Lê Duẩn")
        #expect(route.navigationSteps.count == 4)

        let s0 = route.navigationSteps[0]
        #expect(s0.id == 0)
        #expect(s0.startDistance == 0.0)
        #expect(abs(s0.stepDistance - 450.0) < 1.0)
        #expect(s0.maneuver == .straight)

        let s1 = route.navigationSteps[1]
        #expect(s1.id == 1)
        #expect(abs(s1.startDistance - 450.0) < 1.0)
        #expect(abs(s1.stepDistance - 450.0) < 1.0)
        #expect(s1.maneuver == .right)
        #expect(s1.streetName == "Lê Duẩn")

        // Generic "Take ramp" at 900m sharpened by the polyline's -90° left turn.
        let s2 = route.navigationSteps[2]
        #expect(s2.id == 2)
        #expect(abs(s2.startDistance - 900.0) < 1.0)
        #expect(abs(s2.stepDistance - 300.0) < 2.0)
        #expect(s2.maneuver == .left)

        // Auto-appended final .arrive step at totalDistance.
        let s3 = route.navigationSteps[3]
        #expect(s3.id == 3)
        #expect(abs(s3.startDistance - route.totalDistance) < 0.5)
        #expect(s3.stepDistance == 0.0)
        #expect(s3.maneuver == .arrive)

        // Verify NO duplicate .arrive when last hint is already an arrival instruction (English or Vietnamese).
        let hintsWithVietnameseArrival = hints + [
            RouteStepHint(distanceFromStart: route.totalDistance, instructions: "Điểm đến ở bên phải của bạn", coordinate: p3),
        ]
        let routeWithArrival = SimulatedRoute.build(
            rawCoordinates: [p0, p1, p2, p3],
            stepHints: hintsWithVietnameseArrival,
            expectedTravelTime: 180.0
        )
        #expect(routeWithArrival.navigationSteps.count == 4)
        #expect(routeWithArrival.navigationSteps.filter { $0.maneuver == .arrive }.count == 1)
        #expect(routeWithArrival.navigationSteps.last?.instruction == "Điểm đến ở bên phải của bạn")
    }

    @Test("Synthesizes depart, signed-angle junction turns, and arrive for GPX routes without step hints")
    func gpxFallbackStepSynthesis() throws {
        // 90° LEFT turn: 300m North -> 300m West
        let start = Self.hcmcOrigin
        let leftCorner = start.destination(distanceMeters: 300.0, bearingDegrees: 0.0)
        let leftEnd = leftCorner.destination(distanceMeters: 300.0, bearingDegrees: 270.0)
        let leftRoute = SimulatedRoute.build(rawCoordinates: [start, leftCorner, leftEnd])

        #expect(leftRoute.navigationSteps.count == 3)
        #expect(leftRoute.navigationSteps[0].maneuver == .depart)
        #expect(leftRoute.navigationSteps[0].startDistance == 0.0)
        #expect(leftRoute.navigationSteps[1].maneuver == .left)
        #expect(abs(leftRoute.navigationSteps[1].startDistance - 300.0) < 12.0)
        #expect(leftRoute.navigationSteps[2].maneuver == .arrive)
        #expect(abs(leftRoute.navigationSteps[2].startDistance - leftRoute.totalDistance) < 0.5)

        // 90° RIGHT turn: 300m North -> 300m East
        let rightEnd = leftCorner.destination(distanceMeters: 300.0, bearingDegrees: 90.0)
        let rightRoute = SimulatedRoute.build(rawCoordinates: [start, leftCorner, rightEnd])

        #expect(rightRoute.navigationSteps.count == 3)
        #expect(rightRoute.navigationSteps[0].maneuver == .depart)
        #expect(rightRoute.navigationSteps[1].maneuver == .right)
        #expect(rightRoute.navigationSteps[2].maneuver == .arrive)

        // Degenerate empty / 1-point routes return empty steps
        #expect(SimulatedRoute.build(rawCoordinates: []).navigationSteps.isEmpty)
        #expect(SimulatedRoute.build(rawCoordinates: [start]).navigationSteps.isEmpty)
    }

    // MARK: - Live Progress Countdown

    @Test("NavigationStepBuilder.progress counts down to upcoming turn, advances past turns, and locks on arrival")
    func liveProgressCountdown() throws {
        let p0 = Self.hcmcOrigin
        let p1 = p0.destination(distanceMeters: 450.0, bearingDegrees: 0.0)
        let p2 = p1.destination(distanceMeters: 450.0, bearingDegrees: 90.0)
        let p3 = p2.destination(distanceMeters: 300.0, bearingDegrees: 0.0)

        let steps = [
            NavigationStep(id: 0, startDistance: 0.0, stepDistance: 450.0, instruction: "Depart", maneuver: .depart, coordinate: p0),
            NavigationStep(id: 1, startDistance: 450.0, stepDistance: 450.0, instruction: "Turn right onto Lê Duẩn", streetName: "Lê Duẩn", maneuver: .right, coordinate: p1),
            NavigationStep(id: 2, startDistance: 900.0, stepDistance: 300.0, instruction: "Turn left onto Hai Bà Trưng", streetName: "Hai Bà Trưng", maneuver: .left, coordinate: p2),
            NavigationStep(id: 3, startDistance: 1200.0, stepDistance: 0.0, instruction: "Arrive at destination", maneuver: .arrive, coordinate: p3),
        ]
        let total = 1200.0

        // Empty steps -> nil
        #expect(NavigationStepBuilder.progress(for: [], atDistance: 0.0, totalDistance: total) == nil)

        // Start (0m): skips 0m depart step and targets upcoming turn at 450m
        let atStart = try #require(NavigationStepBuilder.progress(for: steps, atDistance: 0.0, totalDistance: total))
        #expect(atStart.currentStepIndex == 1)
        #expect(atStart.currentStep.maneuver == .right)
        #expect(abs(atStart.distanceToManeuver - 450.0) < 1e-6)
        #expect(atStart.nextStep?.id == 2)
        #expect(atStart.remainingStepsCount == 2)

        // Mid-approach (200m): upcoming turn at 450m with 250m remaining + nextStep
        let at200 = try #require(NavigationStepBuilder.progress(for: steps, atDistance: 200.0, totalDistance: total))
        #expect(at200.currentStepIndex == 1)
        #expect(at200.currentStep.instruction == "Turn right onto Lê Duẩn")
        #expect(abs(at200.distanceToManeuver - 250.0) < 1e-6)
        #expect(at200.nextStep?.id == 2)
        #expect(at200.remainingStepsCount == 2)

        // Just before turn (446m): still targeting 450m turn (4m > 3m threshold)
        let at446 = try #require(NavigationStepBuilder.progress(for: steps, atDistance: 446.0, totalDistance: total))
        #expect(at446.currentStepIndex == 1)
        #expect(abs(at446.distanceToManeuver - 4.0) < 1e-6)

        // Post-turn advance (460m): advances cleanly to 900m left turn with 440m remaining
        let at460 = try #require(NavigationStepBuilder.progress(for: steps, atDistance: 460.0, totalDistance: total))
        #expect(at460.currentStepIndex == 2)
        #expect(at460.currentStep.maneuver == .left)
        #expect(abs(at460.distanceToManeuver - 440.0) < 1e-6)
        #expect(at460.nextStep?.id == 3)
        #expect(at460.remainingStepsCount == 1)

        // Approaching final arrival (950m): targets .arrive at 1200m with 250m remaining
        let at950 = try #require(NavigationStepBuilder.progress(for: steps, atDistance: 950.0, totalDistance: total))
        #expect(at950.currentStepIndex == 3)
        #expect(at950.currentStep.maneuver == .arrive)
        #expect(abs(at950.distanceToManeuver - 250.0) < 1e-6)
        #expect(at950.nextStep == nil)
        #expect(at950.remainingStepsCount == 0)

        // Within arrival threshold (1197m) and exact arrival (1200m)
        for arrivalDist in [1196.0, 1197.5, 1200.0, 1250.0] {
            let arrived = try #require(NavigationStepBuilder.progress(for: steps, atDistance: arrivalDist, totalDistance: total))
            #expect(arrived.currentStepIndex == 3)
            #expect(arrived.currentStep.maneuver == .arrive)
            #expect(arrived.distanceToManeuver == 0.0)
            #expect(arrived.nextStep == nil)
            #expect(arrived.remainingStepsCount == 0)
        }

        // Edge case: all steps have startDistance <= distanceTraveled + 3.0 before arrival threshold
        let singleStep = [
            NavigationStep(id: 0, startDistance: 0.0, stepDistance: 100.0, instruction: "Arrive at destination", maneuver: .arrive, coordinate: p0),
        ]
        let midSingle = try #require(NavigationStepBuilder.progress(for: singleStep, atDistance: 40.0, totalDistance: 100.0))
        #expect(midSingle.currentStepIndex == 0)
        #expect(abs(midSingle.distanceToManeuver - 60.0) < 1e-6)
        #expect(midSingle.nextStep == nil)
        #expect(midSingle.remainingStepsCount == 0)

        // Looping reset (wrapping back to 0m) & non-finite safety
        let looped = try #require(NavigationStepBuilder.progress(for: steps, atDistance: -5.0, totalDistance: total))
        #expect(looped.currentStepIndex == 1)
        #expect(abs(looped.distanceToManeuver - 450.0) < 1e-6)
    }

    // MARK: - Vietnamese Junction & Arrival Detection in RouteJunctionDetector

    @Test("RouteJunctionDetector recognizes Vietnamese junction hints and ignores Vietnamese arrival hints")
    func vietnameseJunctionAndArrivalDetection() {
        let end = Self.hcmcOrigin.destination(distanceMeters: 1200.0, bearingDegrees: 0.0)
        let vietnameseJunctionHints = [
            RouteStepHint(
                distanceFromStart: 150.0,
                instructions: "Rẽ phải vào Lê Duẩn",
                coordinate: Self.hcmcOrigin.destination(distanceMeters: 150.0, bearingDegrees: 0.0)
            ),
            RouteStepHint(
                distanceFromStart: 300.0,
                instructions: "Quẹo trái vào Võ Văn Tần",
                coordinate: Self.hcmcOrigin.destination(distanceMeters: 300.0, bearingDegrees: 0.0)
            ),
            RouteStepHint(
                distanceFromStart: 450.0,
                instructions: "Tại vòng xoay, đi theo lối ra thứ 2",
                coordinate: Self.hcmcOrigin.destination(distanceMeters: 450.0, bearingDegrees: 0.0)
            ),
            RouteStepHint(
                distanceFromStart: 600.0,
                instructions: "Quay đầu tại ngã tư",
                coordinate: Self.hcmcOrigin.destination(distanceMeters: 600.0, bearingDegrees: 0.0)
            ),
            RouteStepHint(
                distanceFromStart: 750.0,
                instructions: "Nhập làn vào cao tốc",
                coordinate: Self.hcmcOrigin.destination(distanceMeters: 750.0, bearingDegrees: 0.0)
            ),
            RouteStepHint(
                distanceFromStart: 900.0,
                instructions: "Chếch sang phải tại giao lộ".decomposedStringWithCanonicalMapping,
                coordinate: Self.hcmcOrigin.destination(distanceMeters: 900.0, bearingDegrees: 0.0)
            ),
        ]

        let route = SimulatedRoute.build(
            rawCoordinates: [Self.hcmcOrigin, end],
            stepHints: vietnameseJunctionHints
        )
        #expect(route.events.count == 6)
        #expect(route.events.allSatisfy { $0.kind == .junction && $0.isStopCandidate })

        // Vietnamese arrival and straight-continuation instructions must NOT trigger junctions
        let nonJunctionHints = [
            RouteStepHint(
                distanceFromStart: 200.0,
                instructions: "Điểm đến ở bên phải của bạn",
                coordinate: Self.hcmcOrigin.destination(distanceMeters: 200.0, bearingDegrees: 0.0)
            ),
            RouteStepHint(
                distanceFromStart: 400.0,
                instructions: "Bạn đã đến nơi".decomposedStringWithCanonicalMapping,
                coordinate: Self.hcmcOrigin.destination(distanceMeters: 400.0, bearingDegrees: 0.0)
            ),
            RouteStepHint(
                distanceFromStart: 600.0,
                instructions: "Đã tới nơi",
                coordinate: Self.hcmcOrigin.destination(distanceMeters: 600.0, bearingDegrees: 0.0)
            ),
            RouteStepHint(
                distanceFromStart: 800.0,
                instructions: "Đi tiếp trên đường Nguyễn Huệ",
                coordinate: Self.hcmcOrigin.destination(distanceMeters: 800.0, bearingDegrees: 0.0)
            ),
        ]

        let cleanRoute = SimulatedRoute.build(
            rawCoordinates: [Self.hcmcOrigin, end],
            stepHints: nonJunctionHints
        )
        #expect(cleanRoute.events.isEmpty)
    }

    @Test("SimulatedRoute Codable round-trips name and navigationSteps and decodes legacy v1.0 JSON")
    func simulatedRouteCodableCompatibility() throws {
        let p0 = Self.hcmcOrigin
        let p1 = p0.destination(distanceMeters: 200.0, bearingDegrees: 0.0)
        let original = SimulatedRoute.build(
            rawCoordinates: [p0, p1],
            expectedTravelTime: 25.0,
            name: "Via Điện Biên Phủ"
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SimulatedRoute.self, from: data)
        #expect(decoded == original)
        #expect(decoded.name == "Via Điện Biên Phủ")
        #expect(decoded.navigationSteps.count == 2)

        // Legacy JSON missing `name` and `navigationSteps`
        let legacyJSON = """
        {
          "coordinates": [{"latitude": 10.7769, "longitude": 106.7009}],
          "cumulativeDistances": [0.0],
          "totalDistance": 0.0,
          "expectedTravelTime": 0.0,
          "events": [],
          "suggestedDriveSpeedMPS": 11.1
        }
        """
        let legacyDecoded = try JSONDecoder().decode(SimulatedRoute.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.name == "")
        #expect(legacyDecoded.navigationSteps.isEmpty)
    }

    // MARK: - Critic #51 Regressions

    @Test("Regression #51.1: Arrival countdown stays strictly monotonic even when arrival hint trails totalDistance")
    func arrivalCountdownMonotonicNearDestination() throws {
        let p0 = Self.hcmcOrigin
        let p1 = p0.destination(distanceMeters: 600.0, bearingDegrees: 0.0)
        let p2 = p1.destination(distanceMeters: 600.0, bearingDegrees: 90.0)

        // MapKit arrival step starting early at 1150m on a 1200m route
        let earlyArrivalCoord = p1.destination(distanceMeters: 550.0, bearingDegrees: 90.0)
        let hints = [
            RouteStepHint(distanceFromStart: 0.0, instructions: "Head north on Lê Lợi", coordinate: p0),
            RouteStepHint(distanceFromStart: 600.0, instructions: "Turn right onto Lê Duẩn", coordinate: p1),
            RouteStepHint(distanceFromStart: 1150.0, instructions: "The destination is on your right", coordinate: earlyArrivalCoord),
        ]
        let route = SimulatedRoute.build(rawCoordinates: [p0, p1, p2], stepHints: hints)

        let lastStep = try #require(route.navigationSteps.last)
        #expect(lastStep.maneuver == .arrive)
        #expect(abs(lastStep.startDistance - route.totalDistance) < 1e-6)
        #expect(lastStep.stepDistance == 0.0)
        #expect(lastStep.coordinate == route.coordinates.last)

        var previousBuiltDistance = Double.infinity
        for d in stride(from: 1000.0, through: route.totalDistance, by: 1.0) {
            let progress = try #require(
                NavigationStepBuilder.progress(
                    for: route.navigationSteps,
                    atDistance: d,
                    totalDistance: route.totalDistance
                )
            )
            #expect(progress.distanceToManeuver <= previousBuiltDistance + 1e-9)
            previousBuiltDistance = progress.distanceToManeuver
        }

        // Manually constructed steps with trailing arrival startDistance (1150m on 1200m route)
        let manualSteps = [
            NavigationStep(id: 0, startDistance: 0.0, stepDistance: 600.0, instruction: "Depart", maneuver: .depart, coordinate: p0),
            NavigationStep(id: 1, startDistance: 600.0, stepDistance: 550.0, instruction: "Turn right onto Lê Duẩn", maneuver: .right, coordinate: p1),
            NavigationStep(id: 2, startDistance: 1150.0, stepDistance: 50.0, instruction: "Điểm đến ở bên phải của bạn", maneuver: .arrive, coordinate: earlyArrivalCoord),
        ]
        let at1146 = try #require(NavigationStepBuilder.progress(for: manualSteps, atDistance: 1146.0, totalDistance: 1200.0))
        let at1148 = try #require(NavigationStepBuilder.progress(for: manualSteps, atDistance: 1148.0, totalDistance: 1200.0))
        #expect(abs(at1146.distanceToManeuver - 54.0) < 1e-6)
        #expect(abs(at1148.distanceToManeuver - 52.0) < 1e-6)

        var previousManualDistance = Double.infinity
        for d in stride(from: 1100.0, through: 1200.0, by: 1.0) {
            let progress = try #require(
                NavigationStepBuilder.progress(for: manualSteps, atDistance: d, totalDistance: 1200.0)
            )
            #expect(progress.distanceToManeuver <= previousManualDistance + 1e-9)
            previousManualDistance = progress.distanceToManeuver
        }
    }

    @Test("Regression #51.2 & #51.3: 'arrived', street-name false positives, and Vietnamese 'Rẽ sang'/'Giữ bên' phrasings")
    func criticStreetNameAndPhrasingRegressions() {
        // #51.2: "arrived"
        #expect(ManeuverKind.infer(from: "You have arrived on the right") == .arrive)
        #expect(ManeuverKind.infer(from: "You have arrived at your stop") == .arrive)

        // #51.3: Street names must NOT override maneuver classification
        #expect(ManeuverKind.infer(from: "Continue on Rotary Ave") == .straight)
        #expect(ManeuverKind.infer(from: "Turn left onto Rotary Dr") == .left)
        #expect(ManeuverKind.infer(from: "Turn right onto Merge Way") == .right)
        #expect(ManeuverKind.infer(from: "Turn left onto Bear Right Rd") == .left)
        #expect(ManeuverKind.infer(from: "Continue on Cross St") == .straight)
        #expect(ManeuverKind.infer(from: "Continue on Rotary Dr") == .straight)

        // #51.3: Vietnamese MapKit phrasings ("Rẽ sang trái/phải", "Giữ bên trái/phải", "Đi vào vòng xoay")
        #expect(ManeuverKind.infer(from: "Rẽ sang trái vào Nguyễn Huệ") == .left)
        #expect(ManeuverKind.infer(from: "Rẽ sang phải vào Lê Lợi") == .right)
        #expect(ManeuverKind.infer(from: "Re sang trai vao Nguyen Hue") == .left)
        #expect(ManeuverKind.infer(from: "Giữ bên trái để tiếp tục trên QL1A") == .slightLeft)
        #expect(ManeuverKind.infer(from: "Giữ bên phải để đi tiếp") == .slightRight)
        #expect(ManeuverKind.infer(from: "Giu ben trai de tiep tuc tren QL1A") == .slightLeft)
        #expect(ManeuverKind.infer(from: "Đi vào vòng xoay") == .roundabout)
        #expect(ManeuverKind.infer(from: "Đi vào bùng binh") == .roundabout)

        // RouteJunctionDetector: non-junction street names & "arrived" must produce 0 junctions
        let end = Self.hcmcOrigin.destination(distanceMeters: 1200.0, bearingDegrees: 0.0)
        let falsePositiveHints = [
            RouteStepHint(distanceFromStart: 150.0, instructions: "You have arrived on the right", coordinate: Self.hcmcOrigin.destination(distanceMeters: 150.0, bearingDegrees: 0.0)),
            RouteStepHint(distanceFromStart: 300.0, instructions: "Continue on Right Ave", coordinate: Self.hcmcOrigin.destination(distanceMeters: 300.0, bearingDegrees: 0.0)),
            RouteStepHint(distanceFromStart: 450.0, instructions: "Head north on Left Bank Rd", coordinate: Self.hcmcOrigin.destination(distanceMeters: 450.0, bearingDegrees: 0.0)),
            RouteStepHint(distanceFromStart: 600.0, instructions: "Continue on Cross St", coordinate: Self.hcmcOrigin.destination(distanceMeters: 600.0, bearingDegrees: 0.0)),
            RouteStepHint(distanceFromStart: 750.0, instructions: "Continue on Rotary Dr", coordinate: Self.hcmcOrigin.destination(distanceMeters: 750.0, bearingDegrees: 0.0)),
        ]
        let cleanRoute = SimulatedRoute.build(rawCoordinates: [Self.hcmcOrigin, end], stepHints: falsePositiveHints)
        #expect(cleanRoute.events.isEmpty)

        // RouteJunctionDetector: Vietnamese "Rẽ sang" and "Giữ bên" hints MUST produce junctions
        let vietnameseActionHints = [
            RouteStepHint(distanceFromStart: 200.0, instructions: "Rẽ sang trái vào Nguyễn Huệ", coordinate: Self.hcmcOrigin.destination(distanceMeters: 200.0, bearingDegrees: 0.0)),
            RouteStepHint(distanceFromStart: 450.0, instructions: "Rẽ sang phải vào Lê Lợi", coordinate: Self.hcmcOrigin.destination(distanceMeters: 450.0, bearingDegrees: 0.0)),
            RouteStepHint(distanceFromStart: 700.0, instructions: "Giữ bên trái để tiếp tục trên QL1A", coordinate: Self.hcmcOrigin.destination(distanceMeters: 700.0, bearingDegrees: 0.0)),
            RouteStepHint(distanceFromStart: 950.0, instructions: "Giữ bên phải để đi tiếp", coordinate: Self.hcmcOrigin.destination(distanceMeters: 950.0, bearingDegrees: 0.0)),
        ]
        let vnRoute = SimulatedRoute.build(rawCoordinates: [Self.hcmcOrigin, end], stepHints: vietnameseActionHints)
        #expect(vnRoute.events.count == 4)
        #expect(vnRoute.events.allSatisfy { $0.kind == .junction && $0.isStopCandidate })
    }

    @Test("Regression #51.4: Skips synthetic 0m Depart when empty first hint is followed by a real 0m hint")
    func noDuplicateZeroMeterDepartStep() {
        let p0 = Self.hcmcOrigin
        let p1 = p0.destination(distanceMeters: 450.0, bearingDegrees: 0.0)
        let p2 = p1.destination(distanceMeters: 450.0, bearingDegrees: 90.0)

        let hintsWithRealStart = [
            RouteStepHint(distanceFromStart: 0.0, instructions: "", coordinate: p0),
            RouteStepHint(distanceFromStart: 0.0, instructions: "Head north on Market St", coordinate: p0),
            RouteStepHint(distanceFromStart: 450.0, instructions: "Turn right onto 2nd St", coordinate: p1),
        ]
        let route = SimulatedRoute.build(rawCoordinates: [p0, p1, p2], stepHints: hintsWithRealStart)
        #expect(route.navigationSteps.count == 3)
        #expect(route.navigationSteps[0].instruction == "Head north on Market St")
        #expect(route.navigationSteps[0].startDistance == 0.0)
        #expect(route.navigationSteps[1].maneuver == .right)
        #expect(route.navigationSteps[2].maneuver == .arrive)

        // When no subsequent 0m hint exists, empty first hint still synthesizes "Depart"
        let hintsWithoutRealStart = [
            RouteStepHint(distanceFromStart: 0.0, instructions: "", coordinate: p0),
            RouteStepHint(distanceFromStart: 450.0, instructions: "Turn right onto 2nd St", coordinate: p1),
        ]
        let departRoute = SimulatedRoute.build(rawCoordinates: [p0, p1, p2], stepHints: hintsWithoutRealStart)
        #expect(departRoute.navigationSteps.count == 3)
        #expect(departRoute.navigationSteps[0].maneuver == .depart)
        #expect(departRoute.navigationSteps[0].instruction == "Depart")
    }
}
