#!/bin/zsh
# Собирает Pult.app. С ключом --install ставит в ~/Applications и запускает.
set -e
cd "${0:A:h}"
APP=build/Pult.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx13.0" Sources/*.swift -o "$APP/Contents/MacOS/Pult"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.pult.app</string>
<key>CFBundleName</key><string>Пульт</string>
<key>CFBundleDisplayName</key><string>Пульт</string>
<key>CFBundleExecutable</key><string>Pult</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>ru</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Чтобы брать выделенные файлы из Finder, переключать тёмную тему и очищать Корзину по вашей команде.</string>
<key>NSDesktopFolderUsageDescription</key><string>Чтобы сразу копировать новые скриншоты в буфер обмена.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Чтобы сразу копировать новые скриншоты, если они сохраняются в эту папку.</string>
<key>NSServices</key><array><dict>
<key>NSMenuItem</key><dict><key>default</key><string>Преобразовать в Пульте</string></dict>
<key>NSMessage</key><string>convertFiles</string>
<key>NSPortName</key><string>Pult</string>
<key>NSSendFileTypes</key><array><string>public.image</string><string>com.adobe.pdf</string><string>public.text</string><string>public.rtf</string><string>com.apple.rtfd</string><string>public.html</string><string>org.openxmlformats.wordprocessingml.document</string><string>com.microsoft.word.doc</string><string>org.oasis-open.opendocument.text</string></array>
<key>NSRequiredContext</key><dict/>
</dict></array>
</dict></plist>
P
# Постоянная подпись сохраняет разрешения macOS между сборками; без сертификата подпись временная
ID="Pult Local Signing"
security find-certificate -c "$ID" >/dev/null 2>&1 || ID=-
codesign --force --sign "$ID" "$APP"
echo "Собрано: $APP"
if [[ "$1" == --install ]]; then
  mkdir -p ~/Applications
  pkill -x Pult && sleep 1 || true
  rm -rf ~/Applications/Pult.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/Pult.app
fi
