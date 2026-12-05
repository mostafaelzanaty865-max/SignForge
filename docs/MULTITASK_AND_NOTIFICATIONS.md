# Multi-App Multitask, Zero-Delay Notifications & iOS 26.4+/27 Zero-PC Guide

> **الدليل العملي لتشغيل أكثر من تطبيق في نفس الوقت (`LiveProcess`)، وتفعيل نظام الإشعارات الفوري بدون تأخير (3 طبقات)، وضبط وضع بدون كمبيوتر على `iOS 26.4+ / iOS 27`.**

---

## 1. Running 2+ Modded Apps Simultaneously (e.g., Spotify + WhatsApp)

### How It Works
Normally, a container host can only run one guest app process at a time. Starting in **SignForge v1.4.0**, both **SignForge PC** and **SignForge Mobile (Zero-PC)** preserve and cryptographically sign **`PlugIns/LiveProcess.appex`** (with its own `<main>.LiveProcess` App ID, shared App Group, and 128 LiveContainer shared keychain access groups) while stripping unused extensions (`ShareExtension`, `LaunchAppExtension`).

### Step-by-Step (English)
1. Install **`SignForge-AllInOne.ipa` v2.1.0+** via SignForge Desktop or Zero-PC.
2. Open **SignForge** on your iPhone → **Shield** tab. Confirm the green card reads:
   **`Simultaneous Multi-App (LiveProcess Ready)`**.
3. On each app you want to keep running alongside other apps (for example, modded **Spotify** and modded **WhatsApp**):
   - Tap **`•••`** → **Convert to Shared App** *(one-time safe atomic migration into the shared App Group — keeps 100% of your login & app data)*.
4. Tap **Open Multi-App Stage** (or tap **`Multi`** on any Container app) to open LiveContainer's Multi-App Virtual Window stage and run **2+ apps simultaneously** inside a single Free Apple ID slot! Tapping **`Open`** on a card, a notification banner, or a Home Screen icon always boots that exact app directly.

### الخطوات بالعربي
1. ثبّت **`SignForge-AllInOne.ipa` v2.1.0** (أو أحدث) من SignForge Desktop أو من وضع Zero-PC.
2. افتح **SignForge** على الآيفون ← تبويب **الدرع** وتأكد من ظهور البطاقة الخضراء: **«تشغيل أكثر من تطبيق معاً (LiveProcess جاهز)»**.
3. لكل تطبيق عايزه يفضل شغال مع غيره (مثل **Spotify** و **WhatsApp** المعدّلين):
   - اضغط قائمة **`•••`** جنب التطبيق ← اختار **«تحويل لتطبيق مشترك (Shared)»** *(مرة واحدة فقط — بينقل ملفات وبيانات التطبيق بأمان بدون ما تفقد تسجيل الدخول)*.
4. اضغط **«فتح ساحة تعدد التطبيقات»** أو زر **«متعدد / Multi»** لفتح نوافذ `LiveProcess` وتشغيل تطبيقين أو أكثر معاً في نفس الوقت داخل نفس الـ Slot الواحد — بينما زر **«تشغيل / Open»** أو الإشعارات أو أيقونات الشاشة الرئيسية تفتح التطبيق المحدد مباشرة!

| English (`LiveProcess Ready`) | العربية (`درع التجديد`) |
| :---: | :---: |
| <img src="screenshots/ios-shield-en.png" alt="LiveProcess Multi-App in SignForge iOS" width="240" /> | <img src="screenshots/ios-shield-ar.png" alt="SignForge iOS Arabic RTL Shield" width="240" /> |

---

## 2. Zero-Delay 3-Tier Container Notifications

Apple restricts remote **APNs** push entitlements to paid Apple Developer accounts (`$99/yr`) and strips them from Free Personal Team provisioning profiles. SignForge v1.4.0 solves this with a **3-Tier Zero-Delay Notification Engine**:

<p align="center">
  <img src="screenshots/ios-notifications-en.png" alt="SignForge 3-Tier Zero-Delay Container Notifications Sheet" width="260" />
</p>

