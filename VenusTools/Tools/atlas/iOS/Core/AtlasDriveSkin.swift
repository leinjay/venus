import Foundation

struct AtlasDriveSkin: Equatable {
    enum Mode: String { case automatic, day, night }
    enum Light: String { case dawn = "清晨", day = "日间", dusk = "黄昏", night = "夜间" }
    enum Sky: String {
        case unknown = "", clear = "晴", cloudy = "多云", overcast = "阴", fog = "雾"
        case rain = "雨", snow = "雪", storm = "雷雨"

        init(code: Int?) {
            switch code ?? -1 {
            case 0: self = .clear
            case 1, 2: self = .cloudy
            case 3: self = .overcast
            case 45, 48: self = .fog
            case 51...57, 61...67, 80...82: self = .rain
            case 71...77, 85, 86: self = .snow
            case 95...99: self = .storm
            default: self = .unknown
            }
        }
    }
    enum Festival: String {
        case newYear = "元旦", eve = "除夕", spring = "春节", lantern = "元宵"
        case dragonBoat = "端午", midAutumn = "中秋", nationalDay = "国庆", christmas = "圣诞"

        static func current(at date: Date, zone: TimeZone) -> Self? {
            var lunar = Calendar(identifier: .chinese)
            lunar.timeZone = zone
            let parts = lunar.dateComponents([.month, .day], from: date)
            if parts.isLeapMonth != true, let month = parts.month, let day = parts.day {
                switch (month, day) {
                case (1, 1...7): return .spring
                case (1, 15): return .lantern
                case (5, 5): return .dragonBoat
                case (8, 15): return .midAutumn
                case (12, 29...30):
                    if let tomorrow = lunar.date(byAdding: .day, value: 1, to: date),
                       lunar.component(.month, from: tomorrow) == 1 { return .eve }
                default: break
                }
            }
            var solar = Calendar(identifier: .gregorian)
            solar.timeZone = zone
            switch (solar.component(.month, from: date), solar.component(.day, from: date)) {
            case (1, 1): return .newYear
            case (10, 1...3): return .nationalDay
            case (12, 24...25): return .christmas
            default: return nil
            }
        }
    }

    struct Forecast {
        var zone: TimeZone
        var sunrise: Date?
        var sunset: Date?
        var isDay: Bool?
        var code: Int?
    }

    var light: Light
    var sky: Sky
    var festival: Festival?
    var isNight: Bool { light == .night }

    static func resolve(at now: Date, forecast: Forecast? = nil, zone: TimeZone = .current) -> Self {
        let localZone = forecast?.zone ?? zone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = localZone
        let light: Light
        if let rise = forecast?.sunrise, let set = forecast?.sunset, rise < set,
           calendar.isDate(now, inSameDayAs: rise), calendar.isDate(now, inSameDayAs: set) {
            if now < rise || now >= set { light = .night }
            else if now.timeIntervalSince(rise) < 1800 { light = .dawn }
            else if set.timeIntervalSince(now) <= 1800 { light = .dusk }
            else { light = .day }
        } else {
            let hour = calendar.component(.hour, from: now)
            let day = forecast?.isDay ?? (6..<18).contains(hour)
            light = day ? .day : .night
        }
        return Self(light: light, sky: Sky(code: forecast?.code), festival: Festival.current(at: now, zone: localZone))
    }

    func applying(mode: Mode, weather: Bool, festivals: Bool) -> Self {
        var result = self
        if mode != .automatic { result.light = mode == .night ? .night : .day }
        if !weather { result.sky = .unknown }
        if !festivals { result.festival = nil }
        return result
    }
}
