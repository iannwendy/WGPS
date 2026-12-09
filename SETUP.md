# WGPS — Setup Guide / Hướng dẫn cài đặt

> **Bundle ID:** `com.iannwendy.wgps` · **URL Scheme:** `wgps://` · **Default Tunnel IP:** `10.7.0.1`

---

## Primary Path: iPhone 14 Pro Max (iOS 27) + Existing IPA Signing Cert
## Cách chính: iPhone 14 Pro Max (iOS 27) có sẵn chứng chỉ ký IPA *(không cần máy tính)*

WGPS builds a clean **unsigned `WGPS.ipa`** with **zero macOS sandbox entitlements** and **no hardcoded `get-task-allow`**, so your existing certificate (Feather, ESign, KravaSign, Distribution/Ad-Hoc/Enterprise, or Sideloadly) re-signs it without entitlement mismatch errors.

### Step 1 — Download & Sign `WGPS.ipa` / Tải và ký `WGPS.ipa`
1. Download **`WGPS.ipa`** from **[GitHub Actions (`WGPS-unsigned-ipa`)](https://github.com/iannwendy/WGPS/actions/workflows/build-ios.yml)** (unzip the artifact) or **[Releases](https://github.com/iannwendy/WGPS/releases)**.
2. Import `WGPS.ipa` into your on-device signer (**Feather**, **ESign**, **KravaSign**, etc.) with your existing certificate, sign, and install.
   - *Tiếng Việt:* Tải `WGPS.ipa` → mở bằng **Feather / ESign / trình ký chứng chỉ** đang dùng → ký bằng chứng chỉ hiện có và cài đặt lên iPhone.

### Step 2 — Enable Developer Mode / Bật Chế độ nhà phát triển
1. Open **Settings › Privacy & Security › Developer Mode** and toggle it **ON** (reboot if prompted).
   - *Tiếng Việt:* Vào **Cài đặt › Quyền riêng tư & Bảo mật › Chế độ nhà phát triển** → bật lên (khởi động lại nếu máy yêu cầu).

### Step 3 — Pair on this iPhone (iOS 27, Zero Computer) / Ghép đôi trực tiếp trên iPhone
1. Open **WGPS** → during first-run setup (or **Settings › Pair on this iPhone**) tap **Start pairing**.
2. Allow **Local Network**, **Location**, and **Notifications** when prompted so WGPS can show the 6-digit code banner over Settings.
3. Keep **WGPS** running in the background (do **not** force-quit). Switch to **Settings › Privacy & Security › Developer Mode › Pair with Host**.
4. Tap **WGPS** → **Pair**.
5. First prompt: enter your **iPhone unlock passcode**.
6. Second prompt: enter the **6-digit PIN** displayed by WGPS (also delivered as a notification banner).
7. Done — WGPS saves your `RPPairing` file on-device automatically.
   - *Tiếng Việt:* Mở **WGPS** → **Pair on this iPhone** → cấp quyền **Mạng cục bộ + Vị trí + Thông báo** → giữ WGPS chạy nền → vào **Cài đặt › Quyền riêng tư & Bảo mật › Chế độ nhà phát triển › Pair with Host** → chọn **WGPS** → nhập mật mã mở khóa iPhone trước → nhập mã **PIN 6 số** từ WGPS ở hộp thoại thứ hai.

### Step 4 — Install & Connect LocalDevVPN / Cài và bật LocalDevVPN
1. Install **[LocalDevVPN](https://apps.apple.com/us/app/localdevvpn/id6755608044)** from the App Store.
2. Tap **Connect LocalDevVPN** inside WGPS (or open LocalDevVPN and toggle it ON). Leave the default tunnel IP at `10.7.0.1`. LocalDevVPN automatically bounces back to WGPS via `wgps://`.
   - *Tiếng Việt:* Cài **LocalDevVPN** từ App Store → bấm **Connect LocalDevVPN** trong WGPS để bật tunnel mặc định `10.7.0.1` (tự động quay lại WGPS).

### Step 5 — First Teleport or Drive / Dịch chuyển & lái xe
1. Make sure you are on **Wi‑Fi** for the initial tunnel handshake (once spoofing is active, it can keep running on cellular/5G).
2. Drop a pin, paste coordinates (`10.7769, 106.7009` or a Google/Apple Maps link), or search a place → tap **Teleport here** (or **Move here** while already spoofing).
3. Tap **Route here** to drive/walk/cycle along real roads with realistic braking, curves, traffic lights, and live telemetry.
   - *Tiếng Việt:* Bắt đầu phiên spoof đầu tiên khi đang kết nối **Wi‑Fi** (sau khi đã chạy có thể chuyển sang 4G/5G). Chạm bản đồ hoặc dán tọa độ / link Google Maps → **Teleport here** hoặc **Route here**.

---

## Fallback 1: Free Apple ID (No Paid Signing Cert)
## Dự phòng 1: Dùng Apple ID miễn phí (không có chứng chỉ trả phí)

WGPS is a **single target with zero extensions** (uses only 1 App ID slot) and requires zero paid-only entitlements:

- **Recommended — SideStore:** Sideload `WGPS.ipa` with **[SideStore](https://sidestore.io)** (uses LocalDevVPN/StosVPN for computer-free 7-day auto-refresh over Wi‑Fi). Free Apple IDs have a 3-app active limit.
- **Alternative — LiveContainer (bypass 3-app limit):** Install `WGPS.ipa` inside **LiveContainer**. If the iOS file picker is blocked inside LiveContainer:
  1. Long-press **WGPS** in LiveContainer → **Settings** → enable **Fix File Picker**, *or*
  2. Share the pairing file **into LiveContainer → WGPS**, *or*
  3. Copy the RPPairing plist contents and tap **Paste RPPairing from clipboard** inside WGPS.
- **Alternative — AltStore / Sideloadly / Xcode Personal Team:** Sign `WGPS.ipa` with AltStore or Sideloadly, or open `project.yml` → `xcodegen generate` → select your Personal Team in Xcode.

---

## Fallback 2: iOS 18 – iOS 26 Pairing (`idevice_pair`)
## Dự phòng 2: Ghép đôi cho iOS 18 – iOS 26

On iOS 18–26 (where on-device `Pair with Host` is unavailable), generate an **RPPairing** file once using a computer:

1. Download **[idevice_pair](https://github.com/jkcoxson/idevice_pair/releases)** on macOS, Windows, or Linux.
2. Connect your iPhone via USB, unlock it, and tap **Trust**.
3. Generate an **RPPairing** file *(do **not** use a USB lockdown / SideStore `.mobiledevicepairing` file — WGPS requires RPPairing and will reject lockdown files with a diagnostic message)*.
4. Transfer the file to your iPhone (AirDrop / Files) → tap **Import RPPairing file** (or **Share › WGPS**, or **Paste RPPairing from clipboard**) in WGPS onboarding or **Settings**.
5. Connect **LocalDevVPN** and start teleporting on Wi‑Fi.

---

## Troubleshooting / Khắc phục sự cố nhanh

| Symptom / Lỗi | Fix / Cách xử lý |
|---|---|
| **"WGPS" doesn't appear under Pair with Host** | Keep WGPS open in background (don't swipe-quit), verify **Local Network** permission is allowed for WGPS in Settings, toggle Start pairing again, then reopen **Developer Mode › Pair with Host**. |
| **"Could not open the developer tunnel"** | Open **LocalDevVPN** and confirm VPN is ON; connect to **Wi‑Fi** for the first teleport; verify **Settings › Tunnel IP** is `10.7.0.1`. |
| **"USB lockdown pairing file detected"** | You imported a SideStore/lockdown `.mobiledevicepairing` file instead of an **RPPairing** file. On iOS 27 use **Pair on this iPhone**; on iOS 18–26 regenerate with `idevice_pair` in RPPairing mode. |
| **Spoof drops when locking screen** | Ensure **Location** is set to **Always** for WGPS and **Background Keep-Alive (Silent Audio)** is enabled in WGPS Settings. |
