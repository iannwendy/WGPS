import Foundation

/// Turn-by-turn navigation maneuver classification supporting English and Vietnamese MapKit instructions
/// as well as geometric polyline-angle fallback for GPX and custom routes.
public enum ManeuverKind: String, Codable, Sendable, Equatable, CaseIterable {
    case depart
    case straight
    case slightLeft
    case left
    case sharpLeft
    case slightRight
    case right
    case sharpRight
    case uTurn
    case roundabout
    case merge
    case arrive

    /// iOS 18+ safe SF Symbol name representing this maneuver.
    public var sfSymbol: String {
        switch self {
        case .depart:
            return "location.north.fill"
        case .straight:
            return "arrow.up"
        case .slightLeft:
            return "arrow.up.left"
        case .left:
            return "arrow.turn.up.left"
        case .sharpLeft:
            return "arrow.turn.down.left"
        case .slightRight:
            return "arrow.up.right"
        case .right:
            return "arrow.turn.up.right"
        case .sharpRight:
            return "arrow.turn.down.right"
        case .uTurn:
            return "arrow.uturn.down"
        case .roundabout:
            return "arrow.clockwise.circle.fill"
        case .merge:
            return "arrow.merge"
        case .arrive:
            return "flag.checkered"
        }
    }

    /// Infers a `ManeuverKind` from an English or Vietnamese navigation instruction, falling back to
    /// a signed polyline turn angle (`-180...180`, positive = right, negative = left) when the
    /// instruction is empty or generic.
    public static func infer(from instruction: String, turnAngleDegrees: Double? = nil) -> ManeuverKind {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let normalized = TextMatcher.normalizeNFC(trimmed)
            let folded = TextMatcher.foldVietnameseASCII(normalized)

            // 1. Arrival (checked first on full instruction so "The destination is on your right" /
            //    "You have arrived on the right" / "Điểm đến ở bên phải của bạn" always classify as .arrive).
            if TextMatcher.matches(normalized, pattern: arrivalPattern)
                || TextMatcher.matches(folded, pattern: arrivalASCIIPattern)
            {
                return .arrive
            }

            // Evaluate directional/maneuver keywords (steps 2–8) on the maneuver action clause
            // (excluding the target street name after "onto "/"toward "/"on "/"vào "/"trên ")
            // so street names like "Rotary Dr", "Merge Way", "Bear Right Rd", or "Right Ave"
            // never override the actual maneuver.
            let actionClause = TextMatcher.maneuverActionClause(from: normalized)
            let foldedActionClause = TextMatcher.foldVietnameseASCII(actionClause)

            // 2. U-turn
            if TextMatcher.matches(actionClause, pattern: uTurnPattern)
                || TextMatcher.matches(foldedActionClause, pattern: uTurnASCIIPattern)
            {
                return .uTurn
            }

            // 3. Roundabout
            if TextMatcher.matches(actionClause, pattern: roundaboutPattern)
                || TextMatcher.matches(foldedActionClause, pattern: roundaboutASCIIPattern)
            {
                return .roundabout
            }

            // 4. Merge
            if TextMatcher.matches(actionClause, pattern: mergePattern)
                || TextMatcher.matches(foldedActionClause, pattern: mergeASCIIPattern)
            {
                return .merge
            }

            // 5. Sharp left / sharp right
            let sharpLeftHit = firstMatchOffset(
                normalized: actionClause,
                folded: foldedActionClause,
                pattern: sharpLeftPattern,
                asciiPattern: sharpLeftASCIIPattern
            )
            let sharpRightHit = firstMatchOffset(
                normalized: actionClause,
                folded: foldedActionClause,
                pattern: sharpRightPattern,
                asciiPattern: sharpRightASCIIPattern
            )
            if let winner = earlierSide(leftOffset: sharpLeftHit, rightOffset: sharpRightHit) {
                return winner == .left ? .sharpLeft : .sharpRight
            }

            // 6. Slight / keep / bear left / right
            let slightLeftHit = firstMatchOffset(
                normalized: actionClause,
                folded: foldedActionClause,
                pattern: slightLeftPattern,
                asciiPattern: slightLeftASCIIPattern
            )
            let slightRightHit = firstMatchOffset(
                normalized: actionClause,
                folded: foldedActionClause,
                pattern: slightRightPattern,
                asciiPattern: slightRightASCIIPattern
            )
            if let winner = earlierSide(leftOffset: slightLeftHit, rightOffset: slightRightHit) {
                return winner == .left ? .slightLeft : .slightRight
            }

            // 7. Explicit left / right verb phrases
            let explicitLeftHit = firstMatchOffset(
                normalized: actionClause,
                folded: foldedActionClause,
                pattern: explicitLeftPattern,
                asciiPattern: explicitLeftASCIIPattern
            )
            let explicitRightHit = firstMatchOffset(
                normalized: actionClause,
                folded: foldedActionClause,
                pattern: explicitRightPattern,
                asciiPattern: explicitRightASCIIPattern
            )
            if let winner = earlierSide(leftOffset: explicitLeftHit, rightOffset: explicitRightHit) {
                return winner == .left ? .left : .right
            }

            // 8. Bare word-bounded English "left"/"right" on the maneuver action clause
            let bareLeftHit = TextMatcher.firstMatchOffset(in: actionClause, pattern: bareLeftPattern)
            let bareRightHit = TextMatcher.firstMatchOffset(in: actionClause, pattern: bareRightPattern)
            if let winner = earlierSide(leftOffset: bareLeftHit, rightOffset: bareRightHit) {
                return winner == .left ? .left : .right
            }

            // 9. Explicit depart
            if TextMatcher.matches(normalized, pattern: departPattern)
                || TextMatcher.matches(folded, pattern: departASCIIPattern)
            {
                return .depart
            }

            // 10. Straight / continue / head / proceed
            if TextMatcher.matches(normalized, pattern: straightPattern)
                || TextMatcher.matches(folded, pattern: straightASCIIPattern)
            {
                return .straight
            }
        }

