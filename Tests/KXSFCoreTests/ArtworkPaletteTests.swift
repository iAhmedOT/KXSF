import Foundation
import Testing
@testable import KXSFCore

/// Builds a real RGBA8 bitmap from rows of (r,g,b,a) runs; deterministic, no fixtures on disk.
private func bitmap(_ runs: [(count: Int, rgba: (UInt8, UInt8, UInt8, UInt8))]) -> (bytes: [UInt8], count: Int) {
    var bytes: [UInt8] = []
    for run in runs {
        for _ in 0..<run.count { bytes += [run.rgba.0, run.rgba.1, run.rgba.2, run.rgba.3] }
    }
    return (bytes, bytes.count / 4)
}

private typealias Px = (UInt8, UInt8, UInt8)

/// A width x height RGBA8 canvas: three horizontal grey bands, then painted rectangles.
private func canvas(width: Int = 32, height: Int = 24,
                    bands: [Px] = [(37, 37, 42), (88, 86, 88), (123, 133, 135)],
                    rects: [(x: Int, y: Int, w: Int, h: Int, c: Px)] = [],
                    dots: [(x: Int, y: Int, c: Px)] = []) -> [UInt8] {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    func set(_ x: Int, _ y: Int, _ c: Px) {
        let i = (y * width + x) * 4
        bytes[i] = c.0; bytes[i + 1] = c.1; bytes[i + 2] = c.2
    }
    for y in 0..<height { for x in 0..<width { set(x, y, bands[min(bands.count - 1, y * bands.count / height)]) } }
    for r in rects { for y in r.y..<(r.y + r.h) { for x in r.x..<(r.x + r.w) { set(x, y, r.c) } } }
    for d in dots { set(d.x, d.y, d.c) }
    return bytes
}

private func hue(_ c: ArtworkRGB) -> Double { ArtworkPalette.hueDegrees(c) }

struct ArtworkPaletteRegionTests {
    private let teal: Px = (30, 150, 160)   // ~185 deg
    private let blue: Px = (40, 70, 200)    // ~229 deg

