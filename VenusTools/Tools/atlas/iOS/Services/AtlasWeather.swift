import Foundation

struct AtlasWeather: Decodable {
    enum Source {
        case openMeteo, metNorway

        var name: String {
            switch self {
            case .openMeteo: return "Open-Meteo"
            case .metNorway: return "挪威气象研究所（MET Norway）"
            }
        }

        var attribution: URL {
            switch self {
            case .openMeteo: return URL(string: "https://open-meteo.com/")!
            case .metNorway: return URL(string: "https://docs.api.met.no/doc/locationforecast/HowTO")!
            }
        }

        var timeReference: String { self == .openMeteo ? "地点当地时间" : "世界时 UTC" }
    }

    struct Current: Decodable {
        let time: String
        let temperature2m: Double?
        let isDay: Int?
        let weatherCode: Int?
        let cloudCover: Double?
        let surfacePressure: Double?
        let pressureMsl: Double?
        let windSpeed10m: Double?
        let relativeHumidity2m: Double?

        private enum CodingKeys: String, CodingKey {
            case time
            case temperature2m = "temperature_2m"
            case isDay = "is_day"
            case weatherCode = "weather_code"
            case cloudCover = "cloud_cover"
            case surfacePressure = "surface_pressure"
            case pressureMsl = "pressure_msl"
            case windSpeed10m = "wind_speed_10m"
            case relativeHumidity2m = "relative_humidity_2m"
        }

        var condition: AtlasWeatherCondition { .init(code: weatherCode, isNight: isDay == 0) }
    }

    struct Day: Identifiable {
        let id: String
        let condition: AtlasWeatherCondition
        let low: Double?
        let high: Double?
        let rainChance: Double?
        var sunrise: String?
        var sunset: String?
    }

    struct Daily: Decodable {
        let days: [Day]

        private enum CodingKeys: String, CodingKey {
            case time, sunrise, sunset
            case low = "temperature_2m_min"
            case high = "temperature_2m_max"
            case code = "weather_code"
            case rainChance = "precipitation_probability_max"
        }

