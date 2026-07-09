# Info.plist kulcsok targetenként

Másold be az adott target Info.plist-jébe (Xcode: target → Info fül, vagy a forrás-XML-be).

## Mac app

```xml
<key>NSMicrophoneUsageDescription</key>
<string>A Talkode a diktáláshoz használja a mikrofont. Minden feldolgozás helyben történik.</string>
<key>NSLocalNetworkUsageDescription</key>
<string>A Talkode a helyi hálózaton fogadja az iPhone billentyűzet hangját.</string>
<key>NSBonjourServices</key>
<array>
	<string>_talkode-stt._tcp</string>
	<string>_talkode-stt._udp</string>
</array>
<key>LSUIElement</key>
<true/>
```

(`LSUIElement` = menübár-app, nincs Dock-ikon. Ollama már nincs, ezért ATS-kivétel sem kell.)

## iOS fő app

```xml
<key>NSMicrophoneUsageDescription</key>
<string>A Talkode a diktáláshoz használja a mikrofont. A feldolgozás az eszközön történik.</string>
<key>NSLocalNetworkUsageDescription</key>
<string>A Talkode a helyi hálózaton küldi a hangot a Mac-nek feldolgozásra.</string>
<key>NSBonjourServices</key>
<array>
	<string>_talkode-stt._tcp</string>
	<string>_talkode-stt._udp</string>
</array>
```

## Keyboard Extension

A meglévő `NSExtension` szótáron BELÜL, az `NSExtensionAttributes`-ben:

```xml
<key>RequestsOpenAccess</key>
<true/>
```

Plusz a gyökérszintre ugyanaz a két Local Network kulcs, mint az iOS appnál
(`NSLocalNetworkUsageDescription` + `NSBonjourServices`), különben a Multipeer
browsing némán meghal.
