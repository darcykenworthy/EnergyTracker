//
//  EnergyTrackerApp.swift
//  EnergyTracker
//
//  Created by D'Arcy Kenworthy on 12/30/25.
//

import SwiftUI
import AppKit
import Foundation
import Charts

@main
struct ElectricityApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        Settings { EmptyView() }  // Required but unused
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var updateTimer: Timer?
    var popover = NSPopover()
    let store = PriceStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.title = "⚡ --"
            button.action = #selector(handleClick)
        }
        
        updatePrice()
        updateForecast()

        popover.contentViewController = NSHostingController(rootView: PriceChartView(store: store,
            onRefresh: { [weak self] in
                self?.updatePrice()
                self?.updateForecast()
            },
            onQuit: {
                NSApplication.shared.terminate(nil)
            }
        ))
        popover.behavior = .transient

        // Schedule repeating updates - 5 minutes
        updateTimer=Timer.scheduledTimer(
            withTimeInterval: 300,  // seconds
            repeats: true
        ) { [weak self] _ in
            self?.updatePrice()
        }
        updateTimer=Timer.scheduledTimer(
            withTimeInterval: 43200,  // seconds
            repeats: true
        ) { [weak self] _ in
            self?.updateForecast()
        }

    }
    
    @objc func handleClick() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            if let button = statusItem.button {
                popover.contentViewController = NSHostingController(
                    rootView: PriceChartView(
                        store: store,
                        onRefresh: { [weak self] in
                            self?.updatePrice()
                            self?.updateForecast()
                        },
                        onQuit: {
                            NSApplication.shared.terminate(nil)
                        }
                    )
                )
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            }
        }
    }
    func updateForecast() {
        Task {
            do {
                let endDate = Date()
                let startDate = Calendar.current.date(byAdding: .day, value: -30, to: endDate)!
                let historicalData = try await fetchComEdData(startDate: startDate, endDate: endDate)
                let forecast = generateForecast(from: historicalData)
                await MainActor.run {
                    store.forecast = forecast
                }
            } catch {
                print("Forecast update failed: \(error)")
            }
        }
    }

    func updatePrice() {
        Task {
            do {
                let data = try await fetchComEdData()
                let now = Date()
                let avgPrice = try trailingHourAverage(from: data)
                await MainActor.run {
                    store.data = data
                    store.lastUpdate = now
                    statusItem.button?.title = String(format: "⚡ %.2f¢", avgPrice.price)
                }
            } catch {
                await MainActor.run {
                    statusItem.button?.title = "⚡ --"
                }
                print("Price fetch failed: \(error)")
            }
        }
    }
}

struct ElectricityPrice {
    let price: Double  // cents per kWh
    let timestamp: Date
}

enum PriceError: Error {
    case networkError(Error)
    case invalidResponse
    case parsingError
    case insufficientData
}

struct ComEdResponse: Codable {
    let millisUTC: String
    let price: String
}

func fetchComEdData(startDate: Date? = nil, endDate: Date? = nil) async throws -> [ComEdResponse] {
    var urlString = "https://hourlypricing.comed.com/api?type=5minutefeed"
    
    if let start = startDate, let end = endDate {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMddHHmm"
        formatter.timeZone = TimeZone(identifier: "America/Chicago")
        let startStr = formatter.string(from: start)
        let endStr = formatter.string(from: end)
        urlString += "&datestart=\(startStr)&dateend=\(endStr)"
    }
    
    let url = URL(string: urlString)!
    let (data, _) = try await URLSession.shared.data(from: url)
    return try JSONDecoder().decode([ComEdResponse].self, from: data)
}

// Calculate trailing hourly average
func trailingHourAverage(from responses: [ComEdResponse]) throws -> ElectricityPrice {
    guard responses.count >= 12 else {
        throw PriceError.insufficientData
    }
    
    let hourlyPrices = responses.prefix(12).compactMap { Double($0.price) }
    guard hourlyPrices.count == 12,
          let latest = responses.first,
          let milliseconds = Int64(latest.millisUTC) else {
        throw PriceError.parsingError
    }
    
    let avgPrice = hourlyPrices.reduce(0, +) / Double(hourlyPrices.count)
    let timestamp = Date(timeIntervalSince1970: Double(milliseconds) / 1000.0)
    
    return ElectricityPrice(price: avgPrice, timestamp: timestamp)
}


