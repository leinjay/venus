import Foundation
import CoreLocation

enum AtlasAmapRoutes {
    enum Failure: LocalizedError {
        case network
        case invalidResponse
        case serviceUnavailable
        case keyRejected
        case quota
        case unsupportedArea
        case noRoute
        case unalignedGeometry

        var errorDescription: String? {
            switch self {
            case .network: "无法连接高德路线服务，请稍后重试。"
            case .invalidResponse: "高德路线服务返回了无法读取的数据。"
            case .serviceUnavailable: "高德路线服务暂时不可用，请稍后重试。"
            case .keyRejected: "高德路线服务未授权。请核对 Web 服务 Key 和开放平台配置。"
            case .quota: "高德路线服务已限流或配额不足。"
            case .unsupportedArea: "高德路线服务暂不覆盖所选区域。"
            case .noRoute: "未查到符合当前出行方式的路线。"
            case .unalignedGeometry: "该路线暂时无法对齐地图坐标，请重新规划。"
            }
        }
    }

    private typealias Object = [String: Any]

    private final class RouteRequestDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 18
        return URLSession(configuration: configuration, delegate: RouteRequestDelegate(), delegateQueue: nil)
    }()

    static func drivingURL(stops: [AtlasPlace], datum: AtlasMapDatum) -> URL? {
        guard let destination = stops.last, stops.allSatisfy({ $0.coordinate.isValid }) else { return nil }
        let via = stops.dropLast()
        let point = destination.coordinate
        var url = URLComponents()
        url.scheme = "iosamap"
        url.host = via.isEmpty ? "navi" : "path"
        var fields = [URLQueryItem(name: "sourceApplication", value: "Venus 四隅"),
                      URLQueryItem(name: "dev", value: datum == .gcj02 ? "0" : "1")]
        if via.isEmpty {
            fields += [.init(name: "poiname", value: destination.name), .init(name: "lat", value: String(point.latitude)),
                       .init(name: "lon", value: String(point.longitude)), .init(name: "style", value: "0")]
        } else {
            fields += [.init(name: "t", value: "0"), .init(name: "m", value: "0"), .init(name: "dname", value: destination.name),
                       .init(name: "dlat", value: String(point.latitude)), .init(name: "dlon", value: String(point.longitude)),
                       .init(name: "vian", value: String(via.count)),
                       .init(name: "vialats", value: via.map { String($0.coordinate.latitude) }.joined(separator: "|")),
                       .init(name: "vialons", value: via.map { String($0.coordinate.longitude) }.joined(separator: "|")),
                       .init(name: "vianames", value: via.map { $0.name.replacingOccurrences(of: "|", with: " ") }.joined(separator: "|"))]
        }
        url.queryItems = fields
        return url.url
    }

    static func legs(from: AtlasPlace, to: AtlasPlace, mode: AtlasTransit, key: String,
                    datum: AtlasMapDatum, alternatives: Bool) async throws -> [AtlasRoute.Leg] {
        let requestedPoints = [from.coordinate, to.coordinate]
        guard requestedPoints.allSatisfy({ $0.isValid && AtlasGCJ02.isWithinBounds($0) }) else {
            throw Failure.unsupportedArea
        }
        var points = requestedPoints
        var geometry: AtlasMapDatum? = datum
        if datum == .gps {
            let conversion = try await request("/v3/assistant/coordinate/convert", fields: [
                .init(name: "locations", value: requestedPoints.map(wireCoordinate).joined(separator: "|")),
                .init(name: "coordsys", value: "gps")
            ], key: key)
            points = text(conversion["locations"])?.split(separator: ";").compactMap(parseCoordinate) ?? []
            guard points.count == requestedPoints.count else { throw Failure.invalidResponse }
            if !zip(requestedPoints, points).allSatisfy({ AtlasGCJ02.offset($0).distance(to: $1) <= 10 }) { geometry = nil }
        }

        var fields = [
            URLQueryItem(name: "origin", value: wireCoordinate(points[0])),
            URLQueryItem(name: "destination", value: wireCoordinate(points[1]))
        ]
        if mode == .transit {
            let (origin, destination) = (points[0], points[1])
            async let startCity = cityCode(at: origin, key: key)
            async let endCity = cityCode(at: destination, key: key)
            let cities = try await (startCity, endCity)
            fields += [
                .init(name: "city", value: cities.0),
                .init(name: "cityd", value: cities.1),
                .init(name: "extensions", value: "all"),
                .init(name: "nightflag", value: "1")
            ]
            // The v3 schema documents the transfer, stop and railway details consumed here.
            let response = try await request("/v3/direction/transit/integrated", fields: fields, key: key)
            try Task.checkCancellation()
            return [try transit(response, datum: geometry)]
        }

        guard let geometry else { throw Failure.unalignedGeometry }
        let endpoint: String
        switch mode {
        case .walking: endpoint = "walking"
        case .driving: endpoint = "driving"
        case .cycling: endpoint = "bicycling"
        case .transit: throw Failure.noRoute
        }
        if mode == .driving && alternatives { fields.append(.init(name: "strategy", value: "32")) }
        fields.append(.init(name: "show_fields", value: mode == .driving ? "cost,polyline,navi,tmcs" : "cost,polyline,navi"))
        let response = try await request("/v5/direction/" + endpoint, fields: fields, key: key)
        try Task.checkCancellation()
        return try roads(response, alternatives: alternatives, from: from.coordinate, to: to.coordinate, driving: mode == .driving, datum: geometry)
    }

    private static func cityCode(at point: AtlasCoordinate, key: String) async throws -> String {
        let result = try await request("/v3/geocode/regeo", fields: [
            .init(name: "location", value: wireCoordinate(point)),
            .init(name: "extensions", value: "base")
        ], key: key)
        let address = object(object(result["regeocode"])["addressComponent"])
        guard let code = text(address["citycode"]), (3...4).contains(code.count),
              code.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw Failure.unsupportedArea
        }
        return code
    }

    private static func request(_ path: String, fields: [URLQueryItem], key: String) async throws -> Object {
        guard !key.isEmpty else { throw Failure.keyRejected }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "restapi.amap.com"
        components.path = path
        components.queryItems = fields + [.init(name: "output", value: "json"), .init(name: "key", value: key)]
        guard let url = components.url else { throw Failure.invalidResponse }
        do {
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (body, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url?.host == "restapi.amap.com",
                  http.url?.scheme == "https" else { throw Failure.invalidResponse }
            switch http.statusCode {
            case 200: break
            case 401, 403: throw Failure.keyRejected
            case 429: throw Failure.quota
            default: throw Failure.serviceUnavailable
            }
            let limit = 4_000_000
            guard response.expectedContentLength <= limit else { throw Failure.invalidResponse }
            var data = Data()
            for try await byte in body {
                guard data.count < limit else { throw Failure.invalidResponse }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard let value = (try? JSONSerialization.jsonObject(with: data)) as? Object else {
                throw Failure.invalidResponse
            }
            return try requireSuccess(value)
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as Failure {
            throw failure
        } catch {
            try Task.checkCancellation()
            // The request URL contains the configured key, so the transport error stays private.
            throw Failure.network
        }
    }

    private static func requireSuccess(_ value: Object) throws -> Object {
        guard text(value["status"]) == "1" else {
            switch text(value["infocode"]) {
            case "10001", "10002", "10005", "10006", "10007", "10008", "10009", "10012": throw Failure.keyRejected
            case "10003", "10004", "10010", "10014", "10015", "10019", "10020", "10021", "10022", "40000", "40002": throw Failure.quota
            case "20800": throw Failure.unsupportedArea
            case "20801", "20802", "20803": throw Failure.noRoute
            default: throw Failure.serviceUnavailable
            }
        }
        return value
    }

    private static func roads(_ response: Object, alternatives: Bool, from: AtlasCoordinate, to: AtlasCoordinate,
                              driving: Bool, datum: AtlasMapDatum) throws -> [AtlasRoute.Leg] {
        var result: [AtlasRoute.Leg] = []
        for path in objects(object(response["route"])["paths"]) {
            let steps = objects(path["steps"])
            let geometry = routeSteps(steps, datum: datum, driving: driving)
            guard let start = geometry.points.first, let end = geometry.points.last, geometry.points.count > 1,
                  start.distance(to: from) <= 230, end.distance(to: to) <= 230,
                  let distance = number(path["distance"]), distance > 0,
                  let duration = number(object(path["cost"])["duration"]) ?? number(path["duration"]), duration > 0 else { continue }
            guard !result.contains(where: { $0.points == geometry.points }) else { continue }
            let count = text(object(path["cost"])["traffic_lights"]) ?? text(path["traffic_lights"])
            let lights = count.flatMap { Int($0) }.flatMap { (0...100_000).contains($0) ? $0 : nil }
            result.append(.init(points: geometry.points, distance: distance, travelTime: duration,
                                maneuvers: geometry.maneuvers, source: .amap, traffic: driving ? traffic(in: steps) : nil,
                                trafficLights: driving ? lights : nil))
            if !alternatives || result.count == 3 { break }
        }
        guard !result.isEmpty else { throw Failure.noRoute }
        return result
    }

    private static func transit(_ response: Object, datum: AtlasMapDatum?) throws -> AtlasRoute.Leg {
        for plan in objects(object(response["route"])["transits"]) {
            let segments = objects(plan["segments"])
            guard segments.allSatisfy({ object($0["taxi"]).isEmpty }) else { continue }
            let stages = segments.flatMap { Self.stages(in: $0, datum: datum) }
            guard !stages.isEmpty else { continue }
            let distance = number(plan["distance"]) ?? stages.reduce(0) { $0 + $1.distance }
            let duration = number(plan["duration"]) ?? number(object(plan["cost"])["duration"]) ??
                stages.reduce(0) { $0 + $1.travelTime }
            guard duration > 0 else { continue }
            // Transit can have a stage without route geometry. Keep the shapes separate.
            return AtlasRoute.Leg(points: [], distance: distance, travelTime: duration, transitStages: stages, source: .amap)
        }
        throw Failure.noRoute
    }

    private static func stages(in segment: Object, datum: AtlasMapDatum?) -> [AtlasTransitStage] {
        var result: [AtlasTransitStage] = []
        let walk = object(segment["walking"])
        let steps = objects(walk["steps"])
        let walkingDistance = number(walk["distance"]) ?? steps.reduce(0) { $0 + stepDistance($1) }
        if walkingDistance > 0 || !steps.isEmpty {
            let geometry = routeSteps(steps, datum: datum)
            result.append(.init(kind: .walking, title: "步行", points: geometry.points, distance: walkingDistance,
                                travelTime: number(walk["duration"]) ?? 0, maneuvers: geometry.maneuvers))
        }

        // A buslines array contains alternate lines for the same segment, not successive transfers.
        let bus = objects(object(segment["bus"])["buslines"])
        if let stage = bus.lazy.compactMap({ ride($0, railway: false, datum: datum) }).first {
            result.append(stage)
        } else if let rail = ride(object(segment["railway"]), railway: true, datum: datum) {
            result.append(rail)
        }
        return result
    }

    private static func ride(_ line: Object, railway: Bool, datum: AtlasMapDatum?) -> AtlasTransitStage? {
        guard let name = text(line["name"]), let boarding = station(line["departure_stop"], datum: datum),
              let alighting = station(line["arrival_stop"], datum: datum) else { return nil }
        let type = text(line["type"]) ?? ""
        let kind: AtlasTransitStage.Kind
        if railway { kind = .rail }
        else if type.contains("地铁") || type.contains("轨道") || type.contains("轻轨") { kind = .subway }
        else if type.contains("轮渡") || type.contains("客轮") { kind = .ferry }
        else { kind = .bus }
        let vias = objects(line["via_stops"]) + objects(line["via_stop"])
        let trip = text(line["trip"])
        let title = railway && trip.map({ !name.contains($0) }) == true ? [trip, name].compactMap { $0 }.joined(separator: " ") : name
        return .init(kind: kind, title: title, boarding: boarding, alighting: alighting,
                     viaStops: vias.compactMap { station($0, datum: datum) },
                     points: polyline(line["polyline"], datum: datum),
                     distance: number(line["distance"]) ?? 0, travelTime: number(line["duration"]) ?? 0)
    }

    private static func station(_ value: Any?, datum: AtlasMapDatum?) -> AtlasTransitStage.Station? {
        let data = object(value)
        guard let name = text(data["name"]) else { return nil }
        let coordinate = datum.flatMap { space in text(data["location"]).flatMap { parseCoordinate($0[...]) }.map(space.fromAmap) }
        return .init(name: name, coordinate: coordinate)
    }

    private static func routeSteps(_ steps: [Object], datum: AtlasMapDatum?, driving: Bool = false) ->
        (points: [AtlasCoordinate], maneuvers: [AtlasRoute.Leg.Maneuver]) {
        var points: [AtlasCoordinate] = []
        var maneuvers: [AtlasRoute.Leg.Maneuver] = []
        var offset = 0.0
        var missingGeometry = false
        for (index, step) in steps.enumerated() {
            let stepPoints = polyline(step["polyline"], datum: datum)
            if stepPoints.isEmpty, stepDistance(step) >= 12 { missingGeometry = true }
            if let previous = points.last, let next = stepPoints.first, previous.distance(to: next) > 40 {
                missingGeometry = true
            }
            points += points.last == stepPoints.first ? Array(stepPoints.dropFirst()) : stepPoints
            let length = stepDistance(step)
            if let instruction = text(step["instruction"]) {
                // A driving step describes travelling along this road, then acting at its end.
                let navi = object(step["navi"])
                let action = [text(navi["action"]), text(navi["assistant_action"])].compactMap { $0 }
                    .first { !$0.hasPrefix("无") && $0 != "直连" }
                let nextRoad = driving && index + 1 < steps.count ? text(steps[index + 1]["road_name"]) : nil
                maneuvers.append(.init(instruction: instruction, afterMeters: driving ? offset + length : offset,
                                       action: driving ? action : nil,
                                       roadAfterTurn: nextRoad == text(step["road_name"]) ? nil : nextRoad,
                                       roadName: driving ? text(step["road_name"]) : nil))
            }
            offset += length
        }
        return (missingGeometry ? [] : points, maneuvers)
    }

    private static func traffic(in steps: [Object]) -> [AtlasRoute.Leg.TrafficSection]? {
        typealias Section = AtlasRoute.Leg.TrafficSection
        var sections: [Section] = []
        func append(_ status: Section.Status, meters: Double) {
            guard meters > 0 else { return }
            if sections.last?.status == status { sections[sections.count - 1].distance += meters }
            else { sections.append(Section(status: status, distance: meters)) }
        }
        for step in steps {
            let length = stepDistance(step)
            var covered = 0.0
            for tmc in objects(step["tmcs"]) {
                guard let meters = number(tmc["tmc_distance"]), meters > 0 else { continue }
                let status: Section.Status = switch text(tmc["tmc_status"]) {
                case "畅通", "1": .clear
                case "缓行", "2": .slow
                case "拥堵", "3": .congested
                case "严重拥堵", "4": .severe
                default: .unknown
                }
                let portion = min(meters, max(0, length - covered))
                append(status, meters: portion)
                covered += portion
            }
            append(.unknown, meters: length - covered)
        }
        return sections.contains { $0.status != .unknown } ? sections : nil
    }

    private static func stepDistance(_ step: Object) -> Double {
        number(step["step_distance"]) ?? number(step["distance"]) ?? 0
    }

    private static func polyline(_ value: Any?, datum: AtlasMapDatum?) -> [AtlasCoordinate] {
        guard let datum, let value = text(value) else { return [] }
        // Retain every turn. Providers may repeat the last point at a step boundary.
        let pairs = value.split(separator: ";")
        let points = pairs.compactMap(parseCoordinate)
        guard points.count == pairs.count else { return [] }
        return points.map(datum.fromAmap)
    }

    private static func parseCoordinate(_ value: Substring) -> AtlasCoordinate? {
        let fields = value.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 2, let longitude = Double(fields[0]), let latitude = Double(fields[1]) else { return nil }
        let point = AtlasCoordinate(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
        return point.isValid ? point : nil
    }

    private static func wireCoordinate(_ point: AtlasCoordinate) -> String {
        String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), point.longitude, point.latitude)
    }

    private static func object(_ value: Any?) -> Object { value as? Object ?? [:] }
    private static func objects(_ value: Any?) -> [Object] { value as? [Object] ?? [] }

    private static func text(_ value: Any?) -> String? {
        let result = ((value as? String) ?? (value as? NSNumber)?.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = text(value).flatMap(Double.init), number.isFinite, number >= 0 else { return nil }
        return number
    }
}

enum AtlasMapDatum {
    case gps, gcj02

    static func matching(map: CLLocation, gps: CLLocation) -> Self? {
        let time = abs(map.timestamp.timeIntervalSince(gps.timestamp))
        guard time < 3, (0...50).contains(map.horizontalAccuracy), (0...50).contains(gps.horizontalAccuracy) else { return nil }
        let raw = AtlasCoordinate(gps.coordinate)
        guard AtlasGCJ02.isWithinBounds(raw) else { return nil }
        let displayed = AtlasCoordinate(map.coordinate)
        let precise = min(90, max(18, map.horizontalAccuracy + gps.horizontalAccuracy + time * max(0, gps.speed)))
        let unchanged = raw.distance(to: displayed)
        let shifted = AtlasGCJ02.offset(raw).distance(to: displayed)
        if shifted <= precise, unchanged > shifted + 50 { return .gcj02 }
        if unchanged <= precise, shifted > unchanged + 50 { return .gps }
        return nil
    }

    func fromAmap(_ coordinate: AtlasCoordinate) -> AtlasCoordinate {
        self == .gcj02 ? coordinate : AtlasGCJ02.unoffset(coordinate)
    }

    func fromGPS(_ fix: CLLocation) -> CLLocation {
        let point = AtlasCoordinate(fix.coordinate)
        guard self == .gcj02, AtlasGCJ02.isWithinBounds(point) else { return fix }
        return CLLocation(coordinate: AtlasGCJ02.offset(point).value, altitude: fix.altitude,
                          horizontalAccuracy: fix.horizontalAccuracy, verticalAccuracy: fix.verticalAccuracy,
                          course: fix.course, courseAccuracy: fix.courseAccuracy, speed: fix.speed,
                          speedAccuracy: fix.speedAccuracy, timestamp: fix.timestamp)
    }
}

// Forward offset adapted from googollee/eviltransform. The BSD license follows below.
enum AtlasGCJ02 {
    static func isWithinBounds(_ point: AtlasCoordinate) -> Bool {
        (0.8293...55.8271).contains(point.latitude) && (72.004...137.8347).contains(point.longitude)
    }

    static func offset(_ point: AtlasCoordinate) -> AtlasCoordinate {
        guard isWithinBounds(point) else { return point }
        let x = point.longitude - 105
        let y = point.latitude - 35
        let xRadians = x * .pi
        let yRadians = y * .pi
        let wave = 20 * sin(6 * xRadians) + 20 * sin(2 * xRadians)
        let latWaves = wave + 20 * sin(yRadians) + 40 * sin(yRadians / 3) + 160 * sin(yRadians / 12) + 320 * sin(yRadians / 30)
        let lonWaves = wave + 20 * sin(xRadians) + 40 * sin(xRadians / 3) + 150 * sin(xRadians / 12) + 300 * sin(xRadians / 30)
        let root = sqrt(abs(x))
        let lat = -100 + 2 * x + 3 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * root + latWaves * (2.0 / 3.0)
        let lon = 300 + x + 2 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * root + lonWaves * (2.0 / 3.0)
        let radians = point.latitude / 180 * .pi
        let sinLatitude = sin(radians)
        let equatorialRadius = 6_378_137.0
        let eccentricitySquared = 0.006693421622965943
        let denominator = 1 - eccentricitySquared * sinLatitude * sinLatitude
        let rootDenominator = sqrt(denominator)
        let meridianRadius = equatorialRadius * (1 - eccentricitySquared) / (denominator * rootDenominator)
        let normalRadius = equatorialRadius / rootDenominator
        return AtlasCoordinate(CLLocationCoordinate2D(
            latitude: point.latitude + lat * 180 / (meridianRadius * .pi),
            longitude: point.longitude + lon * 180 / (normalRadius * cos(radians) * .pi)
        ))
    }

    static func unoffset(_ point: AtlasCoordinate) -> AtlasCoordinate {
        guard isWithinBounds(point) else { return point }
        var estimate = point
        // The offsets vary smoothly near an aligned trip. Correct the residual before rendering.
        for _ in 0..<4 {
            let actual = offset(estimate)
            estimate = AtlasCoordinate(CLLocationCoordinate2D(
                latitude: estimate.latitude + point.latitude - actual.latitude,
                longitude: estimate.longitude + point.longitude - actual.longitude
            ))
        }
        return estimate
    }
}
/*
BSD-2-Clause
Copyright (c) 2015, Googol Lee <i@googol.im>, @gutenye, @xingxing, @bewantbe,
@GhostFlying, @larryli, @gumblex,@lbt05, @chenweiyj
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:
1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.
THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR
ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
The views and conclusions contained in the software and documentation are those
of the authors and should not be interpreted as representing official policies,
either expressed or implied, of the FreeBSD Project.
*/

extension AtlasAmapRoutes {
    // A single alternatives query supplies both fresh traffic and comparable ETAs.
    static func trafficChoices(along line: [AtlasCoordinate], from origin: AtlasCoordinate,
                               to destination: AtlasPlace, key: String, datum: AtlasMapDatum) async throws
        -> (match: AtlasRoute.Leg?, faster: AtlasRoute.Leg?) {
        let choices = try await legs(from: AtlasPlace(name: "当前位置", coordinate: origin), to: destination,
                                    mode: .driving, key: key, datum: datum, alternatives: true)
        try Task.checkCancellation()
        let east = cos(origin.latitude * .pi / 180) * 111_320
        func path(_ points: [AtlasCoordinate]) -> AtlasTraffic.Path? {
            AtlasTraffic.Path(points.map {
                CGPoint(x: ($0.longitude - origin.longitude) * east, y: ($0.latitude - origin.latitude) * 111_320)
            })
        }
        guard let expected = path(line) else { return (nil, nil) }
        var matched: AtlasRoute.Leg?
        var other: AtlasRoute.Leg?
        for leg in choices {
            guard let candidate = path(leg.points) else { continue }
            if expected.matches(candidate) {
                if matched == nil || matched?.traffic == nil { matched = leg }
            } else if let start = leg.points.first, start.distance(to: origin) <= 15,
                      leg.travelTime < (other?.travelTime ?? .infinity) {
                other = leg
            }
        }
        return (matched, other)
    }
}
