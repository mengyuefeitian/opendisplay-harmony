# Privacy Policy

App: OpenDisplay Receiver for HarmonyOS (com.OpenDisplay.xiaoan) · Effective 2026-12-11 · Version v1.0

## 1. Developer and scope

This policy covers the HarmonyOS (phone, tablet) build of the OpenDisplay receiver, including all features over both Wi-Fi and USB.

- Developer: An Weining (individual developer)
- Email: mengyuefeitian@live.cn
- WeChat support: xiaoanhome925
- Project: github.com/mengyuefeitian/opendisplay-harmony

## 2. What we do not collect

The app has no access to, and never requests, any of the following:

- Identity data such as name, phone number, ID documents or address
- Precise or coarse location
- Contacts, SMS, call history
- Photos, files, external storage
- Audio or video from camera and microphone
- Clipboard contents, installed app list, hardware identifiers (IMEI, SN, etc.)

There is no account system and no sign-in. The app bundles no analytics, advertising, push, payment or map SDK, contains no code that reports data to a developer server, and makes no outbound network requests of its own.

## 3. Data processed locally on your device

To mirror your computer's screen onto this device, the app processes the following locally. None of it is uploaded, shared, or used for advertising or profiling.

### Device name

- Content: shown as HarmonyOS by default; you can rename it in Settings
- Purpose: the service name advertised on the local network, and the name sent to the computer during the handshake
- Storage: a local setting, kept until you change it or clear app data

### Install ID

- Content: a random UUID generated on first launch. It is **not** a hardware identifier
- Purpose: lets the computer recognise this device and reconnect without confirmation
- Storage: a local setting, regenerated after app data is cleared

### Local network details

- Content: this device's IP, the computer's hostname and IP, connect and disconnect times
- Purpose: establish Wi-Fi or USB connections and maintain the recent-hosts list
- Storage: local settings

### Screen frames

- Content: the HEVC video stream pushed by the computer
- Purpose: decoded and displayed on this device's screen
- Storage: memory only; never written to disk, discarded when the connection ends

### Connection log

- Content: up to 400 lines of timestamped connection events
- Purpose: diagnose connection problems; you can copy it yourself to report an issue
- Storage: memory only, cleared when the app exits; it leaves the device only if you copy it

### Preferences

- Content: performance overlay toggle, onboarding-seen flag, and similar
- Purpose: remember your preferences
- Storage: local settings

All of the above lives in the app's private directory (HarmonyOS Preferences) and cannot be read by other apps.

## 4. Permissions

### ohos.permission.INTERNET

- Used for: TCP / UDP connections to a computer on the same local network, to receive frames and control data. Wi-Fi mode only.
- If denied: Wi-Fi mirroring is unavailable; USB is unaffected.

### ohos.permission.GET_NETWORK_INFO

- Used for: reading network availability and interface state, to decide when the mDNS service can be advertised and when to prompt a network switch. State only; no traffic content is read.
- If denied: network changes are not detected automatically, and switching between Wi-Fi and USB may require restarting the app.

The app does not request location, camera, microphone, contacts, calendar, health, or storage permissions.

## 5. Third parties

- We do not sell, share, transfer or disclose your data to any third party.
- The app integrates no third-party SDK, so no third party processes personal data on our behalf.
- The app contains links to external sites (the GitHub repository, this project's GitHub Pages site, the upstream project's site). Following a link leaves the app; those sites handle data under their own privacy policies, which we do not control.

## 6. Where data is stored and for how long

- All data stays on your own device. We operate no server, so there is no cross-border transfer.
- Retention follows your usage: a setting is overwritten when you change it, and deleted when you clear app data or uninstall.
- The connection log exists in memory only and is gone once the process exits.

## 7. Your rights

- Access and correction: the device name can be changed at any time in Settings.
- Deletion: clear the app's data or uninstall it from system App Management to remove all local data.
- Withdrawal of consent: turn off Wi-Fi mode, revoke granted permissions, or uninstall the app.
- Note: because we keep no server-side copy, we cannot look up or delete data on your behalf. Your data stays under your control.

## 8. Minors

The app targets general users, provides local screen mirroring, is not designed for minors, and does not knowingly collect children's data. Users under 14 should use it under the guidance of a guardian, who should read this policy.

## 9. Security

- With no server, personal data never leaves the device, which removes most exposure at the source.
- Frames and control data travel only over your own local network or USB link. There is no public relay or cloud forwarding.
- Do not start mirroring on untrusted public Wi-Fi, and never forward the connection port to the internet.

## 10. Changes

When this policy changes we update this page and the GitHub repository. Material changes to purpose or scope are also announced prominently in the app. Continued use means you accept the updated policy.

## 11. Contact

Questions, comments or complaints:

- Email: mengyuefeitian@live.cn
- WeChat support: xiaoanhome925
- GitHub Issues: mengyuefeitian/opendisplay-harmony/issues

We reply within 15 business days.

---

OpenDisplay Receiver for HarmonyOS · Developer An Weining · Implements the peetzweg/opendisplay protocol (GPL-3.0).