// Chart view
struct HourlyForecast {
    let hour: Int  // 0-23
    let price: Double
}

final class PriceStore: ObservableObject {
    @Published var data: [ComEdResponse] = []
    @Published var forecast: [HourlyForecast] = []
    @Published var lastUpdate: Date?
}

func generateForecast(from historicalData: [ComEdResponse]) -> [HourlyForecast] {
    var hourlyPrices: [Int: [Double]] = [:]
    
    // Group prices by hour of day
    for response in historicalData {
        guard let millis = Int64(response.millisUTC),
              let price = Double(response.price) else { continue }
        
        let timestamp = Date(timeIntervalSince1970: Double(millis) / 1000.0)
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        let hour = calendar.component(.hour, from: timestamp)
        
        hourlyPrices[hour, default: []].append(price)
    }
    
    // Average each hour
    return (0...23).map { hour in
        let prices = hourlyPrices[hour] ?? []
        let avgPrice = prices.isEmpty ? 0 : prices.reduce(0, +) / Double(prices.count)
        return HourlyForecast(hour: hour, price: avgPrice)
    }
}

// Chart view with forecast
struct PriceChartView: View {
    @ObservedObject var store: PriceStore
    let onRefresh: () -> Void
    let onQuit: () -> Void
    
    private var midnightToday: Date {
        Calendar.current.startOfDay(for: Date())
    }
    
    private var midnightTomorrow: Date {
        Calendar.current.date(byAdding: .day, value: 1, to: midnightToday)!
    }
    
    private var chartData: [(Date, Double)] {
        store.data.compactMap { response in
            guard let millis = Int64(response.millisUTC),
                  let price = Double(response.price) else { return nil }
            let timestamp = Date(timeIntervalSince1970: Double(millis) / 1000.0)
            
            guard timestamp >= midnightToday && timestamp < midnightTomorrow else {
                return nil
            }
            
            return (timestamp, price)
        }.reversed()
    }
    
    private var forecastData: [(Date, Double)] {
        store.forecast.map { hourlyForecast in
            let timestamp = Calendar.current.date(
                bySettingHour: hourlyForecast.hour,
                minute: 30,  // Mid-hour point
                second: 0,
                of: midnightToday
            )!
            return (timestamp, hourlyForecast.price)
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Today's Electricity Prices")
                    .font(.headline)
                
                Spacer()
                
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("Refresh data")
                
                Button(action: onQuit) {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .help("Quit app")
            }
            .padding(.horizontal)
            
            Chart {
                ForEach(chartData, id: \.0) { timestamp, price in
                    LineMark(
                        x: .value("Time", timestamp),
                        y: .value("Price", price),
                        series: .value("Type", "Actual")
                    )
                    .foregroundStyle(.blue)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                }
                
                ForEach(forecastData, id: \.0) { timestamp, price in
                    LineMark(
                        x: .value("Time", timestamp),
                        y: .value("Price", price),
                        series: .value("Type", "Forecast")
                    )
                    .foregroundStyle(.gray)
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                }
            }
            .chartXScale(domain: midnightToday...midnightTomorrow)
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour())
                }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let price = value.as(Double.self) {
                            Text("\(price, specifier: "%.1f")¢")
                        }
                    }
                }
            }
            .frame(width: 400, height: 200)
            .padding()

            if let lastUpdate = store.lastUpdate {
                Text("Last updated: \(lastUpdate.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            }
            
            HStack(spacing: 16) {
                Label("Actual", systemImage: "circle.fill")
                    .foregroundStyle(.blue)
                Label("Trailing Monthly Average", systemImage: "circle.fill")
                    .foregroundStyle(.gray)
            }
            .font(.caption)
            .padding(.horizontal)
        }
        .frame(width: 440, height: 310)
    }
}
