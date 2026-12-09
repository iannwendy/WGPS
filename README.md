# WGPS

Open-source, fully on-device iOS GPS teleport and realistic movement simulator for iPhone (iOS 18–27).

WGPS injects coordinates directly into Apple's `locationd` via the system developer location simulation service (using the MIT-licensed [`idevice`](https://github.com/jkcoxson/idevice) FFI over [`LocalDevVPN`](https://apps.apple.com/us/app/localdevvpn/id6755608044)), paired with a pure-Swift kinematic movement engine (`WGPSCore`) for natural walking, jogging, cycling, and driving along real roads.

- **Bundle ID:** `com.iannwendy.wgps`
- **URL Scheme:** `wgps://`
- **Target OS:** iOS 18.0 – iOS 27+ (optimized for **iPhone 14 Pro Max on iOS 27**, zero computer required)
- **Signing:** Ships as a clean **unsigned `WGPS.ipa`** with zero macOS sandbox keys and no hardcoded `get-task-allow` — compatible with third-party signing certs (Feather, ESign, KravaSign, Distribution/Ad-Hoc/Enterprise) and Free Apple IDs (SideStore, AltStore, Sideloadly, LiveContainer).

---

## Features

- **Fixed Teleport & Seamless Move:** Drop a pin, aim with Center-Pin mode, search places, or paste coordinates / Apple Maps / Google Maps links (`lat, lon`, DMS, `geo:`, `@lat,lon`, `ll=`). Jump directly to a new point while spoofing (**Move here**) without leaking real GPS.
- **Realistic Road Movement (`WGPSCore`):**
  - 4 live-switchable modes: **Walk**, **Jog**, **Cycle**, **Drive**.
  - Road-snapped multi-stop routes via MapKit, GPX 1.1 import/export, and freehand paths.
  - Organic pace variation (AR(1) drift), curve & junction speed reduction, kinematic braking (`v² / 2a`), configurable traffic-light stops with live countdown + **Skip**, and lane-safe GPS micro-drift.
- **Live Simulation HUD & Joystick:** Dark-glass HUD with `Speed`, `Remaining`, `ETA`, live phase indicator, inline mode switcher, Pause/Resume, 3D Follow camera, and live movement joystick.
- **Background Reliability:** Background location + optional silent audio keep-alive, bounded reconnect backoff, and drop notifications.
- **iOS 27 Zero-Computer Pairing:** Advertises **WGPS** over Bonjour (`_remotepairing-pairable-host._tcp`) so iOS 27 pairs directly in Settings with a 6-digit PIN. Also supports RPPairing file import/clipboard paste for iOS 18–26.
- **100% On-Device & Private:** No accounts, no servers, no analytics.

---

## Quick Start / Cài đặt nhanh (iOS 27 + IPA Signing Cert)

> Full bilingual guide (Tiếng Việt + English): **[SETUP.md](SETUP.md)**

1. **Get `WGPS.ipa`:** Download the unsigned `WGPS.ipa` artifact (`WGPS-unsigned-ipa`) from **[GitHub Actions](https://github.com/iannwendy/WGPS/actions/workflows/build-ios.yml)** or **[Releases](https://github.com/iannwendy/WGPS/releases)**.
2. **Sign & Install:** Sign `WGPS.ipa` with your existing iPhone signing certificate (Feather / ESign / KravaSign / Sideloadly) and install.
3. **Developer Mode:** Enable **Settings › Privacy & Security › Developer Mode** (restart if prompted).
4. **Pair on this iPhone (iOS 27 — no computer):** Open **WGPS** → **Pair on this iPhone** → go to **Settings › Privacy & Security › Developer Mode › Pair with Host** → pick **WGPS** → enter iPhone passcode → enter the 6-digit PIN from WGPS.
5. **LocalDevVPN:** Install **[LocalDevVPN](https://apps.apple.com/us/app/localdevvpn/id6755608044)** from the App Store and turn it on (`10.7.0.1`). It returns straight to WGPS via `wgps://`.
6. **Teleport / Drive:** Start your first spoof while on Wi‑Fi; once active, it can continue on cellular.

---

## Architecture

```text
WGPS/
├── WGPSCore/                  # Pure-Swift SPM package (macOS + iOS, zero UIKit/idevice deps)
│   ├── Package.swift          # Runs locally via `swift test`
│   ├── Sources/WGPSCore/      # Geo math, CoordinateParser, RouteJunctionDetector, RoutePhysicsEngine,
│   │                          # GPSMicroDrift, FixedTeleportController, GPXCodec, PairingValidator
│   └── Tests/WGPSCoreTests/   # Deterministic physics, parser, GPX, and controller unit tests
├── WGPS/                      # iOS SwiftUI application target (`com.iannwendy.wgps`)
│   ├── App/                   # WGPSApp entry point, URL & GPX routing
│   ├── Engine/                # idevice DVT bridge (device-only), SpoofSession, RouteBuilder, iOS 27 pairing host
│   ├── Features/              # Map, Route Planner, Live HUD, Joystick, Onboarding, Settings
│   ├── Support/               # Mirrage-inspired dark glass Theme, LocalDevVPN, SavedPlace, pickers
│   └── Resources/             # Info.plist, Assets.xcassets
├── WGPSTests/                 # iOS Simulator XCTest target
├── Vendor/idevice/            # Prebuilt arm64 device-only libidevice_ffi.a + headers
├── project.yml                # XcodeGen project specification (source of truth)
└── .github/workflows/         # Automated SwiftPM tests, Simulator tests, and unsigned arm64 IPA build
```

---

## Build from Source

### 1. Run Pure-Swift Core Tests (macOS CLI — no full Xcode required)

```bash
cd WGPSCore
swift test
```

### 2. Generate Xcode Project & Build iOS App (macOS with Xcode 16+)

```bash
brew install xcodegen
xcodegen generate
open WGPS.xcodeproj
```

Build an unsigned Release `arm64` `.app` via CLI:

```bash
xcodebuild build \
  -project WGPS.xcodeproj \
  -scheme WGPS \
  -configuration Release \
  -sdk iphoneos \
  -arch arm64 \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY=""
```

Or select your Apple Developer Team (free or paid) under **Signing & Capabilities** in Xcode and run directly on your iPhone.

---

## Notes on Games (e.g. Pokémon GO)

WGPS injects system-level simulated GPS via Apple's developer location simulation service — the same mechanism Xcode uses. Apps that trust CoreLocation (Apple Maps, Google Maps, Find My, navigation apps, etc.) follow the simulated position. Games with proprietary anti-cheat checks (such as Pokémon GO) frequently detect and reject system-level developer location simulation; WGPS does not modify or patch third-party game clients.

## License

MIT License. Built on the MIT-licensed [`idevice`](https://github.com/jkcoxson/idevice) FFI and originally forked from the MIT-licensed Locus codebase. WGPS is an independent open-source project.
