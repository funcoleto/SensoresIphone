# Guía de implementación — app "Sensores Iphone" (iOS) ↔ app "Sensores Iphone Mac" (macOS)

Esta guía describe cómo implementar la app completa: la app iOS actúa como **periférico** del Mac (altavoz, micrófono, cámara del iPhone sirven para el Mac) y, además, tiene un **modo trackpad** (el iPhone se controla con toques y controla el ratón del Mac). La comunicación entre ambos la hace por **USB (MFi, fase 2)**, **Bluetooth (BLE)** o **WiFi**.

## 0. Decisiones del producto (resumen)

- El iPhone actúa como el microfono, altavoz y cámara del Mac.
  - Altavoz: el Mac envía audio que se reproduce en el altavoz del iPhone.
  - Micrófono: el audio captado por el micrófono del iPhone se entrega al Mac.
  - Cámara: la Mac muestra el video de la cámara del iPhone.
- Trackpad: modo **manual** en la app iOS. El iPhone captura toques y envía comandos de mouse al Mac; el Mac genera los eventos. Gestos: tap = click, arrastre con un dedo = movimiento del puntero, scroll con dos dedos, pinch, rotate. **Force touch no se implementa** (el iPhone no tiene Force Touch hardware).
- Transportes: USB (MFi), Bluetooth (BLE), WiFi.
- Código común en un **paquete Swift local** (`SensoresCore`) referenciado por ambos targets.
- Visualización en el Mac: gráficas (Swift Charts) + panel de estado/controles.

## 1. Estructura del proyecto

El proyecto Xcode ya existe en `/Users/brus/Documents/git/SensoresIphone` con dos targets:

- **"Sensores Iphone"** (iOS, deployment target 18.2). Fuentes en `Sensores Iphone/`.
- **"Sensores Iphone Mac"** (macOS, deployment target 13.5). Fuentes en `Sensores Iphone Mac/`.

Pasos:
1. Crear el paquete local `SensoresCore` (SPM) con `Package.swift`, ubicado fuera de los folders de targets (p. ej., en la raíz del repo o en una carpeta `SensoresCore/`).
2. Referenciar el paquete desde **ambos** targets (Xcode → paquetes del proyecto).
3. Los archivos Swift de cada target se añaden a sus carpetas (el proyecto usa `PBXFileSystemSynchronizedRootGroup`, así que basta con crear los .swift dentro de las carpetas de cada target).

## 2. Común: paquete `SensoresCore`

### 2.1 Modelos

```swift
struct DeviceInfo: Codable {
    let name: String
    let model: String
    let availableSensors: [String]
    let availablePeripherals: [String] // "speaker", "microphone", "camera"
}

enum ConnectionState {
    case disconnected
    case connecting
    case connected
    case error(String)
}

struct SensorSample: Codable {
    let sensorId: String
    let timestamp: Date
    let value: SensorValue
}

enum SensorValue { /* acelerómetro, giroscopio, brújula, actitud, presión, pasos, ... */ }

enum MouseButton { case left, right, middle }

enum MouseCommand {
    case move(x: Double, y: Double)
    case down(button: MouseButton)
    case up(button: MouseButton)
    case scroll(deltaX: Double, deltaY: Double)
    // gestos de trackpad (pinch, rotate) se envían como eventos adicionales
}
```

### 2.2 Protocolo `DeviceConnection`

```swift
protocol DeviceConnection {
    func connect() async throws
    func disconnect()
    func subscribe(sensorIds: [String]) async
    func unsubscribe(sensorIds: [String])
    func send(_ command: DeviceCommand)
}

enum DeviceCommand {
    case startSensor(String)      // p. ej. "accelerometer"
    case stopSensor(String)
    case playAudio(url: String)
    case stopAudio
    case requestMicAudio
    case requestCameraFrame
}
```

### 2.3 Transportes

- **`BleTransport`**: el iPhone es periférico (`CBPeripheralManager`), publica servicios/characteristics GATT:
  - Servicio "sensors": una characteristic por sensor (acelerómetro, giroscopio, etc.).
  - Servicio "peripherals": para audio (altavoz/micrófono) y video (cámara).
  - Servicio "mouse": para `MouseCommand` (trackpad).
  - El Mac se conecta con `CBCentralManager` (CoreBluetooth en macOS).
- **`WifiTransport`**: el iPhone arranca un servidor TCP/WebSocket (`NWListener` o sockets POSIX) en su WiFi; el Mac se conecta como cliente.
- **`UsbTransport`**: MFi / ExternalAccessory (iPhone como accesorio USB). **Fase 2** (requiere certificado MFi).

## 3. App iPhone (target "Sensores Iphone")

### 3.1 Sensores a exponer (streaming)

