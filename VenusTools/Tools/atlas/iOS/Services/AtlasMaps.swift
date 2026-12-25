import MapKit

@MainActor
enum AtlasMaps {
    static var mainlandDatum: AtlasMapDatum?
    // A city-qualified query from the assistant should not use an implicit device location.
    static func search(_ query: String) async throws -> [AtlasPlace] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        return try await places(for: request, fallbackName: query)
    }

    static func search(_ query: String, near coordinate: AtlasCoordinate, nearby: Bool = false) async throws -> [AtlasPlace] {
        let maximumDistance: CLLocationDistance = 6_000
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        let span = nearby ? maximumDistance * 2 : 40_000
        request.region = MKCoordinateRegion(center: coordinate.value, latitudinalMeters: span, longitudinalMeters: span)
        if #available(iOS 18.0, *), nearby { request.regionPriority = .required }
        let places = try await places(for: request, fallbackName: query)
        guard nearby else { return places }
        return places.map { ($0, coordinate.distance(to: $0.coordinate)) }
            .filter { $0.1 <= maximumDistance }
            .sorted { $0.1 < $1.1 }
            .map { $0.0 }
    }

    static func resolve(_ completion: MKLocalSearchCompletion, near coordinate: AtlasCoordinate) async throws -> [AtlasPlace] {
        let request = MKLocalSearch.Request(completion: completion)
        request.region = MKCoordinateRegion(center: coordinate.value, latitudinalMeters: 40_000, longitudinalMeters: 40_000)
        return try await places(for: request, fallbackName: completion.title)
    }

    private static func places(for request: MKLocalSearch.Request, fallbackName: String) async throws -> [AtlasPlace] {
        let search = MKLocalSearch(request: request)
        do {
            let result = try await withTaskCancellationHandler {
                try await search.start()
            } onCancel: {
                search.cancel()
            }
            try Task.checkCancellation()
            return result.mapItems.compactMap { item in
                let coordinate: AtlasCoordinate
                let address: String?
                if #available(iOS 26.0, *) {
                    coordinate = AtlasCoordinate(item.location.coordinate)
                    address = item.address?.fullAddress
                } else {
                    let placemark = item.placemark
                    coordinate = AtlasCoordinate(placemark.coordinate)
                    address = [placemark.administrativeArea, placemark.locality, placemark.subLocality, placemark.thoroughfare,
                               placemark.subThoroughfare].compactMap { $0 }.reduce(into: [String]()) { parts, part in
                        if !parts.contains(part) { parts.append(part) }
                    }.joined(separator: " ")
                }
                guard coordinate.isValid else { return nil }
                return AtlasPlace(name: item.name ?? fallbackName, address: address ?? "", coordinate: coordinate)
            }
        } catch let error as MKError where error.code == .placemarkNotFound {
            return []
        }
    }

    static func route(title: String, mode: AtlasTransit, stops: [AtlasPlace], requireGuidance: Bool = false,
                      startsAtUser: Bool = false) async throws -> AtlasRoute {
        let results = try await routes(title: title, mode: mode, stops: stops, requireGuidance: requireGuidance,
                                       startsAtUser: startsAtUser, alternatives: false)
        guard let first = results.first else { throw AtlasRoutingError.noRoute(mode) }
        return first
    }

    static func routes(title: String, mode: AtlasTransit, stops: [AtlasPlace], requireGuidance: Bool,
                       startsAtUser: Bool, alternatives: Bool) async throws -> [AtlasRoute] {
        let key = mode == .transit ? try AtlasRoutingSettings.key() : (try? AtlasRoutingSettings.key())
        if mode == .transit, requireGuidance, key == nil { throw AtlasRoutingError.transitNeedsKey }

        var options: [[AtlasRoute.Leg]] = []
        for (index, pair) in zip(stops, stops.dropFirst()).enumerated() {
            try Task.checkCancellation()
            let (source, destination) = pair
            let prefersAmap = mode == .driving && key != nil &&
                UserDefaults.standard.bool(forKey: AtlasRoutingSettings.preferDrivingKey) &&
                AtlasGCJ02.isWithinBounds(source.coordinate) && AtlasGCJ02.isWithinBounds(destination.coordinate)
            @MainActor func apple() async throws -> [AtlasRoute.Leg] {
                try await appleLegs(from: source, to: destination, mode: mode,
                                    startsAtUser: startsAtUser && index == 0, alternatives: alternatives)
            }
            @MainActor func amap() async throws -> [AtlasRoute.Leg] {
                try Task.checkCancellation()
                guard let key else { throw mode == .transit ? AtlasRoutingError.transitNeedsKey : .noRoute(mode) }
                return try await AtlasAmapRoutes.legs(from: source, to: destination, mode: mode, key: key,
                                                       datum: mainlandDatum ?? .gps, alternatives: alternatives)
            }
            do {
                if prefersAmap {
                    do { options.append(try await amap()) }
                    catch {
                        try Task.checkCancellation()
                        options.append(try await apple())
                    }
                } else if mode != .transit, let results = try? await apple() {
                    options.append(results)
                } else {
                    options.append(try await amap())
                }
            } catch {
                try Task.checkCancellation()
                if requireGuidance { throw error }
                options.append([])
            }
        }
        try Task.checkCancellation()
        return try AtlasRouteGeometry.candidates(options).map { legs in
            let route = AtlasRoute(title: title, mode: mode, stops: stops, legs: legs)
            if requireGuidance, !route.canGuide { throw AtlasRoutingError.noRoute(mode) }
            return route
        }
    }

    private static func appleLegs(from source: AtlasPlace, to destination: AtlasPlace, mode: AtlasTransit,
                                  startsAtUser: Bool, alternatives: Bool) async throws -> [AtlasRoute.Leg] {
        let request = MKDirections.Request()
        request.source = startsAtUser ? .forCurrentLocation() : source.mapItem
        request.destination = destination.mapItem
        request.transportType = mode.transport
        request.requestsAlternateRoutes = alternatives
        let directions = MKDirections(request: request)
        let response = try await withTaskCancellationHandler {
            try await directions.calculate()
        } onCancel: {
            directions.cancel()
        }
        try Task.checkCancellation()
        var results: [AtlasRoute.Leg] = []
        for route in response.routes where route.polyline.pointCount > 1 && route.distance > 0 {
            let leg = appleLeg(route)
            guard !results.contains(where: { $0.points == leg.points }) else { continue }
            results.append(leg)
            if !alternatives || results.count == 3 { break }
        }
        guard !results.isEmpty else { throw AtlasRoutingError.noRoute(mode) }
        return results
    }

    private static func appleLeg(_ route: MKRoute) -> AtlasRoute.Leg {
        let line = route.polyline
        let stride = max(1, (line.pointCount + 1999) / 2000)
        var points = Swift.stride(from: 0, to: line.pointCount, by: stride).map {
            AtlasCoordinate(line.points()[$0].coordinate)
        }
        let last = AtlasCoordinate(line.points()[line.pointCount - 1].coordinate)
        if points.last != last { points.append(last) }

        let steps = route.steps
        let usesEndOfStep = instructionsAtEnd(of: steps)
        let stepLength = steps.reduce(0) { $0 + max(0, $1.distance) }
        let scale = stepLength > 0 ? route.distance / stepLength : 1
        var offset = 0.0
        let maneuvers: [AtlasRoute.Leg.Maneuver] = steps.enumerated().compactMap { index, step in
            let start = offset
            offset += max(0, step.distance) * scale
            if index == 0, step.distance < 1, steps.count > 1 { return nil }
            let instruction = step.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            return instruction.isEmpty ? nil : .init(instruction: instruction, afterMeters: min(usesEndOfStep ? offset : start, route.distance))
        }
        return .init(points: points, distance: route.distance, travelTime: route.expectedTravelTime,
                     maneuvers: maneuvers, source: .mapKit)
    }

    // Regional directions can describe the turn at either boundary. Compare the written
    // left/right turns with the road bearings where successive step polylines meet.
    private static func instructionsAtEnd(of steps: [MKRoute.Step]) -> Bool {
        func direction(_ step: MKRoute.Step) -> Int {
            let symbol = AtlasRoute.Leg.Maneuver(instruction: step.instructions, afterMeters: 0).symbol
            if symbol.hasSuffix(".left") { return -1 }
            if symbol.hasSuffix(".right") { return 1 }
            return 0
        }
        func approach(_ line: MKPolyline, entering: Bool) -> Double? {
            guard line.pointCount > 1 else { return nil }
            let points = line.points()
            let end = entering ? line.pointCount - 1 : 0
            let junction = points[end]
            for offset in 1..<line.pointCount {
                let other = points[entering ? end - offset : offset]
                guard junction.distance(to: other) >= 6 else { continue }
                let sign = entering ? 1.0 : -1.0
                return atan2((junction.x - other.x).remainder(dividingBy: MKMapRect.world.width) * sign,
                             (other.y - junction.y) * sign) * 180 / .pi
            }
            return nil
        }
        var votes = 0
        for (before, after) in zip(steps, steps.dropFirst()) {
            guard let incoming = approach(before.polyline, entering: true),
                  let outgoing = approach(after.polyline, entering: false) else { continue }
            let angle = (outgoing - incoming).remainder(dividingBy: 360)
            guard abs(angle) > 26, abs(angle) < 155 else { continue }
            let sign = angle > 0 ? 1 : -1
            if direction(before) == sign { votes += 1 }
            if direction(after) == sign { votes -= 1 }
        }
        return votes == 0 ? (steps.first?.distance ?? 0) < 1 : votes > 0
    }
}

extension AtlasMaps {
    static func describe(_ place: AtlasPlace) async throws -> AtlasPlace {
        if !place.address.isEmpty { return place }
        let coordinate = place.coordinate
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var result = place
        if #available(iOS 26.0, *) {
            if let request = MKReverseGeocodingRequest(location: location) {
                let items = try await withTaskCancellationHandler {
                    try await request.mapItems
                } onCancel: {
                    request.cancel()
                }
                result.address = items.first?.address?.fullAddress ?? ""
            }
        } else {
            let geocoder = CLGeocoder()
            let matches = try await withTaskCancellationHandler {
                try await geocoder.reverseGeocodeLocation(location)
            } onCancel: {
                geocoder.cancelGeocode()
            }
            if let match = matches.first {
                let street = [match.thoroughfare, match.subThoroughfare].compactMap { $0 }.joined(separator: " ")
                result.address = [match.administrativeArea, match.locality, match.subLocality, street].compactMap { $0 }
                    .reduce(into: [String]()) { parts, part in
                        if !part.isEmpty && !parts.contains(part) { parts.append(part) }
                    }.joined(separator: " ")
            }
        }
        try Task.checkCancellation()
        return result
    }
}
