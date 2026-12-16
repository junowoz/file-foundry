import AppKit
import Foundation
import Testing
@testable import FileFoundry

private func defaults() -> UserDefaults {
    let suite = "ff-ringlight-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: suite)!
    d.removePersistentDomain(forName: suite)
    return d
}

@Test func ringLightSettingsStartWithTheDocumentedDefaults() {
    let s = RingLightSettings.load(from: defaults())
    #expect(s == RingLightSettings(displayID: nil, temperature: 0.5, brightness: 0.9, width: 0.08, glow: 0.5))
}

@Test func ringLightSettingsAreClampedAndSurviveBadValues() {
    let s = RingLightSettings(temperature: 3, brightness: -1, width: .nan, glow: .infinity)
    #expect(s.temperature == 1 && s.brightness == 0.1 && s.width == 0.08 && s.glow == 0.5)
    var t = RingLightSettings()
    t.width = 0.9
    t.brightness = 0
    #expect(t.width == 0.25 && t.brightness == 0.1)
}

@Test func ringLightSettingsRoundTripThroughDefaults() {
    let d = defaults()
    RingLightSettings(displayID: "ABC-123", temperature: 0.2, brightness: 0.4, width: 0.12, glow: 0.9).save(to: d)
    let loaded = RingLightSettings.load(from: d)
    #expect(loaded == RingLightSettings(displayID: "ABC-123", temperature: 0.2, brightness: 0.4, width: 0.12, glow: 0.9))
    RingLightSettings().save(to: d)
    #expect(RingLightSettings.load(from: d).displayID == nil)
}

@MainActor @Test func ringLightStartsOffAndPersistsChangesWithoutAWindow() {
    let d = defaults()
    let controller = RingLightController(defaults: d)
    #expect(!controller.isOn)
    controller.settings.temperature = 0.8
    #expect(RingLightSettings.load(from: d).temperature == 0.8)
    #expect(!RingLightController(defaults: d).isOn)
}

@Test func colorFollowsTemperature() {
    #expect(RingLightColor.from(temperature: 0.5) == RingLightColor(red: 1, green: 1, blue: 1))
    let warm = RingLightColor.from(temperature: 0)
    let cool = RingLightColor.from(temperature: 1)
    #expect(warm.red > warm.green && warm.green > warm.blue)
    #expect(cool.blue > cool.green && cool.green > cool.red)
    let quarter = RingLightColor.from(temperature: 0.25)
    #expect(quarter.blue > warm.blue && quarter.blue < 1)
    #expect(RingLightColor.from(temperature: -4) == warm && RingLightColor.from(temperature: 9) == cool)
}

@Test func geometryIsInsetByAFractionOfTheShortSide() {
    let g = RingLightGeometry(size: CGSize(width: 1600, height: 1000), width: 0.1, glow: 0.5)
    #expect(g.thickness == 100)
    #expect(g.cornerRadius <= g.thickness)
    #expect(g.feather == 50)
    #expect(RingLightGeometry(size: g.size, width: 0.1, glow: 0).feather == 1.5)
}

@Test func lightIsBrightAtTheEdgesAndAbsentInTheMiddle() {
    let g = RingLightGeometry(size: CGSize(width: 1600, height: 1000), width: 0.1, glow: 0.5)
    #expect(g.alpha(x: 800, y: 500) == 0)
    #expect(g.alpha(x: 0, y: 500) == 1)
    #expect(g.alpha(x: 800, y: 0) == 1)
    #expect(g.alpha(x: 1, y: 1) > 0.9) // corner, inside the rounded edge
    let inside = g.alpha(x: 90, y: 500), deeper = g.alpha(x: 105, y: 500)
    #expect(inside > 0 && inside < 1 && deeper == 0)
}

@Test func hardEdgeWhenGlowIsZero() {
    let g = RingLightGeometry(size: CGSize(width: 1000, height: 1000), width: 0.1, glow: 0)
    #expect(g.alpha(x: 95, y: 500) == 1)
    #expect(g.alpha(x: 105, y: 500) == 0)
}

@Test func maskBitmapIsSmallAndMatchesTheAspect() throws {
    let g = RingLightGeometry(size: CGSize(width: 3456, height: 2234), width: 0.08, glow: 0.5)
    let size = g.bitmapSize()
    #expect(size.width == 800 && size.height == 517)
    let image = try #require(RingLightRenderer.mask(for: g))
    #expect(image.width == 800 && image.height == 517)
    let data = try #require(image.dataProvider?.data as Data?)
    #expect(data.count == 800 * 517 * 4)
    let centre = (258 * 800 + 400) * 4
    #expect(data[centre + 3] == 0)
    #expect(data[3] > 200) // top-left corner is lit
    #expect(RingLightGeometry(size: CGSize(width: 300, height: 200), width: 0.1, glow: 0).bitmapSize().width == 300)
}

@Test func panelLevelSitsBelowTheCameraBubbleAndAboveWindows() {
    #expect(RingLightPanel.windowLevel.rawValue < NSWindow.Level.statusBar.rawValue)
    #expect(RingLightPanel.windowLevel.rawValue > NSWindow.Level.floating.rawValue)
}

@Test func displayChoiceFallsBackToTheMenuBarDisplay() {
    let a = RingLightDisplay(id: "A", name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let b = RingLightDisplay(id: "B", name: "External", frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440))
    #expect(RingLightDisplay.pick(nil, from: [a, b]) == a)
    #expect(RingLightDisplay.pick("B", from: [a, b]) == b)
    #expect(RingLightDisplay.pick("B", from: [a]) == a) // unplugged
    #expect(RingLightDisplay.pick("B", from: []) == nil)
}
