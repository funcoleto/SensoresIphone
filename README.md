# Sensores iPhone ↔ Sensores iPhone Mac

Suite de dos aplicaciones (iOS y macOS) que convierten un iPhone en un periférico inalámbrico y por USB para tu Mac: **sensores de movimiento**, **cámara con varias lentes y zoom**, **micrófono del sistema (driver CoreAudio nativo)**, **altavoz**, **trackpad multitáctil** y **teclado remoto**.

---

## Descargas (binarios incluidos)

Binarios listos para usar, incluidos en el repositorio en la carpeta [`Binarios/`](Binarios/) (compilados el 26-12-2026, con todas las funcionalidades y correcciones actuales: pantalla inicial de permisos en ambas apps, dictado por doble Ctrl, gestos del trackpad, Configuración Bluetooth en el Mac y conexión sin eventos duplicados):

| Plataforma | Archivo | Tamaño | Contenido |
|---|---|---|---|
| macOS | [Sensores Iphone Mac.zip](Binarios/Sensores%20Iphone%20Mac.zip) | ~1,3 MB | `Sensores Iphone Mac.app` |
| iOS | [Sensores Iphone.ipa.zip](Binarios/Sensores%20Iphone.ipa.zip) | ~1,3 MB | `Sensores Iphone.ipa` (dentro del zip) |

### Instalación

**macOS**

1. Descarga `Sensores Iphone Mac.zip`, descomprímelo y mueve `Sensores Iphone Mac.app` a `/Applications`.
2. Es una app sin firma de desarrollador: la primera vez ábrela con clic derecho → **Abrir** (o ejecuta `xattr -dr com.apple.quarantine "Sensores Iphone Mac.app"` en Terminal) para que Gatekeeper la deje pasar.
3. Al primer arranque verás la **pantalla inicial de permisos**: concede al menos Accesibilidad y Bluetooth para continuar.

**iOS**

1. Descarga `Sensores Iphone.ipa.zip` y descomprímelo para obtener `Sensores Iphone.ipa`.
2. Instala el `.ipa` en el iPhone con una herramienta de *sideloading* (AltStore, Sideloadly, etc.) o desde Xcode firmando con tu propio Apple ID/certificado.
3. Al primer arranque verás la **pantalla inicial de permisos**: concede al menos Cámara, Micrófono y Bluetooth para continuar.

> Si prefieres compilar desde el código fuente, abre `Sensores Iphone/Sensores Iphone.xcodeproj` en Xcode y ejecuta el scheme `Sensores Iphone` (iOS) o `Sensores Iphone Mac` (macOS).

---

## Estructura del proyecto

