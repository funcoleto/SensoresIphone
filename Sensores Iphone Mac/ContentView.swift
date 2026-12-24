import SwiftUI
import Charts
import SensoresCore

struct ChartDataPoint: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let value: Double
    let axis: String
}

struct ContentView: View {
    @State private var connectionState: ConnectionState = .disconnected
    @State private var ipAddress: String = "127.0.0.1" // Localhost por defecto
    @State private var connection: WifiConnection? = nil
    
    // Historial para las gráficas
    @State private var accelerometerPoints: [ChartDataPoint] = []
    @State private var gyroscopePoints: [ChartDataPoint] = []
    @State private var currentSteps: Int = 0
    @State private var currentActivity: String = "N/A"
    
    private let mouseInjector = MouseInjector()
    private let maxPoints = 50 // Límite de puntos para las gráficas de tiempo real

    var body: some View {
        HStack(spacing: 0) {
            // Sidebar Izquierdo: Conectividad y Estado
            VStack(alignment: .leading, spacing: 16) {
                Text("Sensores Mac")
                    .font(.title.bold())

                VStack(alignment: .leading, spacing: 6) {
                    Text("Dirección IP del iPhone")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("IP del iPhone", text: $ipAddress)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 160)
                }

                HStack {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 10, height: 10)
                    Text(statusText)
                        .font(.callout)
                }

                Button(action: toggleConnection) {
                    Text(connection == nil ? "Conectar" : "Desconectar")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                
                Divider()
                
                VStack(alignment: .leading, spacing: 8) {
                    Text("Podómetro:")
                        .font(.headline)
                    Text("Pasos: \(currentSteps)")
                    Text("Actividad: \(currentActivity)")
                }
                .padding()
                .background(Color(.windowBackgroundColor))
                .cornerRadius(8)

                Spacer()
            }
            .padding(20)
            .frame(width: 220)
            .background(Color(.controlBackgroundColor))

            // Área Principal: Gráficas de Sensores en Tiempo Real
            ScrollView {
                VStack(spacing: 24) {
                    // Gráfica de Acelerómetro
                    GroupBox("Acelerómetro (x, y, z)") {
                        if accelerometerPoints.isEmpty {
                            VStack {
                                Spacer()
                                Text("Esperando datos del acelerómetro...")
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .frame(height: 180)
                        } else {
                            Chart(accelerometerPoints) { point in
                                LineMark(
                                    x: .value("Tiempo", point.timestamp),
                                    y: .value("Aceleración", point.value)
                                )
                                .foregroundStyle(by: .value("Eje", point.axis))
                            }
                            .frame(height: 180)
                            .chartYScale(domain: -3...3)
                        }
                    }

                    // Gráfica de Giroscopio
                    GroupBox("Giroscopio (Rotación)") {
                        if gyroscopePoints.isEmpty {
                            VStack {
                                Spacer()
                                Text("Esperando datos del giroscopio...")
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .frame(height: 180)
                        } else {
                            Chart(gyroscopePoints) { point in
                                LineMark(
                                    x: .value("Tiempo", point.timestamp),
                                    y: .value("Rotación", point.value)
                                )
                                .foregroundStyle(by: .value("Eje", point.axis))
                            }
                            .frame(height: 180)
                        }
                    }
                }
                .padding(24)
            }
        }
        .frame(minWidth: 720, minHeight: 480)
    }

    private func toggleConnection() {
        if let conn = connection {
            conn.disconnect()
            connection = nil
            connectionState = .disconnected
        } else {
            let conn = WifiConnection(host: ipAddress, port: 8080)
            self.connection = conn
            
            conn.onStateChange = { state in
                DispatchQueue.main.async {
                    self.connectionState = state
                }
            }
            
            conn.onSensorSampleReceived = { sample in
                DispatchQueue.main.async {
                    self.handleSensorSample(sample)
                }
            }
            
            conn.onCommandReceived = { command in
                if case .mouse(let mouseCommand) = command {
                    mouseInjector.inject(mouseCommand)
                }
            }
            
            Task {
                do {
                    try await conn.connect()
                } catch {
                    DispatchQueue.main.async {
                        self.connectionState = .error(error.localizedDescription)
                    }
                }
            }
        }
    }

    private func handleSensorSample(_ sample: SensorSample) {
        let now = sample.timestamp
        
        switch sample.value {
        case .acceleration(let x, let y, let z):
            accelerometerPoints.append(ChartDataPoint(timestamp: now, value: x, axis: "X"))
            accelerometerPoints.append(ChartDataPoint(timestamp: now, value: y, axis: "Y"))
            accelerometerPoints.append(ChartDataPoint(timestamp: now, value: z, axis: "Z"))
            
            if accelerometerPoints.count > maxPoints * 3 {
                accelerometerPoints.removeFirst(3)
            }
            
        case .rotation(let x, let y, let z):
            gyroscopePoints.append(ChartDataPoint(timestamp: now, value: x, axis: "X"))
            gyroscopePoints.append(ChartDataPoint(timestamp: now, value: y, axis: "Y"))
            gyroscopePoints.append(ChartDataPoint(timestamp: now, value: z, axis: "Z"))
            
            if gyroscopePoints.count > maxPoints * 3 {
                gyroscopePoints.removeFirst(3)
            }
            
        case .pedometer(let steps, let activity):
            self.currentSteps = steps
            self.currentActivity = activity
            
        default:
            break
        }
    }

    private var statusText: String {
        switch connectionState {
        case .disconnected: return "Desconectado"
        case .connecting: return "Conectando..."
        case .connected: return "Conectado"
        case .error(let message): return "Error: \(message)"
        }
    }

    private var statusColor: Color {
        switch connectionState {
        case .disconnected: return .gray
        case .connecting: return .orange
        case .connected: return .green
        case .error: return .red
        }
    }
}

#Preview {
    ContentView()
}
