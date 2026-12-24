import Foundation
import CoreMotion
import CoreLocation
import Combine
import SensoresCore

final class SensorService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var latestSamples: [String: SensorValue] = [:]
    @Published var connectionStateString: String = "Desconectado"
    
    public let wifiConnection = WifiConnection(port: 8080)

    private let motionManager = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let activityManager = CMMotionActivityManager()
    private let pedometer = CMPedometer()
    private let locationManager = CLLocationManager()
    private var audioService: AudioCaptureService?
    
    private var started = false
    private var thermalTimer: Timer?
    private var currentActivity: String = "unknown"
    private var currentSteps: Int = 0

    override init() {
        super.init()
        locationManager.delegate = self
        setupConnection()
        
        self.audioService = AudioCaptureService { [weak self] samples in
            self?.updateSample(id: "audio", value: .audio(samples))
        }
    }

    private func setupConnection() {
        wifiConnection.onStateChange = { [weak self] state in
            DispatchQueue.main.async {
                switch state {
                case .disconnected:
                    self?.connectionStateString = "Desconectado"
                case .connecting:
                    self?.connectionStateString = "Esperando Mac..."
                case .connected:
                    self?.connectionStateString = "Conectado al Mac"
                case .error(let msg):
                    self?.connectionStateString = "Error: \(msg)"
                }
            }
        }
        
        wifiConnection.onCommandReceived = { [weak self] command in
            print("iPhone recibió comando del Mac: \(command)")
        }
        
        try? Task {
            try await wifiConnection.connect()
        }
    }

    func start() {
        guard !started else { return }
        started = true

        // 1. Acelerómetro
        if motionManager.isAccelerometerAvailable {
            motionManager.accelerometerUpdateInterval = 1.0 / 30.0
            motionManager.startAccelerometerUpdates(to: .main) { [weak self] (data, _) in
                guard let self = self, let data = data else { return }
                let value = SensorValue.acceleration(
                    x: data.acceleration.x,
                    y: data.acceleration.y,
                    z: data.acceleration.z
                )
                self.updateSample(id: "accelerometer", value: value)
            }
        }

        // 2. Giroscopio
        if motionManager.isGyroAvailable {
            motionManager.gyroUpdateInterval = 1.0 / 30.0
            motionManager.startGyroUpdates(to: .main) { [weak self] (data, _) in
                guard let self = self, let data = data else { return }
                let value = SensorValue.rotation(
                    x: data.rotationRate.x,
                    y: data.rotationRate.y,
                    z: data.rotationRate.z
                )
                self.updateSample(id: "gyroscope", value: value)
            }
        }

        // 3. Magnetómetro
        if motionManager.isMagnetometerAvailable {
            motionManager.magnetometerUpdateInterval = 1.0 / 30.0
            motionManager.startMagnetometerUpdates(to: .main) { [weak self] (data, _) in
                guard let self = self, let data = data else { return }
                let value = SensorValue.magneticField(
                    x: data.magneticField.x,
                    y: data.magneticField.y,
                    z: data.magneticField.z
                )
                self.updateSample(id: "magnetometer", value: value)
            }
        }

        // 4. Device Motion
        if motionManager.isDeviceMotionAvailable {
            motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
            motionManager.startDeviceMotionUpdates(to: .main) { [weak self] (motion, _) in
                guard let self = self, let motion = motion else { return }
                
                let att = SensorValue.attitude(
                    pitch: motion.attitude.pitch,
                    roll: motion.attitude.roll,
                    yaw: motion.attitude.yaw
                )
                self.updateSample(id: "motion", value: att)
                
                let userAcc = SensorValue.userAcceleration(
                    x: motion.userAcceleration.x,
                    y: motion.userAcceleration.y,
                    z: motion.userAcceleration.z
                )
                self.updateSample(id: "userAcceleration", value: userAcc)
                
                let grav = SensorValue.gravity(
                    x: motion.gravity.x,
                    y: motion.gravity.y,
                    z: motion.gravity.z
                )
                self.updateSample(id: "gravity", value: grav)
            }
        }

        // 5. Barómetro
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] (data, _) in
                guard let self = self, let data = data else { return }
                let value = SensorValue.barometer(
                    pressure: data.pressure.doubleValue,
                    altitude: data.relativeAltitude.doubleValue
                )
                self.updateSample(id: "barometer", value: value)
            }
        }

        // 6. Podómetro y actividad
        if CMMotionActivityManager.isActivityAvailable() {
            activityManager.startActivityUpdates(to: .main) { [weak self] activity in
                guard let self = self, let activity = activity else { return }
                if activity.running {
                    self.currentActivity = "running"
                } else if activity.walking {
                    self.currentActivity = "walking"
                } else if activity.cycling {
                    self.currentActivity = "cycling"
                } else if activity.automotive {
                    self.currentActivity = "automotive"
                } else if activity.stationary {
                    self.currentActivity = "stationary"
                } else {
                    self.currentActivity = "unknown"
                }
                let value = SensorValue.pedometer(
                    steps: self.currentSteps,
                    activity: self.currentActivity
                )
                self.updateSample(id: "pedometer", value: value)
            }
        }

        if CMPedometer.isStepCountingAvailable() {
            pedometer.startUpdates(from: Date()) { [weak self] (data, _) in
                guard let self = self, let data = data else { return }
                DispatchQueue.main.async {
                    self.currentSteps = data.numberOfSteps.intValue
                    let value = SensorValue.pedometer(
                        steps: self.currentSteps,
                        activity: self.currentActivity
                    )
                    self.updateSample(id: "pedometer", value: value)
                }
            }
        }

        // 7. Estado térmico
        updateThermalState()
        thermalTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.updateThermalState()
        }

        // 8. GPS (CoreLocation)
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
        
        // 9. Audio Capture
        audioService?.start()
    }

    func stop() {
        started = false
        motionManager.stopAccelerometerUpdates()
        motionManager.stopGyroUpdates()
        motionManager.stopMagnetometerUpdates()
        motionManager.stopDeviceMotionUpdates()
        altimeter.stopRelativeAltitudeUpdates()
        activityManager.stopActivityUpdates()
        pedometer.stopUpdates()
        locationManager.stopUpdatingLocation()
        audioService?.stop()
        thermalTimer?.invalidate()
        thermalTimer = nil
    }

    private func updateSample(id: String, value: SensorValue) {
        latestSamples[id] = value
        
        let sample = SensorSample(sensorId: id, value: value)
        Task {
            try? await wifiConnection.sendSample(sample)
        }
    }

    private func updateThermalState() {
        let level: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: level = "nominal"
        case .fair: level = "fair"
        case .serious: level = "serious"
        case .critical: level = "critical"
        @unknown default: level = "unknown"
        }
        updateSample(id: "thermalState", value: .thermalState(level: level))
    }

    // MARK: - CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        updateSample(id: "location", value: .location(
            coordinate: last.coordinate.latitude,
            altitude: last.altitude
        ))
    }
}