- **`Binarios/`**: Binarios compilados listos para descargar e instalar (`.app` de macOS en zip e `.ipa` de iOS en zip). Ver [Descargas](#descargas-binarios-incluidos).
- **`SensoresCore/`**: Paquete Swift local compartido entre ambos targets. Incluye los modelos de datos (`SensorSample`, `SensorValue`, `CameraLensInfo`, `WireMessage`) y el transporte TCP/Bonjour (`PhoneServerTransport`, `MacClientTransport`).
- **`Sensores Iphone/Sensores Iphone/`**: App iOS (`ContentView.swift`, `PeripheralServices.swift`, `SensorService.swift`, `Sensores_IphoneApp.swift`).
- **`Sensores Iphone/Sensores Iphone Mac/`**: App macOS (`ContentView.swift`, `Sensores_Iphone_MacApp.swift`, `Sensores_Iphone_Mac.entitlements`).
- **`Sensores Iphone/SensoresMicDriver/`**: Driver virtual nativo de CoreAudio (`AudioServerPlugIn`) para exponer el micrófono del iPhone como entrada del sistema en macOS (`SensoresMicDriver.c`, `Info.plist`, `install_driver.sh`).

---

## Funcionalidades implementadas

### Conexión (WiFi / IP manual / USB)
- **Automática por WiFi (Bonjour)**: el iPhone publica el servicio `_sensoresiphone._tcp` en el puerto `50505` y el Mac lo descubre y se conecta automáticamente.
- **Conexión manual por IP**: la app iOS muestra su dirección `IP:50505` bajo el estado de conexión; la app de Mac permite introducirla y pulsar **Conectar IP**.
- **Conexión por USB**: botón **USB** en la app de Mac para conectar a `172.20.10.1:50505` usando *Compartir Internet* por cable desde el iPhone.
- **Auto-conexión y arranque con el sistema**: en macOS incluye la casilla **Iniciar al arrancar Mac** (`SMAppService.mainApp`).

### Sensores en tiempo real
- Lectura de sensores de movimiento en iOS mediante `CoreMotion`: aceleración (`userAcceleration`), gravedad (`gravity`) y actitud (`motion`).
- Transmisión en tiempo real al Mac con interruptores independientes para activar o pausar los sensores en ambas apps.
- Tarjetas fijas con dígitos monoespaciados (`monospacedDigit`) para evitar que la interfaz se mueva al actualizarse los valores.

### Cámara en directo
- **Selección de lentes**: detecta todas las lentes del iPhone (gran angular, ultra gran angular, teleobjetivo, dual, triple, frontal TrueDepth, LiDAR) y permite cambiar desde iOS o desde el menú **Lentes** en Mac.
- **Rotación automática**: usa el vector de gravedad de `CoreMotion` y las notificaciones de orientación del dispositivo para girar la imagen entre vertical y horizontal (izquierda o derecha).
- **Zoom (`1.0x` – `10.0x`)**: controlable mediante gesto de pellizco con 2 dedos en iOS o con el slider **Zoom** en Mac.
- **Vista previa en iOS**: al activar la cámara se muestra la vista en vivo en el iPhone con un botón para **sacar y enviar foto al Mac**.
- **Ventana ampliada en Mac**: permite abrir la cámara en una ventana independiente y redimensionable (pausando la vista previa de la ventana principal hasta cerrarla).
- **Lista de capturas**: las fotos capturadas desde iOS o Mac se guardan en un listado junto a la cámara para visualizarlas en grande o **exportarlas en PNG**.

### Audio (Micrófono y Altavoz)
- **Micrófono (iPhone → Mac)**: envía audio PCM (16 kHz, mono, Float32) del iPhone al Mac manteniendo `AVAudioEngine` activo para evitar cortes al activar/desactivar. Incluye slider de volumen de micrófono y el interruptor **Escuchar micrófono**.
- **Driver nativo del sistema (`SensoresMic.driver`)**: `AudioServerPlugIn` de CoreAudio que lee el audio desde memoria compartida (`/tmp/sensores_mic_audio`) y registra el dispositivo **Sensores iPhone Mic** en *Ajustes del Sistema → Sonido → Entrada*.
  - Comprobación e instalación automática al arrancar la app de Mac (pide contraseña de administrador si falta o está desactualizado).
  - Botones **Instalar / Reinstalar Driver** y **Desinstalar Driver** en la app de Mac con **barra de progreso y porcentaje**.
- **Altavoz (Mac → iPhone)**: captura el audio del sistema del Mac mediante `ScreenCaptureKit` y lo reproduce en el altavoz del iPhone, con slider de volumen.
- **Silenciar Mac**: interruptor que silencia la salida principal de audio de macOS (`CoreAudio`) para escuchar únicamente por el iPhone.

### Trackpad y Teclado remoto
- **Trackpad a pantalla completa en iOS**:
  - **1 dedo**: mover cursor (velocidad configurable en Mac de `0.5x` a `12.0x`); **toque con 1 dedo**: clic izquierdo.
  - **Toque con 2 dedos**: clic derecho.
  - **2 dedos arriba/abajo**: rueda del ratón (scroll vertical; el horizontal sigue disponible).
  - **5 dedos**: salir del modo Trackpad.
  - Botón **Horizontal / Vertical** para cambiar la orientación de la pantalla en el Trackpad.
- **Teclado remoto**: cambio rápido entre **Trackpad** y **Teclado** desde la barra inferior. Incluye:
  - Modificadores combinables: `Fn`, `Ctrl`, `Alt`, `AltGr`, `Cmd`, `Shift`.
  - Botón **Modificadores fijos**: al activarlo, `Ctrl`/`Shift`/`Cmd`… quedan pulsados y se aplican a varias teclas seguidas; al desactivarlo se libera tras la siguiente tecla (y suelta los modificadores activos).
  - Los modificadores se envían como pulsación real (`flagsChanged` con la virtual key de cada modificador), igual que el teclado físico. Por eso el botón **Dictado (doble Ctrl)** —y tocar dos veces `Ctrl`— activa el dictado de macOS.
  - **Pantalla inicial de permisos (iOS, primer arranque)**: comprueba y solicita Cámara, Micrófono, Bluetooth, Red local y Ubicación antes de arrancar ningún servicio; si un permiso fue denegado abre los Ajustes del iPhone. «Continuar» se habilita con Cámara + Micrófono + Bluetooth concedidos.
  - **Configuración en el Mac (⚙️)**: activar/desactivar el Bluetooth, ver su estado real (activado/sin permiso/apagado), **elegir el teléfono concreto** de la lista escaneada (se recuerda en ese Mac; el identificador BLE cambia entre Macs), volver a escanear y modo de conexión Automático/WiFi/USB/Bluetooth.
  - **Pantalla inicial de permisos (Mac, primer arranque)**: comprueba y solicita Accesibilidad, Bluetooth, Red local, Micrófono y Grabación de pantalla antes de arrancar ningún servicio; «Continuar» con Accesibilidad + Bluetooth concedidos. Reabrible desde Configuración → «Revisar permisos…».
  - **Sin eventos duplicados en Automático (WiFi + USB)**: el transporte TCP activo es «pegajoso» (no salta al otro por latencia momentánea) y el Mac descarta repeticiones idénticas de tecla/clic/rueda llegadas por otra vía en <180 ms, así que Borrar y los clics no se ejecutan dos veces.
  - Teclas de función `F1`–`F12` (con soporte de teclas multimedia/brillo/volumen al combinar con `Fn`).
  - Teclas especiales (`Esc`, `Tab`, `Intro`, `Borrar`, flechas), fila numérica (`1`–`0`, `-`, `+`), teclado QWERTY con `Ñ`, puntuación (`,`, `.`, `/`) y barra espaciadora en la parte inferior.

### Interfaz y experiencia de uso
- **Iconos personalizados** para ambas apps (iOS y macOS).
- **Splash screen** rápida de inicio en iOS.
- **Icono dinámico en la barra de menú de macOS**: se oculta cuando la ventana principal está abierta y aparece automáticamente al cerrarla o minimizarla, con opciones **Mostrar ventana** y **Salir**.
- **Persistencia (`@AppStorage`)**: ambas apps guardan automáticamente el estado de los controles, cámara seleccionada, sensores activos, volúmenes, velocidad del ratón e IP manual.
- **Ayuda integrada (`?`)**: botón de información en ambas apps con instrucciones de conexión, gestos y periféricos.
- **Permisos en el primer arranque**: ambas apps solicitan los permisos necesarios (cámara, micrófono, movimiento, red local, accesibilidad y grabación de pantalla/audio del sistema en macOS).

---

## Permisos necesarios

### iOS
- Red local y Bonjour (`_sensoresiphone._tcp`)
- Movimiento (`NSMotionUsageDescription`)
- Cámara (`NSCameraUsageDescription`)
- Micrófono (`NSMicrophoneUsageDescription`)

### macOS
- Micrófono (para captura de audio)
- Accesibilidad (para controlar el ratón y teclado desde el iPhone)
- Grabación de pantalla y audio del sistema (para enviar el audio del Mac al altavoz del iPhone)
- Contraseña de administrador (únicamente para instalar/desinstalar `SensoresMic.driver` en `/Library/Audio/Plug-Ins/HAL/`)
