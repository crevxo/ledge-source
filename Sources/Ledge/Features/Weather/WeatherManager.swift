import CoreLocation
import SwiftUI

struct WeatherSnapshot: Equatable {
    let temperature: Double
    let apparentTemperature: Double
    let code: Int
    let isDay: Bool
    let locationName: String
    let updatedAt: Date

    var symbol: String {
        switch code {
        case 0: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1...3: return "cloud.sun.fill"
        case 45...48: return "cloud.fog.fill"
        case 51...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85...86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    var summary: String {
        switch code {
        case 0: return "Clear"
        case 1: return "Mostly clear"
        case 2: return "Partly cloudy"
        case 3: return "Cloudy"
        case 45...48: return "Fog"
        case 51...57: return "Drizzle"
        case 61...67, 80...82: return "Rain"
        case 71...77, 85...86: return "Snow"
        case 95...99: return "Thunderstorm"
        default: return "Conditions unavailable"
        }
    }
}

@MainActor
final class WeatherManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = WeatherManager()

    @Published private(set) var snapshot: WeatherSnapshot?
    @Published private(set) var authorization = CLAuthorizationStatus.notDetermined
    @Published private(set) var isLoading = false
    @Published private(set) var status = "Weather is off."

    @AppStorage("weather.celsius") var usesCelsius = false
    private let locationManager = CLLocationManager()
    private var refreshTimer: Timer?
    private var lastLocation: CLLocation?

    private override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        authorization = locationManager.authorizationStatus
    }

    func start() {
        guard refreshTimer == nil else { return }
        authorization = locationManager.authorizationStatus
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refreshTimer?.tolerance = 60
        if authorization == .authorized || authorization == .authorizedAlways { refresh() }
    }

    func stop() {
        guard refreshTimer != nil else { return }
        refreshTimer?.invalidate()
        refreshTimer = nil
        status = "Weather is off."
    }

    func requestAccess() {
        status = "Waiting for location permission…"
        locationManager.requestWhenInUseAuthorization()
    }

    func refresh() {
        authorization = locationManager.authorizationStatus
        guard authorization == .authorized || authorization == .authorizedAlways else {
            status = authorization == .notDetermined ? "Allow location to load weather." : "Location access is off."
            return
        }
        isLoading = true
        locationManager.requestLocation()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            authorization = manager.authorizationStatus
            if authorization == .authorized || authorization == .authorizedAlways { refresh() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            lastLocation = location
            await fetch(location)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            isLoading = false
            status = "Location was not available: \(error.localizedDescription)"
        }
    }

    private func fetch(_ location: CLLocation) async {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", location.coordinate.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", location.coordinate.longitude)),
            .init(name: "current", value: "temperature_2m,apparent_temperature,is_day,weather_code"),
            .init(name: "temperature_unit", value: usesCelsius ? "celsius" : "fahrenheit"),
            .init(name: "timezone", value: "auto"),
        ]
        guard let url = components.url else { return }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.setValue(AppMetadata.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw WeatherError.invalidResponse
            }
            let payload = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
            let name = await locationName(for: location)
            snapshot = WeatherSnapshot(
                temperature: payload.current.temperature,
                apparentTemperature: payload.current.apparent,
                code: payload.current.code,
                isDay: payload.current.isDay == 1,
                locationName: name,
                updatedAt: Date()
            )
            status = "Updated from Open-Meteo at \(Date().formatted(date: .omitted, time: .shortened))."
        } catch {
            status = "Weather did not update: \(error.localizedDescription)"
        }
        isLoading = false
    }

    private func locationName(for location: CLLocation) async -> String {
        await withCheckedContinuation { continuation in
            CLGeocoder().reverseGeocodeLocation(location) { places, _ in
                let place = places?.first
                continuation.resume(returning: place?.locality ?? place?.administrativeArea ?? "Current location")
            }
        }
    }
}

private struct OpenMeteoResponse: Decodable {
    struct Current: Decodable {
        let temperature: Double
        let apparent: Double
        let isDay: Int
        let code: Int
        enum CodingKeys: String, CodingKey {
            case temperature = "temperature_2m"
            case apparent = "apparent_temperature"
            case isDay = "is_day"
            case code = "weather_code"
        }
    }
    let current: Current
}

private enum WeatherError: LocalizedError {
    case invalidResponse
    var errorDescription: String? { "Open-Meteo returned an invalid response." }
}

struct WeatherWidgetView: View {
    @ObservedObject private var manager = WeatherManager.shared
    @AppStorage("weather.enabled") private var enabled = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Weather", systemImage: "cloud.sun")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if enabled {
                    Button { manager.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.ledgePlain)
                }
            }
            if let weather = manager.snapshot {
                Image(systemName: weather.symbol).font(.system(size: 42)).symbolRenderingMode(.multicolor)
                Text("\(Int(weather.temperature.rounded()))°")
                    .font(.system(size: 38, weight: .medium, design: .rounded))
                Text("\(weather.summary) · Feels like \(Int(weather.apparentTemperature.rounded()))°")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Text(weather.locationName).font(.system(size: 11, weight: .medium))
            } else if !enabled {
                Text("Weather is off and uses no location or network resources.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Enable Weather") { enabled = true; manager.start(); manager.requestAccess() }
                    .buttonStyle(.borderedProminent)
            } else if manager.authorization == .notDetermined {
                Text("Weather stays off until you choose to share an approximate location.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Enable Weather") { manager.requestAccess() }.buttonStyle(.borderedProminent)
            } else if manager.isLoading {
                ProgressView()
            } else {
                Text(manager.status).multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text(manager.status).font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(2)
        }
        .padding(12)
        .onAppear { if enabled { manager.start(); if manager.snapshot == nil { manager.refresh() } } }
    }
}
