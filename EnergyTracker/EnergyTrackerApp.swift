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
import os

private let logger = Logger(subsystem: "com.darcykenworthy.energytracker", category: "main")
// Signal handler function (must be C-compatible)
func signalHandler(signal: Int32) {
    let signalName: String
    switch signal {
    case SIGTERM: signalName = "SIGTERM"
    case SIGINT: signalName = "SIGINT"
    case SIGHUP: signalName = "SIGHUP"
    case SIGQUIT: signalName = "SIGQUIT"
    case SIGABRT: signalName = "SIGABRT"
    case SIGKILL: signalName = "SIGKILL"
    default: signalName = "SIGNAL(\(signal))"
    }
    
    // Write to file since logger may not work in signal handler
    let message = "⚠️ CAUGHT \(signalName) at \(Date())\n"
    if let data = message.data(using: .utf8) {
        let logPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("EnergyTracker_crash.log")
        if let handle = try? FileHandle(forWritingTo: logPath) {
            handle.seekToEndOfFile()
            handle.write(data)
            handle.closeFile()
        } else {
            FileManager.default.createFile(atPath: logPath.path, contents: data)
        }
    }
    
    // Also try the system logger
    logger.critical("⚠️ Process received \(signalName, privacy: .public)")
}

func setupSignalHandlers() {
    signal(SIGTERM, signalHandler)
    signal(SIGINT, signalHandler)
    signal(SIGHUP, signalHandler)
    signal(SIGQUIT, signalHandler)
    signal(SIGABRT, signalHandler)
    // Note: SIGKILL cannot be caught, but we try anyway
    
    logger.info("🛡️ Signal handlers installed")
}
@main
struct ElectricityApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    init() {
        // Ensure app is treated as accessory/agent (no dock icon, stays running)
        NSApplication.shared.setActivationPolicy(.accessory)
    }
    
    var body: some Scene {
        Settings { EmptyView() }  // Required but unused
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var priceUpdateTimer: Timer?
    var forecastUpdateTimer: Timer?
    var heartbeatTimer: Timer?
    var popover = NSPopover()
    let store = PriceStore()
    var activityToken: NSObjectProtocol?  // Prevents App Nap

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.info("🚀 applicationDidFinishLaunching started")
        
        // Install signal handlers to catch termination
        setupSignalHandlers()
        
        // Log process info for diagnostics
        let pid = ProcessInfo.processInfo.processIdentifier
        logger.info("📋 Process ID: \(pid)")
        logger.info("📋 OS Version: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        logger.info("✅ Status item created")
        
        if let button = statusItem?.button {
            button.title = "⚡ --"
            button.action = #selector(handleClick)
            logger.info("✅ Status button configured")
        } else {
            logger.error("❌ Failed to get status item button")
        }
        
        logger.info("📡 Starting initial data fetch...")
        updatePrice()
        updateForecast()

        popover.contentViewController = NSHostingController(rootView: PriceChartView(store: store,
            onRefresh: { [weak self] in
                logger.info("🔄 Manual refresh triggered")
                self?.updatePrice()
                self?.updateForecast()
            },
            onQuit: {
                logger.info("👋 Quit button pressed, terminating app")
                NSApplication.shared.terminate(nil)
            }
        ))
        popover.behavior = .transient
        logger.info("✅ Popover configured")
        
        // Disable App Nap - critical for menu bar apps on newer macOS
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "Menu bar app needs to stay active for price updates"
        )
        logger.info("🛡️ App Nap disabled, sudden termination disabled")
        
        // Explicitly disable automatic/sudden termination (belt and suspenders)
        ProcessInfo.processInfo.disableSuddenTermination()
        ProcessInfo.processInfo.disableAutomaticTermination("Menu bar app must persist")
        logger.info("🛡️ Explicit termination guards enabled")

        // Schedule repeating updates - 5 minutes
        logger.info("⏰ Setting up price update timer (300s interval)")
        priceUpdateTimer = Timer.scheduledTimer(
            withTimeInterval: 300,  // seconds
            repeats: true
        ) { [weak self] _ in
            logger.info("⏰ Price timer fired")
            self?.updatePrice()
        }
        RunLoop.main.add(priceUpdateTimer!, forMode: .common)
        
        logger.info("⏰ Setting up forecast update timer (43200s interval)")
        forecastUpdateTimer = Timer.scheduledTimer(
            withTimeInterval: 43200,  // seconds
            repeats: true
        ) { [weak self] _ in
            logger.info("⏰ Forecast timer fired")
            self?.updateForecast()
        }
        RunLoop.main.add(forecastUpdateTimer!, forMode: .common)
        
        // Heartbeat timer for diagnostics - logs every 60 seconds
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            logger.info("💓 Heartbeat - app still alive at \(Date())")
        }
        RunLoop.main.add(heartbeatTimer!, forMode: .common)
        
        logger.info("🚀 applicationDidFinishLaunching completed")
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
        }
        logger.warning("⚠️ applicationWillTerminate called - app is shutting down!")
    }
    
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        logger.warning("⚠️ applicationShouldTerminate called")
        return .terminateNow
    }
    
    @objc func handleClick() {
        logger.info("🖱️ handleClick called, popover.isShown=\(self.popover.isShown)")
        if popover.isShown {
            logger.info("🖱️ Closing popover")
            popover.performClose(nil)
        } else {
            if let button = statusItem.button {
                logger.info("🖱️ Opening popover")
                popover.contentViewController = NSHostingController(
                    rootView: PriceChartView(
                        store: store,
                        onRefresh: { [weak self] in
                            logger.info("🔄 Manual refresh triggered from popover")
                            self?.updatePrice()
                            self?.updateForecast()
                        },
                        onQuit: {
                            logger.info("👋 Quit button pressed, terminating app")
                            NSApplication.shared.terminate(nil)
                        }
                    )
                )
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                logger.info("🖱️ Popover shown")
            } else {
                logger.error("❌ handleClick: statusItem.button is nil")
            }
        }
    }
    func updateForecast() {
        logger.info("📊 updateForecast started")
        Task {
            do {
                let endDate = Date()
                let startDate = Calendar.current.date(byAdding: .day, value: -30, to: endDate)!
                logger.info("📊 Fetching historical data from \(startDate) to \(endDate)")
                let historicalData = try await fetchComEdData(startDate: startDate, endDate: endDate)
                logger.info("📊 Received \(historicalData.count) historical data points")
                let forecast = generateForecast(from: historicalData)
                logger.info("📊 Generated forecast with \(forecast.count) hours")
                await MainActor.run {
                    logger.info("📊 Updating store.forecast on MainActor")
                    store.forecast = forecast
                }
                logger.info("📊 updateForecast completed successfully")
            } catch {
                logger.error("❌ Forecast update failed: \(error.localizedDescription)")
            }
        }
    }

    func updatePrice() {
        logger.info("💰 updatePrice started")
        Task {
            do {
                logger.info("💰 Fetching current price data...")
                let data = try await fetchComEdData()
                logger.info("💰 Received \(data.count) price data points")
                let now = Date()
                logger.info("💰 Calculating trailing hour average...")
                let avgPrice = try trailingHourAverage(from: data)
                logger.info("💰 Average price: \(avgPrice.price)¢")
                await MainActor.run {
                    logger.info("💰 Updating store and status bar on MainActor")
                    store.data = data
                    store.lastUpdate = now
                    statusItem.button?.title = String(format: "⚡ %.2f¢", avgPrice.price)
                    logger.info("💰 Status bar updated to: ⚡ \(String(format: "%.2f", avgPrice.price))¢")
                }
                logger.info("💰 updatePrice completed successfully")
            } catch {
                logger.error("❌ Price fetch failed: \(error.localizedDescription)")
                await MainActor.run {
                    statusItem.button?.title = "⚡ --"
                    logger.warning("💰 Status bar reset to default due to error")
                }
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
    
    logger.info("🌐 fetchComEdData: URL = \(urlString)")
    
    let url = URL(string: urlString)!
    logger.info("🌐 fetchComEdData: Starting network request...")
    let (data, response) = try await URLSession.shared.data(from: url)
    
    if let httpResponse = response as? HTTPURLResponse {
        logger.info("🌐 fetchComEdData: HTTP status = \(httpResponse.statusCode)")
    }
    logger.info("🌐 fetchComEdData: Received \(data.count) bytes")
    
    let decoded = try JSONDecoder().decode([ComEdResponse].self, from: data)
    logger.info("🌐 fetchComEdData: Decoded \(decoded.count) responses")
    return decoded
}

// Calculate trailing hourly average
func trailingHourAverage(from responses: [ComEdResponse]) throws -> ElectricityPrice {
    logger.info("🧮 trailingHourAverage: Processing \(responses.count) responses")
    guard responses.count >= 12 else {
        logger.error("❌ trailingHourAverage: Insufficient data (need 12, got \(responses.count))")
        throw PriceError.insufficientData
    }
    
    let hourlyPrices = responses.prefix(12).compactMap { Double($0.price) }
    logger.info("🧮 trailingHourAverage: Extracted \(hourlyPrices.count) prices from first 12 responses")
    
    guard hourlyPrices.count == 12,
          let latest = responses.first,
          let milliseconds = Int64(latest.millisUTC) else {
        logger.error("❌ trailingHourAverage: Parsing error")
        throw PriceError.parsingError
    }
    
    let avgPrice = hourlyPrices.reduce(0, +) / Double(hourlyPrices.count)
    let timestamp = Date(timeIntervalSince1970: Double(milliseconds) / 1000.0)
    
    logger.info("🧮 trailingHourAverage: Calculated average = \(avgPrice)¢ at \(timestamp)")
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
    logger.info("📈 generateForecast: Processing \(historicalData.count) historical data points")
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
    
    logger.info("📈 generateForecast: Grouped prices into \(hourlyPrices.count) hours")
    
    // Average each hour
    let result = (0...23).map { hour in
        let prices = hourlyPrices[hour] ?? []
        let avgPrice = prices.isEmpty ? 0 : prices.reduce(0, +) / Double(prices.count)
        return HourlyForecast(hour: hour, price: avgPrice)
    }
    
    logger.info("📈 generateForecast: Generated \(result.count) hourly forecasts")
    return result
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