        // 11. Geometric fallback when instruction is empty or generic.
        if let angle = turnAngleDegrees, angle.isFinite {
            return classify(turnAngleDegrees: angle)
        }

        return .straight
    }

    // MARK: - Internal Helpers

    static func classify(turnAngleDegrees angle: Double) -> ManeuverKind {
        guard angle.isFinite else { return .straight }
        let normalized = GeoCoordinate.shortestAngleDelta(from: 0.0, to: angle)
        let magnitude = abs(normalized)

        if magnitude >= 150.0 {
            return .uTurn
        } else if magnitude >= 115.0 {
            return normalized >= 0.0 ? .sharpRight : .sharpLeft
        } else if magnitude >= 45.0 {
            return normalized >= 0.0 ? .right : .left
        } else if magnitude >= 20.0 {
            return normalized >= 0.0 ? .slightRight : .slightLeft
        } else {
            return .straight
        }
    }

    var defaultInstruction: String {
        switch self {
        case .depart:
            return "Depart"
        case .straight:
            return "Continue straight"
        case .slightLeft:
            return "Slight left"
        case .left:
            return "Turn left"
        case .sharpLeft:
            return "Sharp left"
        case .slightRight:
            return "Slight right"
        case .right:
            return "Turn right"
        case .sharpRight:
            return "Sharp right"
        case .uTurn:
            return "Make a U-turn"
        case .roundabout:
            return "Enter roundabout"
        case .merge:
            return "Merge"
        case .arrive:
            return "Arrive at destination"
        }
    }

    // MARK: - Private Matching Patterns

    private enum TurnSide {
        case left
        case right
    }

    private static func earlierSide(leftOffset: Int?, rightOffset: Int?) -> TurnSide? {
        switch (leftOffset, rightOffset) {
        case (nil, nil):
            return nil
        case (.some, nil):
            return .left
        case (nil, .some):
            return .right
        case let (.some(l), .some(r)):
            return l <= r ? .left : .right
        }
    }

    private static func firstMatchOffset(
        normalized: String,
        folded: String,
        pattern: String,
        asciiPattern: String
    ) -> Int? {
        if let hit = TextMatcher.firstMatchOffset(in: normalized, pattern: pattern) {
            return hit
        }
        return TextMatcher.firstMatchOffset(in: folded, pattern: asciiPattern)
    }

    private static let arrivalPattern =
        #"(?<![\p{L}\p{N}])(?:arrive|arrived|arrives|arriving|arrival|destination|điểm\s+đến|đến\s+nơi|tới\s+nơi)(?![\p{L}\p{N}])"#
    private static let arrivalASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:diem\s+den|den\s+noi|toi\s+noi)(?![\p{L}\p{N}])"#

    private static let uTurnPattern =
        #"(?<![\p{L}\p{N}])(?:make\s+a\s+u-?turn|u-?turn|quay\s+đầu)(?![\p{L}\p{N}])"#
    private static let uTurnASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:quay\s+dau)(?![\p{L}\p{N}])"#

    private static let roundaboutPattern =
        #"(?<![\p{L}\p{N}])(?:roundabout|rotary|traffic\s+circle|vòng\s+xoay|vòng\s+xuyến|bùng\s+binh)(?![\p{L}\p{N}])"#
    private static let roundaboutASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:vong\s+xoay|vong\s+xuyen|bung\s+binh)(?![\p{L}\p{N}])"#

    private static let mergePattern =
        #"(?<![\p{L}\p{N}])(?:merge|merging|nhập\s+làn)(?![\p{L}\p{N}])"#
    private static let mergeASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:nhap\s+lan)(?![\p{L}\p{N}])"#

    private static let sharpLeftPattern =
        #"(?<![\p{L}\p{N}])(?:sharp\s+left|rẽ\s+ngoặt\s+sang\s+trái|rẽ\s+gắt\s+sang\s+trái)(?![\p{L}\p{N}])"#
    private static let sharpLeftASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:re\s+ngoat\s+sang\s+trai|re\s+gat\s+sang\s+trai)(?![\p{L}\p{N}])"#

    private static let sharpRightPattern =
        #"(?<![\p{L}\p{N}])(?:sharp\s+right|rẽ\s+ngoặt\s+sang\s+phải|rẽ\s+gắt\s+sang\s+phải)(?![\p{L}\p{N}])"#
    private static let sharpRightASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:re\s+ngoat\s+sang\s+phai|re\s+gat\s+sang\s+phai)(?![\p{L}\p{N}])"#

    private static let slightLeftPattern =
        #"(?<![\p{L}\p{N}])(?:slight\s+left|keep\s+left|bear\s+left|chếch\s+sang\s+trái|rẽ\s+nhẹ\s+sang\s+trái|đi\s+về\s+phía\s+bên\s+trái|giữ\s+làn\s+trái|giữ\s+bên\s+trái)(?![\p{L}\p{N}])"#
    private static let slightLeftASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:chech\s+sang\s+trai|re\s+nhe\s+sang\s+trai|di\s+ve\s+phia\s+ben\s+trai|giu\s+lan\s+trai|giu\s+ben\s+trai)(?![\p{L}\p{N}])"#

    private static let slightRightPattern =
        #"(?<![\p{L}\p{N}])(?:slight\s+right|keep\s+right|bear\s+right|chếch\s+sang\s+phải|rẽ\s+nhẹ\s+sang\s+phải|đi\s+về\s+phía\s+bên\s+phải|giữ\s+làn\s+phải|giữ\s+bên\s+phải)(?![\p{L}\p{N}])"#
    private static let slightRightASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:chech\s+sang\s+phai|re\s+nhe\s+sang\s+phai|di\s+ve\s+phia\s+ben\s+phai|giu\s+lan\s+phai|giu\s+ben\s+phai)(?![\p{L}\p{N}])"#

    private static let explicitLeftPattern =
        #"(?<![\p{L}\p{N}])(?:turn\s+left|rẽ\s+trái|rẽ\s+sang\s+trái|quẹo\s+trái)(?![\p{L}\p{N}])"#
    private static let explicitLeftASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:re\s+trai|re\s+sang\s+trai|queo\s+trai)(?![\p{L}\p{N}])"#

    private static let explicitRightPattern =
        #"(?<![\p{L}\p{N}])(?:turn\s+right|rẽ\s+phải|rẽ\s+sang\s+phải|quẹo\s+phải)(?![\p{L}\p{N}])"#
    private static let explicitRightASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:re\s+phai|re\s+sang\s+phai|queo\s+phai)(?![\p{L}\p{N}])"#

    private static let bareLeftPattern =
        #"(?<![\p{L}\p{N}])left(?![\p{L}\p{N}])"#

    private static let bareRightPattern =
        #"(?<![\p{L}\p{N}])right(?![\p{L}\p{N}])"#

    private static let departPattern =
        #"(?<![\p{L}\p{N}])(?:depart|xuất\s+phát)(?![\p{L}\p{N}])"#
    private static let departASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:xuat\s+phat)(?![\p{L}\p{N}])"#

    private static let straightPattern =
        #"(?<![\p{L}\p{N}])(?:continue|straight|head|proceed|đi\s+thẳng|tiếp\s+tục|đi\s+về\s+hướng|đi\s+tiếp)(?![\p{L}\p{N}])"#
    private static let straightASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:di\s+thang|tiep\s+tuc|di\s+ve\s+huong|di\s+tiep)(?![\p{L}\p{N}])"#
}