    @Test func smallRedAcrossTheHueSeamIsOneColourAlongsideTealAndBlue() {
        // 768px, ~85% grey. Red is two 5px strips at ~349 and ~13 degrees (bins 23 and 0): each is
        // below the ~0.8% floor alone (6px) but together they are one real 10px red region.
        let bytes = canvas(rects: [(2, 2, 4, 3, teal), (10, 2, 4, 3, blue),
                                   (20, 10, 5, 1, (200, 40, 70)), (20, 11, 5, 1, (200, 60, 20))])
        let colors = ArtworkPalette.extract(rgba: bytes, width: 32, height: 24)
        #expect(colors.count == 3)
        #expect(colors.allSatisfy { $0.saturation > 0.4 })          // no grey crowds them out
        let reds = colors.filter { hue($0) < 25 || hue($0) > 335 }
        #expect(reds.count == 1)                                     // one red, not split
        #expect(colors.contains { abs(hue($0) - 185) < 12 })         // turquoise kept
        #expect(colors.contains { abs(hue($0) - 229) < 12 })         // blue kept (not merged with teal)
        for i in colors.indices { for j in colors.indices where i < j {
            #expect(ArtworkPalette.hueDistance(hue(colors[i]), hue(colors[j])) >= ArtworkPalette.minHueSeparation)
        } }
        for c in colors { #expect(c.maxComponent <= ArtworkPalette.maxBrightness + 1e-9) }
    }

    @Test func outputColoursAreRealPixelAveragesNotInventedHues() {
        let bytes = canvas(rects: [(2, 2, 4, 3, teal)])
        let colors = ArtworkPalette.extract(rgba: bytes, width: 32, height: 24)
        let t = colors.first { $0.saturation > 0.4 }
        #expect(t != nil)
        if let t {
            #expect(abs(hue(t) - 185) < 2)
            // Saturation is preserved (only brightness is rescaled), never boosted.
            #expect(abs(t.saturation - ArtworkRGB(red: 30.0 / 255, green: 150.0 / 255, blue: 160.0 / 255).saturation) < 1e-6)
        }
    }

    @Test func isolatedNoisePixelsNeverBecomeColours() {
        // 48 saturated pixels (6%) scattered 4px apart so none touches another: pure noise.
        let noiseHues: [Px] = [(220, 30, 30), (30, 220, 40), (230, 220, 30), (200, 30, 200)]
        var dots: [(x: Int, y: Int, c: Px)] = []
        var n = 0
        for y in stride(from: 1, to: 24, by: 4) { for x in stride(from: 1, to: 32, by: 4) {
            if x >= 2 && x <= 5 && y <= 4 { continue } // keep clear of the real teal region
            dots.append((x, y, noiseHues[n % noiseHues.count])); n += 1
        } }
        let colors = ArtworkPalette.extract(rgba: canvas(rects: [(2, 2, 4, 3, teal)], dots: dots), width: 32, height: 24)
        let coloured = colors.filter { $0.saturation > 0.4 }
        #expect(n >= 40)
        #expect(coloured.count == 1)
        #expect(coloured.allSatisfy { abs(hue($0) - 185) < 12 })
        #expect(colors.count == 3) // remainder are neutrals
    }

    @Test func tinyRealGroupBelowTheFloorIsIgnored() {
        // 2x2 = 4px (0.5% of 768) of vivid green is below the 0.8% floor.
        let colors = ArtworkPalette.extract(rgba: canvas(rects: [(8, 8, 2, 2, (20, 220, 40))]), width: 32, height: 24)
        #expect(colors.allSatisfy { $0.saturation < 0.2 })
    }

    @Test func monochromeWithTintedGreysAndNoiseStaysNeutral() {
        let dots: [(x: Int, y: Int, c: Px)] = [(3, 3, (230, 30, 30)), (12, 9, (30, 230, 30)), (25, 17, (30, 30, 230))]
        let bytes = canvas(bands: [(40, 40, 46), (90, 88, 92), (150, 156, 158)], dots: dots)
        let colors = ArtworkPalette.extract(rgba: bytes, width: 32, height: 24)
        #expect(colors.count == 3)
        #expect(colors.allSatisfy { $0.saturation < 0.2 })
    }

    @Test func brightnessVariantsOfOneHueDoNotCrowdOutOtherHues() {
        // Bright and dark red are far apart in raw RGB but the same hue: one pick, teal still gets a slot.
        let bytes = canvas(rects: [(0, 0, 8, 5, (220, 40, 40)), (10, 0, 8, 5, (120, 20, 20)),
                                   (20, 0, 4, 3, teal)])
        let colors = ArtworkPalette.extract(rgba: bytes, width: 32, height: 24)
        let reds = colors.filter { hue($0) < 25 || hue($0) > 335 }
        #expect(reds.count == 1)
        #expect(colors.contains { abs(hue($0) - 185) < 12 })
    }

    @Test func seamHandlingIsDeterministic() {
        let bytes = canvas(rects: [(2, 2, 4, 3, teal), (20, 10, 5, 1, (200, 40, 70)), (20, 11, 5, 1, (200, 60, 20))])
        let a = ArtworkPalette.extract(rgba: bytes, width: 32, height: 24)
        for _ in 0..<5 { #expect(ArtworkPalette.extract(rgba: bytes, width: 32, height: 24) == a) }
    }
}

struct ArtworkPaletteExtractionTests {
    @Test func picksDistinctDominantColoursInProminenceOrder() {
        let img = bitmap([(50, (200, 30, 30, 255)), (30, (30, 40, 200, 255)), (20, (30, 200, 60, 255))])
        let colors = ArtworkPalette.extract(rgba: img.bytes, width: img.count, height: 1)
        #expect(colors.count == 3)
        #expect(colors[0].red > colors[0].green && colors[0].red > colors[0].blue)   // red first
        #expect(colors[1].blue > colors[1].red && colors[1].blue > colors[1].green)  // then blue
        #expect(colors[2].green > colors[2].red && colors[2].green > colors[2].blue) // then green
    }

    @Test func nearIdenticalShadesCollapseToOneColour() {
        let img = bitmap([(60, (200, 30, 30, 255)), (40, (210, 35, 28, 255))])
        #expect(ArtworkPalette.extract(rgba: img.bytes, width: img.count, height: 1).count == 1)
    }

    @Test func neverMoreThanRequestedAndOutputIsReadableOnWhiteText() {
        let img = bitmap([(10, (255, 0, 0, 255)), (10, (0, 255, 0, 255)), (10, (0, 0, 255, 255)),
                          (10, (255, 255, 0, 255)), (10, (0, 255, 255, 255))])
        let colors = ArtworkPalette.extract(rgba: img.bytes, width: img.count, height: 1)
        #expect(colors.count == 3)
        for c in colors {
            #expect(c.maxComponent <= ArtworkPalette.maxBrightness + 1e-9)
            #expect(c.maxComponent >= ArtworkPalette.minBrightness - 1e-9)
        }
        #expect(ArtworkPalette.extract(rgba: img.bytes, width: img.count, height: 1, maxColors: 1).count == 1)
    }

    @Test func blackTransparentAndEmptyInputsYieldNoColours() {
        let black = bitmap([(100, (0, 0, 0, 255)), (5, (10, 10, 10, 255))])
        #expect(ArtworkPalette.extract(rgba: black.bytes, width: black.count, height: 1).isEmpty)
        let clear = bitmap([(100, (255, 0, 0, 0))])
        #expect(ArtworkPalette.extract(rgba: clear.bytes, width: clear.count, height: 1).isEmpty)
        #expect(ArtworkPalette.extract(rgba: [], width: 0, height: 0).isEmpty)
        #expect(ArtworkPalette.extract(rgba: [1, 2, 3], width: 1, height: 1).isEmpty) // short buffer
    }

    @Test func minorityColoursSurviveAMajorityGreyBackground() {
        // ~80% three distinct greys, with substantive red, teal and blue minorities.
        let img = bitmap([(300, (37, 37, 42, 255)), (250, (88, 86, 88, 255)), (150, (123, 133, 135, 255)),
                          (90, (190, 40, 45, 255)), (70, (30, 150, 160, 255)), (60, (40, 70, 200, 255)),
                          (4, (20, 220, 40, 255))]) // 4px green speck = noise
        let colors = ArtworkPalette.extract(rgba: img.bytes, width: img.count, height: 1)
        #expect(colors.count == 3)
        #expect(colors.allSatisfy { $0.saturation > 0.4 })
        #expect(colors[0].red > colors[0].green && colors[0].red > colors[0].blue)
        #expect(colors.contains { $0.blue > $0.red && $0.green > $0.red })   // teal
        #expect(colors.contains { $0.blue > $0.red && $0.blue > $0.green * 1.5 }) // blue
        #expect(!colors.contains { $0.green > $0.red && $0.green > $0.blue * 1.5 }) // no speck
        for c in colors { #expect(c.maxComponent <= ArtworkPalette.maxBrightness + 1e-9) }
    }

    @Test func genuinelyGreyArtworkKeepsNeutralPalette() {
        let img = bitmap([(300, (37, 37, 42, 255)), (250, (88, 86, 88, 255)), (150, (123, 133, 135, 255))])
        let colors = ArtworkPalette.extract(rgba: img.bytes, width: img.count / 10, height: 10)
        #expect(colors.count == 3)
        #expect(colors.allSatisfy { $0.saturation < 0.2 })
    }

    @Test func fewColoursFillRemainingSlotsWithNeutrals() {
        let img = bitmap([(60, (190, 40, 45, 255)), (140, (88, 86, 88, 255))])
        let colors = ArtworkPalette.extract(rgba: img.bytes, width: img.count, height: 1)
        #expect(colors.count == 2)
        #expect(colors[0].saturation > 0.4)
        #expect(colors[1].saturation < 0.2)
    }

    @Test func extractionIsDeterministic() {
        let img = bitmap([(40, (180, 60, 20, 255)), (40, (20, 60, 180, 255)), (40, (90, 90, 90, 255))])
        let a = ArtworkPalette.extract(rgba: img.bytes, width: img.count, height: 1)
        for _ in 0..<5 { #expect(ArtworkPalette.extract(rgba: img.bytes, width: img.count, height: 1) == a) }
    }
}

private actor Gate {
    private var waiters: [URL: CheckedContinuation<Void, Never>] = [:]
    private var opened = Set<URL>()
    private(set) var started: [URL] = []
    func wait(_ url: URL) async {
        started.append(url)
        if opened.contains(url) { return }
        await withCheckedContinuation { waiters[url] = $0 }
    }
    func open(_ url: URL) {
        opened.insert(url)
        waiters.removeValue(forKey: url)?.resume()
    }
}

private let red = [ArtworkRGB(red: 0.6, green: 0.1, blue: 0.1)]
private let blue = [ArtworkRGB(red: 0.1, green: 0.1, blue: 0.6)]
private func u(_ name: String) -> URL { URL(string: "https://kxsf.fm/a/\(name).jpg")! }

@MainActor
struct ArtworkPaletteModelTests {
    private func settle() async { for _ in 0..<30 { await Task.yield() } }

    @Test func publishesPaletteForCurrentURL() async {
        let model = ArtworkPaletteModel(fetch: { _ in red })
        model.setArtwork(u("a"))
        await model.waitForIdle()
        #expect(model.colors == red)
    }

    @Test func changingURLClearsStaleColoursImmediately() async {
        let model = ArtworkPaletteModel(fetch: { $0 == u("a") ? red : blue })
        model.setArtwork(u("a"))
        await model.waitForIdle()
        model.setArtwork(u("b"))
        #expect(model.colors.isEmpty) // nothing from show A while B loads
        await model.waitForIdle()
        #expect(model.colors == blue)
    }

    @Test func outdatedSlowResultCannotOverwriteNewerOne() async {
        let gate = Gate()
        let model = ArtworkPaletteModel(fetch: { url in
            await gate.wait(url)
            return url == u("a") ? red : blue
        })
        model.setArtwork(u("a"))
        await settle()
        model.setArtwork(u("b"))
        await settle()
        await gate.open(u("b"))
        await model.waitForIdle()
        #expect(model.colors == blue)
        await gate.open(u("a")) // A finishes late
        await settle()
        #expect(model.colors == blue)
    }

    @Test func removingArtworkClearsAndDropsPendingResult() async {
        let gate = Gate()
        let model = ArtworkPaletteModel(fetch: { url in await gate.wait(url); return red })
        model.setArtwork(u("a"))
        await settle()
        model.setArtwork(nil)
        await gate.open(u("a"))
        await settle()
        #expect(model.colors.isEmpty)
    }

    @Test func failureLeavesFallbackAndIsRetriedOnNextCall() async {
        let calls = Counter()
        let model = ArtworkPaletteModel(fetch: { _ in
            await calls.bump() == 1 ? [] : red
        })
        model.setArtwork(u("a"))
        await model.waitForIdle()
        #expect(model.colors.isEmpty)
        model.setArtwork(u("a")) // e.g. view reappears
        await model.waitForIdle()
        #expect(model.colors == red)
    }

    @Test func sameURLDoesNotRefetchAndInsecureURLsAreNeverFetched() async {
        let calls = Counter()
        let model = ArtworkPaletteModel(fetch: { _ in _ = await calls.bump(); return red })
        model.setArtwork(u("a")); await model.waitForIdle()
        model.setArtwork(u("a")); await model.waitForIdle()
        #expect(await calls.value == 1)
        model.setArtwork(URL(string: "http://kxsf.fm/a/x.jpg")); await model.waitForIdle()
        #expect(await calls.value == 1)
        #expect(model.colors.isEmpty)
    }
}

private actor Counter {
    private(set) var value = 0
    func bump() -> Int { value += 1; return value }
}
