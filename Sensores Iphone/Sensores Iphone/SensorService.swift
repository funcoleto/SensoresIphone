import Foundation
import CoreMotion
import CoreLocation
import Combine
import SensoresCore

final class SensorService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var latestSamples: [String: SensorValue] = [:]

    private let motionManager = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let activityManager = CMMotionActivityManager()
    private let pedometer = CMPedometer()
    private let locationManager = CLLocationManager()
    private var started = false
    private var thermalTimer: Timer?
    private var currentActivity: String = "unknown"
    private var currentSteps: Int = 0

    override init() {
        super.init()
        locationManager.delegate = self
    }

    func start() {
        guard !started else { return }
        started = true

        // 1. Acelerómetro
        if motionManager.isAccelerometerAvailable {
            motionManager.accelerometerUpdateInterval = 1.0 / 60.0
            motionManager.startAccelerometerUpdates(to: .main) { [weak self] (data, _) in
                if let data = data {
                    self?.latestSamples["accelerometer"] = .acceleration(
                        x: data.acceleration.x,
                        y: data.acceleration.y,
                        z: data.acceleration.z
                    )
                }
            }
        }

        // 2. Giroscopio
        if motionManager.isGyroAvailable {
            motionManager.gyroUpdateInterval = 1.0 / 60.0
            motionManager.startGyroUpdates(to: .main) { [weak self] (data, _) in
                if let data = data {
                    self?.latestSamples["gyroscope"] = .rotation(
                        x: data.rotationRate.x,
                        y: data.rotationRate.y,
                        z: data.rotationRate.z
                    )
                }
            }
        }

        // 3. Magnetómetro
        if motionManager.isMagnetometerAvailable {
            motionManager.magnetometerUpdateInterval = 1.0 / 60.0
            motionManager.startMagnetometerUpdates(to: .main) { [weak self] (data, _) in
                if let data = data {
                    self?.latestSamples["magnetometer"] = .magneticField(
                        x: data.magneticField.x,
                        y: data.magneticField.y,
                        z: data.magneticField.z
                    )
                }
            }
        }

        // 4. Device Motion (actitud, aceleración de usuario, gravedad)
        if motionManager.isDeviceMotionAvailable {
            motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
            motionManager.startDeviceMotionUpdates(to: .main) { [weak self] (motion, _) in
                if let motion = motion {
                    self?.latestSamples["motion"] = .attitude(
                        pitch: motion.attitude.pitch,
                        roll: motion.attitude.roll,
                        yaw: motion.attitude.yaw
                    )
                    self?.latestSamples["userAcceleration"] = .userAcceleration(
                        x: motion.userAcceleration.x,
                        y: motion.userAcceleration.y,
                        z: motion.userAcceleration.z
                    )
                    self?.latestSamples["gravity"] = .gravity(
                        x: motion.gravity.x,
                        y: motion.gravity.y,
                        z: motion.gravity.z
                    )
                }
            }
        }

        // 5. Barómetro
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] (data, _) in
                if let data = data {
                    self?.latestSamples["barometer"] = .barometer(
                        pressure: data.pressure.doubleValue,
                        altitude: data.relativeAltitude.doubleValue
                    )
                }
            }
        }

        // 6. Podómetro y actividad
        if CMMotionActivityManager.isActivityAvailable() {
            activityManager.startActivityUpdates(to: .main) { [weak self] activity in
                guard let self, let activity else { return }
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
                self.latestSamples["pedometer"] = .pedometer(
                    steps: self.currentSteps,
                    activity: self.currentActivity
                )
            }
        }

        if CMPedometer.isStepCountingAvailable() {
            pedometer.startUpdates(from: Date()) { [weak self] (data, _) in
                guard let self, let data else { return }
                DispatchQueue.main.async {
                    self.currentSteps = data.numberOfSteps.intValue
                    self.latestSamples["pedometer"] = .pedometer(
                        steps: self.currentSteps,
                        activity: self.currentActivity
                    )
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
        thermalTimer?.invalidate()
        thermalTimer = nil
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
        latestSamples["thermalState"] = .thermalState(level: level)
    }

    // MARK: - CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        latestSamples["location"] = .location(
            coordinate: last.coordinate.latitude,
            altitude: last.altitude
        )
    }
}