        init(days: [Day]) { self.days = days }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let time = try values.decode([String].self, forKey: .time)
            let lows = try values.decodeIfPresent([Double?].self, forKey: .low) ?? []
            let highs = try values.decodeIfPresent([Double?].self, forKey: .high) ?? []
            let codes = try values.decodeIfPresent([Int?].self, forKey: .code) ?? []
            let rain = try values.decodeIfPresent([Double?].self, forKey: .rainChance) ?? []
            let rises = try values.decodeIfPresent([String?].self, forKey: .sunrise) ?? []
            let sets = try values.decodeIfPresent([String?].self, forKey: .sunset) ?? []
            days = time.enumerated().compactMap { index, day in
                let low = lows.indices.contains(index) ? lows[index] : nil
                let high = highs.indices.contains(index) ? highs[index] : nil
                let chance = rain.indices.contains(index) ? rain[index] : nil
                let code = codes.indices.contains(index) ? codes[index] : nil
                guard low != nil || high != nil || chance != nil || code != nil else { return nil }
                return Day(id: day, condition: .init(code: code), low: low, high: high, rainChance: chance,
                           sunrise: rises.indices.contains(index) ? rises[index] : nil,
                           sunset: sets.indices.contains(index) ? sets[index] : nil)
            }
        }
    }

    let current: Current
    let daily: Daily?
    let elevation: Double?
    var timezone: String?
    private(set) var source = Source.openMeteo

    private enum CodingKeys: String, CodingKey { case current, daily, elevation, timezone }

    var localTime: String { current.time.replacingOccurrences(of: "T", with: " ") }

    private enum FetchError: LocalizedError {
        case invalidLocation, offline, timeout, unavailable, invalidData, status(Int)

        var errorDescription: String? {
            switch self {
            case .invalidLocation: return "无法查询此坐标的天气。"
            case .offline: return "当前没有网络连接。"
            case .timeout: return "连接天气服务超时，请稍后重试。"
            case .unavailable: return "暂时无法连接天气服务，请稍后重试。"
            case .invalidData: return "天气服务暂未提供这个地点的数据。"
            case .status(429): return "天气服务请求过于频繁，请稍后重试。"
            case .status: return "天气服务暂时无法响应，请稍后重试。"
            }
        }
    }

    static func fetch(at point: AtlasCoordinate) async throws -> Self {
        guard point.isValid else { throw FetchError.invalidLocation }
        do {
            return try await openMeteo(at: point)
        } catch {
            try Task.checkCancellation()
            if (error as? URLError)?.code == .notConnectedToInternet { throw FetchError.offline }
        }

        do {
            return try await metNorway(at: point)
        } catch {
            try Task.checkCancellation()
            if let error = error as? FetchError { throw error }
            switch (error as? URLError)?.code {
            case .notConnectedToInternet: throw FetchError.offline
            case .timedOut: throw FetchError.timeout
            default: throw error is DecodingError ? FetchError.invalidData : FetchError.unavailable
            }
        }
    }

    private static func openMeteo(at point: AtlasCoordinate) async throws -> Self {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "api.open-meteo.com"
        url.path = "/v1/forecast"
        url.queryItems = [
            .init(name: "latitude", value: coordinateParameter(point.latitude)),
            .init(name: "longitude", value: coordinateParameter(point.longitude)),
            .init(name: "current", value: "temperature_2m,is_day,weather_code,cloud_cover,surface_pressure,pressure_msl,wind_speed_10m,relative_humidity_2m"),
            .init(name: "daily", value: "temperature_2m_min,temperature_2m_max,weather_code,precipitation_probability_max,sunrise,sunset"),
            .init(name: "timezone", value: "auto"),
            .init(name: "forecast_days", value: "4"),
            .init(name: "cell_selection", value: "nearest")
        ]
        guard let requestURL = url.url else { throw URLError(.badURL) }
        let data = try await payload(for: URLRequest(url: requestURL, timeoutInterval: 6))
        let weather = try JSONDecoder().decode(Self.self, from: data)
        guard weather.current.temperature2m != nil || weather.current.weatherCode != nil ||
                weather.current.pressureMsl != nil || weather.daily?.days.isEmpty == false else { throw FetchError.invalidData }
        return weather
    }

    private static func metNorway(at point: AtlasCoordinate) async throws -> Self {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "api.met.no"
        url.path = "/weatherapi/locationforecast/2.0/compact"
        url.queryItems = [
            .init(name: "lat", value: coordinateParameter(point.latitude)),
            .init(name: "lon", value: coordinateParameter(point.longitude))
        ]
        guard let requestURL = url.url else { throw URLError(.badURL) }
        var request = URLRequest(url: requestURL, timeoutInterval: 8)
        request.setValue("VenusTools https://github.com/leinjay/venus", forHTTPHeaderField: "User-Agent")
        let data = try await payload(for: request)
        return try JSONDecoder().decode(METForecast.self, from: data).weather()
    }

    private static func coordinateParameter(_ value: Double) -> String {
        String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func payload(for request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw FetchError.unavailable }
        guard status == 200 else { throw FetchError.status(status) }
        return data
    }

    private struct METForecast: Decodable {
        struct Geometry: Decodable { let coordinates: [Double] }
        struct Properties: Decodable { let timeseries: [Sample] }
        struct Sample: Decodable {
            let time: String
            let data: Values

            struct Values: Decodable {
                struct Instant: Decodable {
                    let details: Metrics
                }
                struct Metrics: Decodable {
                    let airTemperature: Double?
                    let cloudAreaFraction: Double?
                    let airPressureAtSeaLevel: Double?
                    let windSpeed: Double?
                    let relativeHumidity: Double?

                    private enum CodingKeys: String, CodingKey {
                        case airTemperature = "air_temperature"
                        case cloudAreaFraction = "cloud_area_fraction"
                        case airPressureAtSeaLevel = "air_pressure_at_sea_level"
                        case windSpeed = "wind_speed"
                        case relativeHumidity = "relative_humidity"
                    }
                }
                struct Period: Decodable {
                    struct Summary: Decodable {
                        let symbolCode: String

                        private enum CodingKeys: String, CodingKey { case symbolCode = "symbol_code" }
                    }
                    let summary: Summary
                }
                let instant: Instant
                let nextHour: Period?
                let nextSixHours: Period?
                let nextTwelveHours: Period?

                private enum CodingKeys: String, CodingKey {
                    case instant
                    case nextHour = "next_1_hours"
                    case nextSixHours = "next_6_hours"
                    case nextTwelveHours = "next_12_hours"
                }

                var symbol: String? {
                    (nextHour ?? nextSixHours ?? nextTwelveHours)?.summary.symbolCode
                }
            }

            var code: Int? {
                guard let symbol = data.symbol else { return nil }
                switch symbol.split(separator: "_").first ?? "" {
                case let kind where kind.contains("thunder"): return 95
                case let kind where kind.contains("sleet"): return 77
                case let kind where kind.contains("snow"): return 73
                case let kind where kind.contains("rain"): return 61
                case "fog": return 45
                case "clearsky": return 0
                case "fair", "partlycloudy": return 2
                case "cloudy": return 3
                default: return nil
                }
            }
        }

        let geometry: Geometry
        let properties: Properties

        func weather() throws -> AtlasWeather {
            let samples = properties.timeseries
            guard let sample = samples.first, sample.time.count >= 16 else { throw FetchError.invalidData }
            let metrics = sample.data.instant.details
            let current = Current(time: String(sample.time.prefix(16)), temperature2m: metrics.airTemperature,
                                  isDay: sample.data.symbol.flatMap { symbol in
                                      if symbol.hasSuffix("_night") { return 0 }
                                      if symbol.hasSuffix("_day") { return 1 }
                                      return nil
                                  },
                                  weatherCode: sample.code, cloudCover: metrics.cloudAreaFraction,
                                  surfacePressure: nil, pressureMsl: metrics.airPressureAtSeaLevel,
                                  windSpeed10m: metrics.windSpeed.map { $0 * 3.6 }, relativeHumidity2m: metrics.relativeHumidity)
            let grouped = Dictionary(grouping: samples) { String($0.time.prefix(10)) }
            let days = grouped.keys.sorted().prefix(4).compactMap { day -> Day? in
                guard let entries = grouped[day] else { return nil }
                let temperatures = entries.compactMap { $0.data.instant.details.airTemperature }
                let condition = AtlasWeatherCondition(code: entries.compactMap(\.code).max())
                return Day(id: day, condition: condition, low: temperatures.min(), high: temperatures.max(), rainChance: nil)
            }
            let elevation = geometry.coordinates.indices.contains(2) ? geometry.coordinates[2] : nil
            return AtlasWeather(current: current, daily: Daily(days: days), elevation: elevation, source: .metNorway)
        }
    }

    static func number(_ value: Double?, unit: String, precision: Int = 0) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(precision))) + unit
    }
}

