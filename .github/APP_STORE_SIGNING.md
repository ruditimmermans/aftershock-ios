# App Store Connect & TestFlight CI Setup

This repository includes [`.github/workflows/deploy-testflight.yml`](workflows/deploy-testflight.yml) to build, sign, validate, and upload **AfterShock iOS** to **App Store Connect / TestFlight** on `macos-26-intel` (Xcode 26+), while keeping [`.github/workflows/build-ipa.yml`](workflows/build-ipa.yml) and `apps.json` on the unsigned BariStore / AltStore release flow.

---

## 1. Apple Developer & App Store Connect Prerequisites

1. **Register your App ID** in [Apple Developer Identifiers](https://developer.apple.com/account/resources/identifiers/list):
   - Use your own reverse-DNS Bundle ID (for example `com.ruditimmermans.aftershock`) unless you own `com.asvcorp.Aftershock` on your team (`QWG5Q7F53Q`).
   - Enable **Background Modes** if prompted, or leave default capabilities (`Info.plist` already declares `BGTaskSchedulerPermittedIdentifiers`, `UIBackgroundModes: fetch`, and `NSLocalNetworkUsageDescription`).
2. **Create the app record** in [App Store Connect](https://appstoreconnect.apple.com/apps) (**Apps → `+` → New App → iOS**) matching that Bundle ID.
3. **Create an App Store Connect API Key** in **App Store Connect → Users and Access → Integrations → Team Keys**:
   - Choose **Admin** access for automatic cloud signing and automatic App Store provisioning profile updates (or **App Manager** if you provide your own `.p12` + `.mobileprovision`).
   - Download `AuthKey_<KEY_ID>.p8` (Apple only lets you download it once) and note the **Key ID** and **Issuer ID**.
4. *(Optional, depending on signing mode)* **Create an Apple Distribution `.p12` certificate**:
   - In **Apple Developer → Certificates → `+` → Apple Distribution**, create and download the certificate, double-click to import into macOS **Keychain Access**, then export the certificate + private key as `distribution.p12`.
   - If you prefer **manual signing**, also create an **App Store Connect Distribution** provisioning profile (`.mobileprovision`) for your Bundle ID.

---

## 2. Configure GitHub Repository Secrets & Variables

Go to **Settings → Secrets and variables → Actions** in `ruditimmermans/aftershock-ios`:

### Required for TestFlight / App Store Connect

| Name | Type | Description |
| --- | --- | --- |
| `APP_STORE_CONNECT_API_KEY_ID` | Secret or Variable | 10-character Key ID (e.g. `AB12CD34EF`) |
| `APP_STORE_CONNECT_ISSUER_ID` | Secret or Variable | UUID Issuer ID from App Store Connect |
| `APP_STORE_CONNECT_PRIVATE_KEY_BASE64` | Secret | Base64-encoded (or raw PEM) contents of `AuthKey_<KEY_ID>.p8` |

### Signing & Identity Overrides

| Name | Type | When needed |
| --- | --- | --- |
| `IOS_CERTIFICATE_BASE64` | Secret | Base64-encoded Apple Distribution `.p12` (required for manual `.mobileprovision`, or recommended with App Manager API keys; optional with Admin Cloud Signing) |
| `IOS_CERTIFICATE_PASSWORD` | Secret | Password used when exporting `.p12` |
| `IOS_PROVISIONING_PROFILE_BASE64` | Secret | Optional Base64-encoded App Store `.mobileprovision` (if set, switches CI to manual signing; if omitted, CI uses Xcode automatic signing with your ASC API key) |
| `IOS_BUNDLE_ID` | Variable or Secret | Optional override for `PRODUCT_BUNDLE_IDENTIFIER` (defaults to profile Bundle ID or `com.asvcorp.Aftershock`) |
| `APPLE_TEAM_ID` | Variable or Secret | Optional 10-char Apple Team ID override (defaults to profile Team ID, `.p12` `OU`, or `QWG5Q7F53Q`) |

### Helper commands to encode secrets

On macOS:

```bash
base64 -i AuthKey_XXXXXXXXXX.p8 | pbcopy
base64 -i distribution.p12 | pbcopy
base64 -i Aftershock_AppStore.mobileprovision | pbcopy
```

On Linux:

```bash
base64 -w0 AuthKey_XXXXXXXXXX.p8
base64 -w0 distribution.p12
base64 -w0 Aftershock_AppStore.mobileprovision
```

Or set them directly with the GitHub CLI:

```bash
gh secret set APP_STORE_CONNECT_API_KEY_ID --body "<KEY_ID>"
gh secret set APP_STORE_CONNECT_ISSUER_ID --body "<ISSUER_ID>"
base64 -w0 AuthKey_XXXXXXXXXX.p8 | gh secret set APP_STORE_CONNECT_PRIVATE_KEY_BASE64
base64 -w0 distribution.p12 | gh secret set IOS_CERTIFICATE_BASE64
gh secret set IOS_CERTIFICATE_PASSWORD --body "<P12_PASSWORD>"
gh variable set IOS_BUNDLE_ID --body "<YOUR_BUNDLE_ID>"
gh variable set APPLE_TEAM_ID --body "<YOUR_TEAM_ID>"
```

---

## 3. Running a TestFlight / App Store Build

- **Manual trigger (GitHub UI)**: **Actions → Deploy to App Store / TestFlight → Run workflow**.
  - `upload_to_testflight` defaults to `true`. Set it to `false` if you only want to produce and inspect the signed `.ipa` artifact (`Aftershock-<version>-<build>-appstore.ipa`).
  - `auto_increment_build_number` defaults to `true`, setting `CFBundleVersion` to `<plist_build>.<github_run_number>` (e.g. `20.1`, `20.2`) so repeated TestFlight uploads never fail with duplicate build numbers.
- **Manual trigger (CLI)**:
  ```bash
  gh workflow run deploy-testflight.yml
  ```
- **Tag push (`v*`)**:
  - Pushing a `v*` tag triggers both `build-ipa.yml` (unsigned BariStore IPA + GitHub Release + `apps.json`) and `deploy-testflight.yml` (signed App Store IPA + TestFlight upload once Apple secrets are configured).
