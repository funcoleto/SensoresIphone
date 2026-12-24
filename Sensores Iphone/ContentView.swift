//
//  ContentView.swift
//  Sensores Iphone
//
//  Muestra los últimos valores de los sensores expuestos por SensorService.
//

import SwiftUI
import SensoresCore

struct MainContainerView: View {
    @StateObject private var sensorService = SensorService()
    @State private var isTrackpadMode = false

    var body: some View {
        NavigationStack {
            Group {
                if isTrackpadMode {
                    TrackpadView { command in
                        Task {
                            try? await sensorService.wifiConnection.send(.mouse(command))
                        }
                    }
                } else {
                    SensorDashboardView(sensorService: sensorService)
                }
            }
            .navigationTitle(isTrackpadMode ? "Trackpad Mac" : "Sensores iPhone")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(connectionColor)
                            .frame(width: 8, height: 8)
                        Text(sensorService.connectionStateString)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isTrackpadMode.toggle()
                    } label: {
                        Label(isTrackpadMode ? "Sensores" : "Trackpad", systemImage: isTrackpadMode ? "gauge" : "hand.point.up.left")
                    }
                }
            }
        }
    }

    private var connectionColor: Color {
        switch sensorService.connectionStateString {
        case "Conectado al Mac":
            return .green
        case "Esperando Mac...":
            return .orange
        case "Desconectado":
            return .gray
        default:
            return .red
        }
    }
}

struct SensorDashboardView: View {
    @ObservedObject var sensorService: SensorService

    private let sensorIds = [
        "accelerometer", "gyroscope", "magnetometer", "userAcceleration", "gravity", "motion", "barometer", "pedometer", "thermalState", "location"
    ]

    var body: some View {
        List(sensorIds, id: \.self) { id in
            HStack {
                Text(id.capitalized)
                    .font(.headline)
                Spacer()
                if let value = sensorService.latestSamples[id] {
                    Text(describe(value))
                        .font(.subheadline.monospaced())
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else {
                    Text("sin datos")
                        .font(.subheadline.monospaced())
                        .foregroundColor(.gray)
                }
            }
        }
        .onAppear {
            sensorService.start()
        }
        .onDisappear {
            sensorService.stop()
        }
    }

    func describe(_ value: SensorValue) -> String {
        switch value {
        case .acceleration(let x, let y, let z),
             .rotation(let x, let y, let z),
             .magneticField(let x, let y, let z),
             .userAcceleration(let x, let y, let z),
             .gravity(let x, let y, let z):
            return String(format: "x=%.2f y=%.2f z=%.2f", x, y, z)
        case .attitude(let pitch, let roll, let yaw):
            return String(format: "p=%.2f r=%.2f y=%.2f", pitch, roll, yaw)
        case .barometer(let pressure, let altitude):
            return String(format: "%.1fhPa, %.1fm", pressure, altitude)
        case .pedometer(let steps, let activity):
            return "\(steps) pasos (\(activity))"
        case .thermalState(let level):
            return level
        case .depth(let depth):
            return "\(depth.count) píxeles"
        case .proximity(let isNear):
            return isNear ? "Cerca" : "Lejos"
        case .light(let intensity):
            return String(format: "%.1flx", intensity)
        case .blendShapes(let coefficients):
            return "\(coefficients.count) shapes"
        case .location(let coordinate, let altitude):
            return String(format: "lat=%.4f alt=%.1f", coordinate, altitude)
        case .nfc(let event):
            return event
        case .audio(let frame):
            return "\(frame.count) samples"
        }
    }
}

#Preview {
    MainContainerView()
}
SWIFT