### Tier 1 — Native Container Local Hooks + TweakLoader (`< 50ms`)
- Open any Container app's **Alerts (`إشعارات`)** sheet in SignForge and toggle **Enable Notification Hooks + TweakLoader**.
- SignForge writes `fixLocalNotification = true`, `fixBackgroundTaskIdentifiers = true`, `dontLoadTweakLoader = false`, and `dontInjectTweakLoader = false` into the guest app's `LCAppInfo.plist`.
- Tapping any notification jumps straight into the exact Container app — even after a cold launch when SignForge was terminated.

### Tier 2 — Real-Time Live SSE Stream (`< 200ms`) + Keychain Bearer Token
- Enter any [`ntfy.sh`](https://ntfy.sh) or self-hosted `ntfy` topic URL (e.g. `https://ntfy.sh/my-private-topic`) and optionally a private **Bearer Token** (stored encrypted in iOS Hardware Keychain).
- While SignForge is active, the actor-isolated `NtfyRelayService` maintains a persistent Server-Sent Events (`/json`) connection with automatic exponential backoff and atomic cursor tracking (`?poll=1&since=<lastSeenId>`) so alerts arrive in `< 200ms` with zero duplicates or missed messages.

### Tier 3 — True `< 0.5s` Locked-Screen APNs Bridge (0% Battery Drain)
For instant notifications **while your iPhone screen is locked and SignForge is suspended**:
1. Install the free official **`ntfy`** app from the Apple App Store (it carries Apple's production APNs push certificate).
2. In SignForge → Container app → **Alerts (`إشعارات`)** → **Tier 3**:
   - Tap **Subscribe in ntfy App (1 tap)** to subscribe your topic in `ntfy`.
   - Tap **Copy Click URL** or **Copy Webhook** to get your ready-to-use `Click:` deep-link header:

```bash
curl -X POST "https://ntfy.sh/YOUR-PRIVATE-TOPIC" \
  -H "Title: My Container App" \
  -H "Priority: high" \
  -H "Click: signforge://livecontainer-launch?bundle-name=MyApp.app&container-folder-name=UUID" \
  -H "Authorization: Bearer YOUR_TOKEN" \
  -d "New alert!"
```

3. When an alert arrives on your locked screen via real Apple APNs (`< 0.5s`), tapping it immediately opens the exact guest app inside SignForge!

### Best Zero-Delay Setup for Encrypted Chat Apps (WhatsApp / Telegram / Instagram)
> Encrypted social & messaging apps send push payloads directly from their own servers to Apple APNs for their official Bundle ID. On a Free Apple ID, the fastest **0.2-second** locked-screen setup with **zero battery impact** is:
> 1. Keep the free official App Store app signed in and hidden inside your **App Library** (remove from Home Screen) to receive instant APNs notifications.
> 2. Pin your modded Container version directly to your Home Screen via SignForge's **Home Screen Icon** (or open it via **Multi** mode) for daily use.

---

## 3. iOS 26.4+ / iOS 27 Same-Subnet `LocalDevVPN` Setup (Zero-PC)

On **iOS 26.4+ and iOS 27.x**, Apple's `lockdownd` daemon rejects loopback VPN connections from legacy `10.7.0.1` addresses that fall outside your active Wi-Fi subnet.

SignForge includes an automatic **Wi-Fi Subnet Helper** inside the **Pairing (`الربط`)** tab:
1. Connect your iPhone to Wi-Fi and open SignForge → **Pairing** → **Section 02 (LocalDevVPN)**.
2. Copy the two auto-computed `/32` addresses (`Tunnel IP` and `Device IP`) shown in the helper card (for example, `192.168.1.240/32` and `192.168.1.241/32`).
3. Open **LocalDevVPN** → **Settings** → **Network Configuration**:
   - Paste **Tunnel IP** and **Device IP**.
   - Enable **Allow Intermediate Addresses**.
   - Tap **Done** → **Save & Apply** → Connect **LocalDevVPN**.
4. Return to SignForge, tap **Use `<Device IP>` here in SignForge**, and tap **Test LocalDevVPN** — you'll see a green confirmation with your iPhone name and iOS version.

> **Hands-Free Daily Renewal:** In Apple **Shortcuts → Automation**, create a daily Time-of-Day or Charger trigger that connects **LocalDevVPN** and runs SignForge's built-in **`Renew All SignForge Apps`** shortcut.
