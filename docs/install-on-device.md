# Installing FastCulli on Your iPhone & iPad

There are two ways to run FastCulli on your device:

1. **TestFlight (easiest):** Join the public TestFlight beta (link on the [README](../README.md)) — no Mac or Xcode required.
2. **Build from source with Xcode:** Works even with a **free Apple Personal Team** (no paid Apple Developer Program required).

---

## Building from Source (Free Personal Team or Paid Team)

A free Personal Team signs the app for seven days at a time; after seven days, simply reconnect and press **⌘R** in Xcode — your database, culling progress, and settings stay intact as long as your bundle identifier stays the same.

### 1. Configure Local Signing (Once)

Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) if you don't have it yet:

```bash
brew install xcodegen
```

Create your gitignored local config from the template:

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Open `Config/Local.xcconfig` and set a unique bundle identifier (plus your Apple Team ID, or pick your Team in Xcode in step 3):

```xcconfig
FASTCULLI_BUNDLE_ID = com.yourname.fastculli
// DEVELOPMENT_TEAM = YOUR_TEAM_ID
```

Generate the Xcode project and open it:

```bash
xcodegen generate
open FastCulli.xcodeproj
```

### 2. Sign In to Xcode

1. In Xcode, open **Settings → Accounts → +** and sign in with your Apple ID.
2. Select the **FastCulli** target → **Signing & Capabilities**.
3. Ensure **Automatically manage signing** is checked and select your Team (`Your Name (Personal Team)` or your paid team).

### 3. Run on iPhone or iPad

1. Connect your iPhone or iPad via USB (or pair it over Wi-Fi via **Window → Devices and Simulators → Connect via network**), unlock it, and tap **Trust**.
2. Select your device in Xcode's run-destination bar and press **⌘R**.
3. On a free Personal Team, the first launch shows *"Untrusted Developer"*. On your device, go to **Settings → General → VPN & Device Management → [Your Apple ID] → Trust**, then press **⌘R** again.

---

## First Run

FastCulli starts with a short Welcome Guide:

- **Local Apple Photos mode (no server required):** Grant Photo Library access and start culling your months or cleaning up your Screenshots right away.
- **Optional Immich mode:** Choose **Connect Immich** during onboarding (or later in **Settings → Immich Server**) and enter your Immich server URL (`https://…` or local LAN/Tailscale `http://…`) plus an API key created with **`asset.read`, `asset.view`, `asset.update`, `asset.statistics`** — and **without** `asset.delete`. FastCulli never deletes, trashes, archives, uploads, or modifies albums on your Immich server.

---

## Free Personal Team Limits Worth Knowing

- **7-day renewal:** Re-run with **⌘R** once a week; your culling state survives intact.
- **3-app limit:** Apple allows up to three free-signed apps installed on a device at once.
- **Paid team / TestFlight:** Switching to a paid Apple Developer Team or installing via TestFlight requires zero code changes.