| Sensor | API iOS | Datos que exponer |
|---|---|---|
| Acelerómetro | `CMAccelerometer` | x, y, z |
| Giroscopio | `CMRotationRate` | x, y, z |
| Brújula | `CMMagnetometer` | x, y, z |
| Aceleración del usuario | `CMDeviceMotion.userAcceleration` | x, y, z (sin gravedad) |
| Aceleración (fusión) | `CMDeviceMotion.acceleration` | x, y, z (incluye gravedad) |
| Vector de gravedad | `CMDeviceMotion.gravity` | x, y, z |
| Actitud | `CMAttitude` (pitch, roll, yaw, quaternion) | orientación |
| Barómetro | `CMAltimeter` | presión, altitud |
| Podómetro / actividad | `CMMotionActivityManager` | pasos, distancia, pisos, actividad (quieto/caminar/correr/bicicleta/vehículo) |
| LiDAR | ARKit / AVFoundation (iPhone 11+) | mapa de profundidad (CVPixelBuffer) |
| Proximidad | sensor físico (para apagar pantalla táctil) | estado de proximidad |
| Luz ambiental | medición de luz ambiente | intensidad |
| Térmico | `ProcessInfo.thermalState` | nominal / fair / serious / critical |
| Biometría (TrueDepth + Face ID) | ARFaceAnchor, 52 blendshapes | seguimiento facial, gestos |
| UWB | `NearbyInteraction` | posición/distancia a otros dispositivos U1 |
| GPS | `CoreLocation` | posición, altitud |
| NFC | lectura/escritura | eventos NFC |
| Micrófonos | audio (grabación, cancelación de ruido) | audio PCM |

El iPhone debe exponer estos sensores en streaming (~10–60 Hz según el sensor) mediante suscripciones (`subscribe`/`unsubscribe`).

### 3.2 Periféricos

- **Altavoz**: el Mac envía audio (`playAudio`); el iPhone lo reproduce en su altavoz (AVAudioEngine / .play).
- **Micrófono**: el iPhone captura audio; el Mac lo recibe.
- **Cámara**: el iPhone captura frames de video; el Mac los muestra.

### 3.3 Trackpad (modo manual, toggle en la app)

1. Añadir un toggle "Modo trackpad" en la UI de la app iOS.
2. En modo trackpad, mostrar una vista fullscreen (`UIHostingController` en una `UIWindow`) que intercepta los touches.
3. Mapear gestos:
   - Toque simple → `MouseCommand.down` + `up` (click).
   - Arrastre con un dedo → `MouseCommand.move`.
   - Scroll con dos dedos → `MouseCommand.scroll`.
   - Pinch / rotate → eventos de gestos (se envían como información extra).
4. Enviar los `MouseCommand` al Mac vía `DeviceConnection`.

### 3.4 Permisos (Info.plist de la app iOS)

- `NSMicrophoneUsageDescription` (micrófono).
- `NSCameraUsageDescription` (cámara).
- `NSBluetoothAlwaysUsageDescription` (BLE).
- `UIBackgroundModes`: `bluetooth-peripheral` (para anunciar el periférico BLE en background).

## 4. App Mac (target "Sensores Iphone Mac")

### 4.1 Conexión

El Mac se conecta al iPhone por USB (fase 2), Bluetooth (BLE) o WiFi, usando `DeviceConnection` del paquete común.

### 4.2 Visualización

- Gráficas con **Swift Charts** por sensor:
  - Acelerómetro (3 series: x, y, z).
  - Giroscopio (3 series).
  - Brújula (3 series).
  - Actitud (pitch, roll, yaw).
  - Barómetro (presión, altitud).
  - Podómetro (pasos, actividad).
  - LiDAR (mapa de profundidad simplificado).
- Panel de estado: batería, conexión, sensores activos.

### 4.3 Periféricos

- **Altavoz**: reproduce el audio enviado por el Mac en el altavoz del iPhone.
- **Micrófono**: recibe el audio captado por el micrófono del iPhone.
- **Cámara**: muestra el video de la cámara del iPhone.

### 4.4 Trackpad

El Mac recibe `MouseCommand` del iPhone y genera eventos de mouse con CoreGraphics:

- `move`: `CGEventCreateMouseEvent(kCGEventMouseMoved, ...)` + `CGEventPost`; o `CGWarpMouseCursorPosition`.
- `down`/`up`: `kCGEventMouseDown` / `kCGEventMouseUp` con el botón correspondiente.
- `scroll`: `kCGEventScrollWheel`.
- Gestos de pinch/rotate: traducir a acciones de la app activa (zoom, rotación, etc.).

## 5. Checklist de verificación (funciones y características)

### 5.1 Checklist por app

| Funcionalidad | App iOS | App Mac | Criterio de verificación |
|---|---|---|---|
| Acelerómetro / Giroscopio / Magnetómetro | ✔ | Gráfica | Valores en ~60 Hz |
| Sensores de movimiento (Actitud, Grav, Accel) | ✔ | Gráfica | Cambios en orientación |
| Barómetro / Térmico / GPS | ✔ | Panel | Valores correctos |
| Resto sensores (LiDAR, UWB, Biometría, etc.) | - | - | Implementar en Fase 1 |
| Trackpad | - | - | Implementar en Fase 1.3 |
| Periféricos (Altavoz, Mic, Cámara) | - | - | Implementar en Fase 2 |
| Conexión BLE / WiFi | - | - | Implementar en Fase 3 |
| Compartir código común | ✔ (paquete) | ✔ (paquete) | Ambos targets usan SensoresCore |

### 5.2 Cómo usar esta guía

El agente debe trabajar por fases:
1. Fase 0: crear el paquete `SensoresCore` y verificar que compila en ambos targets.
2. Fase 1: implementar los sensores en el iPhone y verificarlos en la app iOS.
3. Fase 1.3: implementar el trackpad en el iPhone y verificar en el Mac.
4. Fase 2: implementar periféricos y verificarlos.
5. Fase 3: conectar ambos (BLE/WiFi) y verificar el checklist completo.
