import Foundation
import XCTest
@testable import VenusAtlasCore

final class AtlasDriveSkinTests: XCTestCase {
    private let china = TimeZone(identifier: "Asia/Shanghai")!

    private func local(_ day: String, _ time: String = "12:00") -> Date {
        ISO8601DateFormatter().date(from: "\(day)T\(time):00+08:00")!
    }

    func testSunriseAndSunsetOverrideOldDayFlag() {
        let day = "2026-06-19"
        let forecast = AtlasDriveSkin.Forecast(zone: china, sunrise: local(day, "05:12"),
                                               sunset: local(day, "19:03"), isDay: false, code: 61)
        let cases: [(String, AtlasDriveSkin.Light)] = [
            ("05:11", .night), ("05:12", .dawn), ("05:42", .day),
            ("18:32", .day), ("18:33", .dusk), ("19:03", .night)
        ]
        for (time, light) in cases {
            let skin = AtlasDriveSkin.resolve(at: local(day, time), forecast: forecast)
            XCTAssertEqual(skin.light, light, time)
            XCTAssertEqual(skin.sky, .rain)
            XCTAssertEqual(skin.festival, .dragonBoat)
        }
    }

    func testCalendarRollsOverInWeatherTimeZone() {
        let now = local("2026-12-24", "00:01")
        let utc = TimeZone(secondsFromGMT: 0)!
        XCTAssertNil(AtlasDriveSkin.resolve(at: now, zone: utc).festival)
        let forecast = AtlasDriveSkin.Forecast(zone: china, isDay: false, code: 73)
        let skin = AtlasDriveSkin.resolve(at: now, forecast: forecast, zone: utc)
        XCTAssertEqual(skin.festival, .christmas)
        XCTAssertEqual(skin.sky, .snow)
        XCTAssertTrue(skin.isNight)
        XCTAssertNil(AtlasDriveSkin.resolve(at: local("2026-12-26", "00:01"), zone: china).festival)
    }

    func testLunarFestivalsAndLeapFifthMonth() {
        let cases: [(String, AtlasDriveSkin.Festival?)] = [
            ("2026-02-16", .eve), ("2026-02-17", .spring), ("2026-03-03", .lantern),
            ("2026-09-25", .midAutumn), ("2028-05-28", .dragonBoat), ("2028-06-27", nil)
        ]
        for (day, expected) in cases {
            XCTAssertEqual(AtlasDriveSkin.resolve(at: local(day), zone: china).festival, expected, day)
        }
    }

    func testManualOverridesStayIndependent() {
        let base = AtlasDriveSkin(light: .night, sky: .storm, festival: .spring)
        let manual = base.applying(mode: .day, weather: true, festivals: false)
        XCTAssertEqual(manual, AtlasDriveSkin(light: .day, sky: .storm, festival: nil))
        let plain = base.applying(mode: .automatic, weather: false, festivals: true)
        XCTAssertEqual(plain, AtlasDriveSkin(light: .night, sky: .unknown, festival: .spring))
    }

    func testOfflineClockAndFallbackDaylight() {
        let at = local("2026-05-03", "19:00")
        let offline = AtlasDriveSkin.resolve(at: at, zone: china)
        XCTAssertTrue(offline.isNight)
        XCTAssertEqual(offline.sky, .unknown)
        let forecast = AtlasDriveSkin.Forecast(zone: china, isDay: true, code: 48)
        let fallback = AtlasDriveSkin.resolve(at: at, forecast: forecast)
        XCTAssertEqual(fallback.light, .day)
        XCTAssertEqual(fallback.sky, .fog)
    }
}