// Navigation samples are kept separate from weather for the selected destination.
struct AtlasDriveObservation {
    let point: AtlasCoordinate
    let received: Date
    let source: AtlasWeather.Source
    let forecast: AtlasDriveSkin.Forecast

    init(point: AtlasCoordinate, weather: AtlasWeather, received: Date) {
        self.point = point
        self.received = received
        source = weather.source
        let zone = weather.timezone.flatMap { TimeZone(identifier: $0) } ?? .current
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = Calendar(identifier: .gregorian)
        parser.timeZone = zone
        parser.dateFormat = "yyyy-MM-dd"
        let today = parser.string(from: received)
        let day = weather.daily?.days.first { $0.id == today }
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm"
        forecast = .init(zone: zone, sunrise: day?.sunrise.flatMap { parser.date(from: $0) },
                         sunset: day?.sunset.flatMap { parser.date(from: $0) },
                         isDay: weather.current.isDay.map { $0 == 1 }, code: weather.current.weatherCode)
    }

    func isFresh(at date: Date, near location: AtlasCoordinate) -> Bool {
        (0..<600).contains(date.timeIntervalSince(received)) && point.distance(to: location) < 8_000
    }

    func usable(at date: Date, near location: AtlasCoordinate?) -> Bool {
        guard (0..<1200).contains(date.timeIntervalSince(received)), let location else { return false }
        return point.distance(to: location) < 16_000
    }
}

struct AtlasWeatherCondition {
    let title: String
    let symbol: String

