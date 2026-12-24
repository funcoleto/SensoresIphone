#!/bin/bash
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
BUNDLE="/tmp/SensoresMic.driver"

rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS"
cp "$DIR/Info.plist" "$BUNDLE/Contents/Info.plist"

clang -bundle -fPIC -arch arm64 -arch x86_64 \
  -framework CoreAudio -framework CoreFoundation \
  "$DIR/SensoresMicDriver.c" \
  -o "$BUNDLE/Contents/MacOS/SensoresMicDriver"

codesign --force --deep --sign - "$BUNDLE"

sudo mkdir -p /Library/Audio/Plug-Ins/HAL
sudo rm -rf /Library/Audio/Plug-Ins/HAL/SensoresMic.driver
sudo cp -R "$BUNDLE" /Library/Audio/Plug-Ins/HAL/
sudo touch /tmp/sensores_mic_audio
sudo chmod 666 /tmp/sensores_mic_audio
sudo killall -9 coreaudiod || true

echo "SensoresMic.driver instalado. Ya aparece como 'Sensores iPhone Mic' en Ajustes del Sistema -> Sonido -> Entrada."