/// A single turn-by-turn navigation maneuver along a `SimulatedRoute`.
public struct NavigationStep: Identifiable, Equatable, Codable, Sendable {
    public let id: Int
    public let startDistance: Double
    public let stepDistance: Double
    public let instruction: String
    public let streetName: String?
    public let maneuver: ManeuverKind
    public let coordinate: GeoCoordinate

    public init(
        id: Int,
        startDistance: Double,
        stepDistance: Double,
        instruction: String,
        streetName: String? = nil,
        maneuver: ManeuverKind,
        coordinate: GeoCoordinate
    ) {
        self.id = id
        self.startDistance = startDistance.isFinite ? max(0.0, startDistance) : 0.0
        self.stepDistance = stepDistance.isFinite ? max(0.0, stepDistance) : 0.0
        self.instruction = instruction
        self.streetName = streetName
        self.maneuver = maneuver
        self.coordinate = coordinate
    }
}

/// Live turn-by-turn banner progress snapshot computed from route steps and distance traveled.
public struct ActiveNavigationProgress: Equatable, Sendable {
    public let currentStepIndex: Int
    public let currentStep: NavigationStep
    public let distanceToManeuver: Double
    public let nextStep: NavigationStep?
    public let remainingStepsCount: Int

    public init(
        currentStepIndex: Int,
        currentStep: NavigationStep,
        distanceToManeuver: Double,
        nextStep: NavigationStep?,
        remainingStepsCount: Int
    ) {
        self.currentStepIndex = max(0, currentStepIndex)
        self.currentStep = currentStep
        self.distanceToManeuver = distanceToManeuver.isFinite ? max(0.0, distanceToManeuver) : 0.0
        self.nextStep = nextStep
        self.remainingStepsCount = max(0, remainingStepsCount)
    }
}

