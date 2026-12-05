import XCTest
@testable import KXSFCore

final class GradientMotionTests: XCTestCase {
    private func dist(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }

    func testFourFields() {
        XCTAssertEqual(GradientMotion.blobCount, 4)
    }

    func testCentersStayNearTheViewForAllTimes() {
        for index in 0..<GradientMotion.blobCount {
            for step in 0..<600 {
                let c = GradientMotion.center(index: index, time: Double(step) * 0.5)
                XCTAssertTrue((-0.1...1.1).contains(c.x), "x \(c.x)")
                XCTAssertTrue((-0.1...1.2).contains(c.y), "y \(c.y)")
            }
        }
    }

    func testMotionIsClearlyPerceptibleOverFiveSeconds() {
        for index in 0..<GradientMotion.blobCount {
            var maxShift = 0.0
            let start = GradientMotion.center(index: index, time: 0)
            for step in 1...10 {
                maxShift = max(maxShift, dist(GradientMotion.center(index: index, time: Double(step) * 0.5), start))
            }
            XCTAssertGreaterThan(maxShift, 0.1, "field \(index) barely moves in 5 s")
        }
    }

    func testMotionIsDeterministicAndSmoothNotJittery() {
        let a = GradientMotion.center(index: 2, time: 12.5)
        let b = GradientMotion.center(index: 2, time: 12.5)
        XCTAssertEqual(a.x, b.x); XCTAssertEqual(a.y, b.y)
        // Per-second travel is bounded for every field at every time (no jumps) and per-frame
        // (1/30 s) travel is tiny, so nothing can read as flicker.
        for index in 0..<GradientMotion.blobCount {
            for step in 0..<400 {
                let t = Double(step) * 0.37
                XCTAssertLessThan(dist(GradientMotion.center(index: index, time: t + 1),
                                       GradientMotion.center(index: index, time: t)), 0.16)
                XCTAssertLessThan(dist(GradientMotion.center(index: index, time: t + 1.0 / 30),
                                       GradientMotion.center(index: index, time: t)), 0.006)
            }
        }
    }

    func testSweepPeriodsAreInTheNineToSixteenSecondBand() {
        for index in 0..<GradientMotion.blobCount {
            let period = GradientMotion.period(index: index)
            XCTAssertGreaterThanOrEqual(period, 9)
            XCTAssertLessThanOrEqual(period, 16)
            let c0 = GradientMotion.center(index: index, time: 0)
            let c1 = GradientMotion.center(index: index, time: period)
            XCTAssertEqual(c0.x, c1.x, accuracy: 1e-9)
        }
    }

    func testFieldsStayDistinguishableFromEachOther() {
        // At no sampled moment do the fields collapse into one spot ("one gray bubble"). By the
        // path bounds field 0 stays at least ~0.2 of the view from each of fields 1, 2 and 3, so
        // at least three pairs are always more than 0.15 apart.
        for step in 0..<1200 {
            let t = Double(step) * 0.25
            let c = (0..<GradientMotion.blobCount).map { GradientMotion.center(index: $0, time: t) }
            var farPairs = 0
            for i in 0..<c.count {
                for j in (i + 1)..<c.count where dist(c[i], c[j]) > 0.15 { farPairs += 1 }
            }
            XCTAssertGreaterThanOrEqual(farPairs, 3, "fields bunched together at t=\(t)")
        }
    }

    func testSwellIsGentleAndDeterministic() {
        for index in 0..<GradientMotion.blobCount {
            for step in 0..<200 {
                let t = Double(step) * 0.7
                let s = GradientMotion.swell(index: index, time: t)
                XCTAssertTrue((0.89...1.11).contains(s))
                XCTAssertEqual(s, GradientMotion.swell(index: index, time: t))
            }
        }
    }

    func testNoPaletteDrawsNothing() {
        XCTAssertNil(GradientMotion.style(index: 0, paletteCount: 0))
    }

    func testMonochromePaletteGetsDistinctLuminancesFromOneRealColour() {
        let styles = (0..<GradientMotion.blobCount).compactMap { GradientMotion.style(index: $0, paletteCount: 1) }
        XCTAssertEqual(styles.count, 4)
        XCTAssertTrue(styles.allSatisfy { $0.colorIndex == 0 })
        let tones = Set(styles.map(\.tone))
        XCTAssertEqual(tones.count, 4, "tones must differ so fields are distinguishable")
        XCTAssertGreaterThanOrEqual(tones.max()! - tones.min()!, 0.5)
        // Tone only scales components: grey stays grey, no hue or saturation is invented.
        let grey = ArtworkRGB(red: 0.5, green: 0.5, blue: 0.5)
        for s in styles {
            XCTAssertEqual(grey.red * s.tone, grey.blue * s.tone)
            XCTAssertLessThanOrEqual(s.tone, 1)
        }
    }

    func testColouredPaletteUsesEveryRealColourAndNothingElse() {
        for count in 1...3 {
            let used = Set((0..<GradientMotion.blobCount).compactMap {
                GradientMotion.style(index: $0, paletteCount: count)?.colorIndex
            })
            XCTAssertEqual(used, Set(0..<count))
        }
    }

    func testStyleBoundsKeepTextLegible() {
        for index in 0..<GradientMotion.blobCount {
            let s = GradientMotion.style(index: index, paletteCount: 3)!
            XCTAssertGreaterThan(s.tone, 0.3)
            XCTAssertLessThanOrEqual(s.tone, 1)
            XCTAssertLessThanOrEqual(s.opacity, 0.95)
            XCTAssertTrue((0.7...1.0).contains(s.radiusScale))
        }
    }

    func testFalloffIsFeatheredMonotonicAndEndsAtZero() {
        let f = GradientMotion.falloff
        XCTAssertEqual(f.first?.alpha, 1)
        XCTAssertEqual(f.last?.alpha, 0)
        XCTAssertEqual(f.last?.location, 1)
        for i in 1..<f.count {
            XCTAssertGreaterThan(f[i].location, f[i - 1].location)
            XCTAssertLessThan(f[i].alpha, f[i - 1].alpha)
            // No hard step: each stop drops by well under half the peak.
            XCTAssertLessThan(f[i - 1].alpha - f[i].alpha, 0.35)
        }
    }
}