    init(code: Int?, isNight: Bool = false) {
        switch code ?? -1 {
        case 0: (title, symbol) = ("晴", isNight ? "moon.stars.fill" : "sun.max.fill")
        case 1, 2: (title, symbol) = ("晴间多云", isNight ? "cloud.moon.fill" : "cloud.sun.fill")
        case 3: (title, symbol) = ("阴", "cloud.fill")
        case 45, 48: (title, symbol) = ("雾", "cloud.fog.fill")
        case 51...57: (title, symbol) = ("毛毛雨", "cloud.drizzle.fill")
        case 61...67, 80...82: (title, symbol) = ("有雨", "cloud.rain.fill")
        case 71...77, 85, 86: (title, symbol) = ("有雪", "cloud.snow.fill")
        case 95...99: (title, symbol) = ("雷暴", "cloud.bolt.rain.fill")
        default: (title, symbol) = ("天气未知", "cloud")
        }
    }
}

struct AtlasCloudFrame: Equatable {
    enum Product: CaseIterable {
        case himawari, goesEast, goesWest, viirs

        var layer: String {
            switch self {
            case .himawari: return "Himawari_AHI_Band13_Clean_Infrared"
            case .goesEast: return "GOES-East_ABI_GeoColor"
            case .goesWest: return "GOES-West_ABI_GeoColor"
            case .viirs: return "VIIRS_NOAA20_CorrectedReflectance_TrueColor"
            }
        }
        var name: String {
            switch self {
            case .himawari: return "Himawari 红外"
            case .goesEast: return "GOES-East"
            case .goesWest: return "GOES-West"
            case .viirs: return "NOAA-20 日合成"
            }
        }
        var maxZoom: Int {
            switch self {
            case .himawari: return 6
            case .goesEast, .goesWest: return 7
            case .viirs: return 9
            }
        }
        var globeLongitude: Double {
            switch self {
            case .himawari: return 140.7
            case .goesEast: return -75.2
            case .goesWest: return -137.2
            case .viirs: return 0
            }
        }
        var matrix: String { "GoogleMapsCompatible_Level\(maxZoom)" }
        var tileExtension: String { self == .viirs ? "jpeg" : "png" }

        static func covering(_ point: AtlasCoordinate) -> Self {
            let latFactor = cos(point.latitude * .pi / 180)
            let candidates = Self.allCases.filter { $0 != .viirs }.map { product in
                (product, latFactor * cos((point.longitude - product.globeLongitude) * .pi / 180))
            }
            guard let (product, visibility) = candidates.max(by: { $0.1 < $1.1 }), visibility > 0.44 else { return .viirs }
            return product
        }
    }

    let product: Product
    let timestamp: String
    var template: String {
        "\(Self.root)/\(product.layer)/default/\(timestamp)/\(product.matrix)/{z}/{y}/{x}.\(product.tileExtension)"
    }
    var timeLabel: String {
        if let date = ISO8601DateFormatter().date(from: timestamp) {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        return "\(timestamp) UTC"
    }
    var source: URL {
        var components = URLComponents(string: "https://worldview.earthdata.nasa.gov/")!
        components.queryItems = [.init(name: "l", value: product.layer), .init(name: "t", value: timestamp)]
        return components.url!
    }
    private static let root = "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best"

    static func latest(at point: AtlasCoordinate) async throws -> Self {
        let product = Product.covering(point)
        let requestedTime: String
        if product == .viirs {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            requestedTime = TaskSchedule.dayString(Date().addingTimeInterval(-86_400), calendar: utc)
        } else {
            requestedTime = "default"
        }
        let zoom = 5
        let side = Double(1 << zoom)
        let latitude = min(85.0, max(-85.0, point.latitude)) * .pi / 180
        let x = min(Int(side) - 1, Int((point.longitude + 180) / 360 * side))
        let y = Int((1 - asinh(tan(latitude)) / .pi) / 2 * side)
        let url = URL(string: "\(root)/\(product.layer)/default/\(requestedTime)/\(product.matrix)/\(zoom)/\(y)/\(x).\(product.tileExtension)")!
        let (_, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType?.hasPrefix("image/") == true,
              let timestamp = http.value(forHTTPHeaderField: "layer-time-actual"),
              timestamp.range(of: #"^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}:\d{2}Z)?$"#, options: .regularExpression) != nil else {
            throw URLError(.badServerResponse)
        }
        return Self(product: product, timestamp: timestamp)
    }
}