/// Builds turn-by-turn `NavigationStep` sequences and computes live Google Maps-style approach countdowns.
public enum NavigationStepBuilder {
    /// Extracts the destination street or road name following `"onto "`, `"toward "`, `"vào "`,
    /// `"trên "`, or `"về hướng "` when present in a navigation instruction.
    public static func extractStreetName(from instruction: String) -> String? {
        let normalized = instruction.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        // Check road-specific prepositions first ("onto", "vào", "trên") before directional ones ("toward", "về hướng")
        // so instructions like "Merge onto I-280 toward San Jose" or "Đi về hướng Bắc trên đường Lê Lợi"
        // extract the road name cleanly.
        let markerPatterns: [(pattern: String, stopClausePattern: String?)] = [
            (#"(?<![\p{L}\p{N}])onto\s+"#, #"\s+toward\s+"#),
            (#"(?<![\p{L}\p{N}])vào\s+"#, #"\s+về\s+hướng\s+"#),
            (#"(?<![\p{L}\p{N}])trên\s+"#, #"\s+về\s+hướng\s+"#),
            (#"(?<![\p{L}\p{N}])toward\s+"#, nil),
            (#"(?<![\p{L}\p{N}])về\s+hướng\s+"#, nil),
        ]

        for entry in markerPatterns {
            guard let matchRange = normalized.range(
                of: entry.pattern,
                options: [.regularExpression, .caseInsensitive]
            ) else {
                continue
            }

            var candidate = String(normalized[matchRange.upperBound...])

            if let stopPattern = entry.stopClausePattern,
               let stopRange = candidate.range(
                   of: stopPattern,
                   options: [.regularExpression, .caseInsensitive]
               )
            {
                candidate = String(candidate[..<stopRange.lowerBound])
            }

            if let clauseBoundary = candidate.range(of: #"[,;\n]"#, options: .regularExpression) {
                candidate = String(candidate[..<clauseBoundary.lowerBound])
            }

            let trimmed = candidate
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if !trimmed.isEmpty {
                return trimmed
            }
        }

        return nil
    }

    /// Builds ordered `NavigationStep`s from MapKit `RouteStepHint`s (or synthesizes clean `.depart` +
    /// `.junction` + `.arrive` steps from polyline geometry and `RouteEvent`s when `stepHints` is empty).
    public static func buildSteps(
        from stepHints: [RouteStepHint],
        coordinates: [GeoCoordinate],
        cumulativeDistances: [Double],
        events: [RouteEvent] = []
    ) -> [NavigationStep] {
        guard coordinates.count >= 2 else { return [] }

        let cumDist = cumulativeDistances.count == coordinates.count
            ? cumulativeDistances
            : PolylineMath.cumulativeDistances(for: coordinates)
        guard let totalDistance = cumDist.last, totalDistance.isFinite else {
            return []
        }

        let effectiveChord = totalDistance < 40.0
            ? min(RouteJunctionDetector.chordWindowMeters, max(4.0, totalDistance * 0.25))
            : RouteJunctionDetector.chordWindowMeters

        if !stepHints.isEmpty {
            let built = buildStepsFromHints(
                stepHints: stepHints,
                coordinates: coordinates,
                cumulativeDistances: cumDist,
                totalDistance: totalDistance,
                chordMeters: effectiveChord
            )
            if !built.isEmpty {
                return built
            }
        }

        return synthesizeStepsFromEvents(
            coordinates: coordinates,
            cumulativeDistances: cumDist,
            totalDistance: totalDistance,
            events: events,
            chordMeters: effectiveChord
        )
    }

    /// Computes live turn-by-turn navigation progress at `distanceTraveled` along a route of `totalDistance`.
    ///
    /// Shows the upcoming maneuver the driver is approaching (first step with
    /// `startDistance > distanceTraveled + 3.0`), advancing smoothly once past each turn and locking
    /// to the final arrival step within `4.0m` of `totalDistance`.
    public static func progress(
        for steps: [NavigationStep],
        atDistance distanceTraveled: Double,
        totalDistance: Double
    ) -> ActiveNavigationProgress? {
        guard !steps.isEmpty else { return nil }

        let safeTotal = totalDistance.isFinite ? max(0.0, totalDistance) : 0.0
        let safeTraveled = distanceTraveled.isFinite ? max(0.0, distanceTraveled) : 0.0
        let lastIndex = steps.count - 1

        if safeTraveled >= max(0.0, safeTotal - 4.0) {
            return ActiveNavigationProgress(
                currentStepIndex: lastIndex,
                currentStep: steps[lastIndex],
                distanceToManeuver: 0.0,
                nextStep: nil,
                remainingStepsCount: 0
            )
        }

        if let upcomingIndex = steps.firstIndex(where: { $0.startDistance > safeTraveled + 3.0 }) {
            let current = steps[upcomingIndex]
            let targetDistance = (upcomingIndex == lastIndex && current.maneuver == .arrive)
                ? max(current.startDistance, safeTotal)
                : current.startDistance
            let distanceToManeuver = max(0.0, targetDistance - safeTraveled)
            let next: NavigationStep? = (upcomingIndex + 1 < steps.count) ? steps[upcomingIndex + 1] : nil
            let remaining = max(0, steps.count - 1 - upcomingIndex)
            return ActiveNavigationProgress(
                currentStepIndex: upcomingIndex,
                currentStep: current,
                distanceToManeuver: distanceToManeuver,
                nextStep: next,
                remainingStepsCount: remaining
            )
        }

        return ActiveNavigationProgress(
            currentStepIndex: lastIndex,
            currentStep: steps[lastIndex],
            distanceToManeuver: max(0.0, safeTotal - safeTraveled),
            nextStep: nil,
            remainingStepsCount: 0
        )
    }

    // MARK: - Private Builders

    private struct RawStep {
        let startDistance: Double
        let instruction: String
        let streetName: String?
        let maneuver: ManeuverKind
        let coordinate: GeoCoordinate
    }

    private static func buildStepsFromHints(
        stepHints: [RouteStepHint],
        coordinates: [GeoCoordinate],
        cumulativeDistances: [Double],
        totalDistance: Double,
        chordMeters: Double
    ) -> [NavigationStep] {
        let sortedHints = stepHints.enumerated().sorted { lhs, rhs in
            if lhs.element.distanceFromStart != rhs.element.distanceFromStart {
                return lhs.element.distanceFromStart < rhs.element.distanceFromStart
            }
            return lhs.offset < rhs.offset
        }.map(\.element)

        let lastIdx = sortedHints.count - 1
        var rawSteps: [RawStep] = []
        rawSteps.reserveCapacity(sortedHints.count + 1)

        for (idx, hint) in sortedHints.enumerated() {
            let trimmed = hint.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            let isFirst = idx == 0
            let isLast = idx == lastIdx

            if trimmed.isEmpty && !isFirst && !isLast {
                continue
            }

            let clampedDistance = min(totalDistance, max(0.0, hint.distanceFromStart))
            let interpolatedCoord = PolylineMath.interpolate(
                along: coordinates,
                cumulativeDistances: cumulativeDistances,
                atDistance: clampedDistance
            ).coordinate
            let coord = (hint.coordinate.isValid && hint.coordinate.distance(to: interpolatedCoord) <= 100.0)
                ? hint.coordinate
                : interpolatedCoord

            if trimmed.isEmpty {
                if isFirst && !isLast {
                    let hasSubsequentStartHint = sortedHints.dropFirst().contains {
                        !$0.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && $0.distanceFromStart <= 1.0
                    }
                    if !hasSubsequentStartHint {
                        rawSteps.append(
                            RawStep(
                                startDistance: clampedDistance,
                                instruction: ManeuverKind.depart.defaultInstruction,
                                streetName: nil,
                                maneuver: .depart,
                                coordinate: coord
                            )
                        )
                    }
                } else if isLast && !isFirst && rawSteps.last?.maneuver != .arrive && (totalDistance - clampedDistance) <= 20.0 {
                    rawSteps.append(
                        RawStep(
                            startDistance: totalDistance,
                            instruction: ManeuverKind.arrive.defaultInstruction,
                            streetName: nil,
                            maneuver: .arrive,
                            coordinate: coordinates.last ?? coord
                        )
                    )
                }
                continue
            }

            let signedAngle = signedChordTurnAngle(
                atDistance: clampedDistance,
                chordMeters: chordMeters,
                coordinates: coordinates,
                cumulativeDistances: cumulativeDistances,
                totalDistance: totalDistance
            )
            let maneuver = ManeuverKind.infer(from: trimmed, turnAngleDegrees: signedAngle)
            let streetName = extractStreetName(from: trimmed)

            rawSteps.append(
                RawStep(
                    startDistance: clampedDistance,
                    instruction: trimmed,
                    streetName: streetName,
                    maneuver: maneuver,
                    coordinate: coord
                )
            )
        }

        guard !rawSteps.isEmpty else { return [] }

        // Ensure a single final .arrive step anchored at totalDistance (so countdown never jumps upward
        // when a MapKit arrival hint's cumulative offset trails the resampled polyline length).
        let endCoord = coordinates.last ?? PolylineMath.interpolate(
            along: coordinates,
            cumulativeDistances: cumulativeDistances,
            atDistance: totalDistance
        ).coordinate
        if let lastStep = rawSteps.last, lastStep.maneuver == .arrive {
            rawSteps[rawSteps.count - 1] = RawStep(
                startDistance: totalDistance,
                instruction: lastStep.instruction,
                streetName: lastStep.streetName,
                maneuver: .arrive,
                coordinate: endCoord
            )
        } else {
            rawSteps.append(
                RawStep(
                    startDistance: totalDistance,
                    instruction: ManeuverKind.arrive.defaultInstruction,
                    streetName: nil,
                    maneuver: .arrive,
                    coordinate: endCoord
                )
            )
        }

        return finalizeSteps(rawSteps, totalDistance: totalDistance)
    }

    private static func synthesizeStepsFromEvents(
        coordinates: [GeoCoordinate],
        cumulativeDistances: [Double],
        totalDistance: Double,
        events: [RouteEvent],
        chordMeters: Double
    ) -> [NavigationStep] {
        guard totalDistance > 0.0,
              let startCoord = coordinates.first,
              let endCoord = coordinates.last
        else {
            return []
        }

        var rawSteps: [RawStep] = [
            RawStep(
                startDistance: 0.0,
                instruction: ManeuverKind.depart.defaultInstruction,
                streetName: nil,
                maneuver: .depart,
                coordinate: startCoord
            ),
        ]

        let junctionEvents = events
            .filter { $0.kind == .junction && $0.distance > 5.0 && $0.distance < totalDistance - 5.0 }
            .sorted { $0.distance < $1.distance }

        for event in junctionEvents {
            let signedAngle = signedChordTurnAngle(
                atDistance: event.distance,
                chordMeters: chordMeters,
                coordinates: coordinates,
                cumulativeDistances: cumulativeDistances,
                totalDistance: totalDistance
            )
            let maneuver = ManeuverKind.infer(
                from: "",
                turnAngleDegrees: signedAngle ?? event.turnAngleDegrees
            )
            let interpolatedCoord = PolylineMath.interpolate(
                along: coordinates,
                cumulativeDistances: cumulativeDistances,
                atDistance: event.distance
            ).coordinate
            let coord = event.coordinate.isValid ? event.coordinate : interpolatedCoord

            rawSteps.append(
                RawStep(
                    startDistance: event.distance,
                    instruction: maneuver.defaultInstruction,
                    streetName: nil,
                    maneuver: maneuver,
                    coordinate: coord
                )
            )
        }

        rawSteps.append(
            RawStep(
                startDistance: totalDistance,
                instruction: ManeuverKind.arrive.defaultInstruction,
                streetName: nil,
                maneuver: .arrive,
                coordinate: endCoord
            )
        )

        return finalizeSteps(rawSteps, totalDistance: totalDistance)
    }

    private static func finalizeSteps(_ rawSteps: [RawStep], totalDistance: Double) -> [NavigationStep] {
        var result: [NavigationStep] = []
        result.reserveCapacity(rawSteps.count)

        for idx in rawSteps.indices {
            let current = rawSteps[idx]
            let nextStart = (idx + 1 < rawSteps.count) ? rawSteps[idx + 1].startDistance : totalDistance
            let segmentLength = max(0.0, nextStart - current.startDistance)
            result.append(
                NavigationStep(
                    id: idx,
                    startDistance: current.startDistance,
                    stepDistance: segmentLength,
                    instruction: current.instruction,
                    streetName: current.streetName,
                    maneuver: current.maneuver,
                    coordinate: current.coordinate
                )
            )
        }

        return result
    }

    /// Computes the signed chord turn angle in degrees (`-180...180`, positive = right / clockwise,
    /// negative = left / counter-clockwise) at `distance` along the polyline.
    static func signedChordTurnAngle(
        atDistance distance: Double,
        chordMeters: Double,
        coordinates: [GeoCoordinate],
        cumulativeDistances: [Double],
        totalDistance: Double
    ) -> Double? {
        let prevDist = max(0.0, distance - chordMeters)
        let nextDist = min(totalDistance, distance + chordMeters)
        guard distance - prevDist >= 1.0 && nextDist - distance >= 1.0 else {
            return nil
        }

        let pPrev = PolylineMath.interpolate(
            along: coordinates,
            cumulativeDistances: cumulativeDistances,
            atDistance: prevDist
        ).coordinate
        let pCurr = PolylineMath.interpolate(
            along: coordinates,
            cumulativeDistances: cumulativeDistances,
            atDistance: distance
        ).coordinate
        let pNext = PolylineMath.interpolate(
            along: coordinates,
            cumulativeDistances: cumulativeDistances,
            atDistance: nextDist
        ).coordinate

        guard pPrev.distance(to: pCurr) >= 0.5 && pCurr.distance(to: pNext) >= 0.5 else {
            return nil
        }

        let inBearing = pPrev.bearing(to: pCurr)
        let outBearing = pCurr.bearing(to: pNext)
        return GeoCoordinate.shortestAngleDelta(from: inBearing, to: outBearing)
    }
}

// MARK: - Internal Unicode / Bilingual Text Helpers

enum TextMatcher {
    static func normalizeNFC(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Diacritic-strips Vietnamese text (including `đ` -> `d`) for resilient multi-word phrase matching.
    static func foldVietnameseASCII(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .lowercased()
            .replacingOccurrences(of: "đ", with: "d")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func matches(_ text: String, pattern: String) -> Bool {
        guard !text.isEmpty else { return false }
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func firstMatchOffset(in text: String, pattern: String) -> Int? {
        guard !text.isEmpty,
              let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive])
        else {
            return nil
        }
        return text.distance(from: text.startIndex, to: range.lowerBound)
    }

    /// Returns the maneuver clause preceding target road prepositions (`"onto "`, `"toward "`, `"on "`
    /// except `"on the/your left/right"`, `"vào "` except `"vào vòng xoay/vòng xuyến/bùng binh"`, `"trên "`)
    /// so street names like `"Rotary Dr"`, `"Merge Way"`, `"Bear Right Rd"`, `"Left Bank Rd"`, or
    /// `"Right Ave"` do not trigger maneuver or junction keywords.
    static func maneuverActionClause(from normalizedText: String) -> String {
        let prepositionPattern =
            #"(?<![\p{L}\p{N}])(?:onto|toward|vào(?!\s+(?:vòng\s+xoay|vòng\s+xuyến|bùng\s+binh)(?![\p{L}\p{N}]))|vao(?!\s+(?:vong\s+xoay|vong\s+xuyen|bung\s+binh)(?![\p{L}\p{N}]))|trên|tren|on(?!\s+(?:the|your)\s+(?:left|right)(?![\p{L}\p{N}])))\s+"#
        if let range = normalizedText.range(of: prepositionPattern, options: [.regularExpression, .caseInsensitive]) {
            let prefix = String(normalizedText[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty {
                return prefix
            }
        }
        return normalizedText
    }
}
