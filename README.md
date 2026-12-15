# Merche

> [!IMPORTANT]
> **Merche is an unofficial client for Mercedes me.** It is not affiliated with, sponsored by or endorsed by Mercedes-Benz.

My phone isn’t always within reach when I’m at my Mac, and I got tired of looking for it just to check on my car. So I reverse-engineered the Mercedes me API and built Merche for **macOS 14 or later**.

Check your vehicle’s range, compare fuel or electricity consumption with the reference average and explore telemetry over time. You can also open a read-only snapshot without an account.

[Screenshots](#screenshots) · [Build the app](#build-the-app) · [Linux](#linux-preview) · [Try the sample garage](#try-the-sample-garage) · [Connect an account](#connect-an-account) · [Privacy and local data](#privacy-and-local-data) · [Licence](#licence)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/overview-dark.png">
  <img src="docs/overview.png" alt="Merche main window with three vehicles in the sidebar and the Mercedes-AMG G 63 overview showing range, fuel level and consumption">
</picture>

*Simulated garage · [Light mode](docs/overview.png) · [Dark mode](docs/overview-dark.png)*

## Compatibility

Merche connects to Mercedes me services for the European (ECE) region. Live access depends on your account permissions, market, vehicle and active services.

Tests with a real account confirmed sign-in, session restoration, vehicle listing, consumption and a partial status update. Simultaneous accounts, streamed telemetry and remote commands have only been tested with simulated services.

> **Remote controls are experimental.** A connected account can send commands to a real vehicle. Use the sample garage to explore the app without sending commands.

## Build the app

Open [Merche.xcodeproj](Merche.xcodeproj) in Xcode, select the **Merche** scheme and **My Mac** destination, then press **⌘R**. The SwiftUI project uses local signing and only system frameworks and libraries. The build and tests have been verified with Xcode 26.3.

Build and open the Release app from the repository root.

```sh
xcodebuild -project Merche.xcodeproj -scheme Merche \
  -configuration Release -derivedDataPath DerivedData build

open DerivedData/Build/Products/Release/Merche.app
```

## Linux (preview)

A GTK 4 and libadwaita version for Linux shares the app's models, networking and translations with the Mac app. It has the same overview, vehicle controls, telemetry, history, map and settings.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/linux-overview-dark.png">
  <img src="docs/linux-overview.png" alt="Merche on Linux with three vehicles in the sidebar and the Mercedes-AMG G 63 overview showing the vehicle photo, quick controls, range, fuel level and consumption">
</picture>

*Simulated garage on Linux · [Light mode](docs/linux-overview.png) · [Dark mode](docs/linux-overview-dark.png)*

| Vehicle status | Received signals |
| :---: | :---: |
| [![EQE 350+ showing electric range, charge level, consumption and tyre pressures around a top view of the car](docs/linux-status.png)](docs/linux-status.png) | [![Telemetry with status indicators, charge comparison, battery history and received signals](docs/linux-telemetry.png)](docs/linux-telemetry.png) |
| **Remote controls** | **Adjust windows** |
| [![Controls for climate, charging, doors and windows](docs/linux-controls.png)](docs/linux-controls.png) | [![Window form with a slider for each window and the Mercedes me PIN](docs/linux-form.png)](docs/linux-form.png) |
| **Accounts** | |
| [![Two accounts sharing the same EQE in Accounts settings](docs/linux-accounts.png)](docs/linux-accounts.png) | |

Install Swift 6.3 or later from [swift.org](https://www.swift.org/install/linux/) and the development packages. On Fedora:

```sh
sudo dnf install libadwaita-devel webkitgtk6.0-devel libsoup3-devel glib-networking libsecret-devel \
  gdk-pixbuf2-devel libarchive-devel sqlite-devel openssl-devel libcurl-devel libuuid-devel libstdc++-static
```

On Ubuntu 24.04 or Debian, install `libadwaita-1-dev libwebkitgtk-6.0-dev libsoup-3.0-dev glib-networking libsecret-1-dev libgdk-pixbuf-2.0-dev libarchive-dev libsqlite3-dev libssl-dev`.

The live channel for telemetry and remote controls uses libsoup, because some distributions' libcurl, such as Ubuntu 24.04's, has no WebSocket support. glib-networking provides its TLS.

Build and open the app from the repository root. Pass a snapshot to open it directly.

```sh
swift build -c release
.build/release/merche "Tests/Sample Garage.json"
```

Merche signs in through a private WebKitGTK window and stores each account's tokens with the Secret Service (GNOME Keyring or KWallet). It keeps snapshots and history in `~/.local/share/Merche/` and cached images in `~/.cache/Merche/`. The interface language and the account's country follow your locale settings. The map shows OpenStreetMap tiles, fetched only while the map is on screen.

To explore the app without an account, open it with a simulated garage. It never contacts Mercedes me or uses your keyring.

```sh
MERCHE_DEMO=1 .build/release/merche
```

## Try the sample garage

Opening a snapshot pauses live connections and disables vehicle controls. Merche reopens its saved copy on launch until you close the file.

1. Choose **File → Import snapshot…** (⌘O) and open [Tests/Sample Garage.json](Tests/Sample%20Garage.json).
2. Select **EQ · DEMO** in the sidebar. In **Telemetry**, search for `soc` to check the battery level (72%).
3. Clear the search and expand **Vehicle status** to compare the four tyre pressures.
4. Switch to **G · DEMO** to see fuel consumption and a saved map position.

Choose **File → Close file** to return to your accounts or the sign-in screen.

## Screenshots

These screenshots use fictional accounts and synthetic readings. A simulated connection supplies the vehicle images, controls and history.

| Vehicle status | Received signals |
| :---: | :---: |
| [![EQE 350+ showing electric range, charge level, consumption and tyre pressures around a top view of the car](docs/status.png)](docs/status.png) | [![Telemetry from the sample garage with status indicators and individual readings](docs/telemetry.png)](docs/telemetry.png) |
| **Remote controls** | **Battery history** |
| [![Controls for climate, charging, doors, windows and location alerts](docs/controls.png)](docs/controls.png) | [![One hour of battery readings rising from 43% to 72% with an 80% charge limit](docs/history.png)](docs/history.png) |
| **Shared vehicles** | **Charging limit** |
| [![Two accounts sharing the same EQE in Accounts settings](docs/accounts.png)](docs/accounts.png) | [![Charging limit slider set to 80% for the EQE](docs/charge.png)](docs/charge.png) |

## Connect an account

Choose **Sign in with Mercedes me** and follow the prompts in the browser. Use only accounts and vehicles you have permission to access. If the service grants a refresh token, Merche renews the session automatically. Otherwise, sign in again when the session expires.

Open **Merche → Settings… → Accounts** (⌘,) to add another account, give it a local name, retry a connection or sign out. Click the info button beside an account to see its **Profile**, **Vehicles**, **Access** and **Agreements**. You can search agreements and open linked documents in your browser without changing your consent.

A vehicle shared by two accounts appears once. Use the selector beside its registration plate to choose the account for readings, images and commands. Merche remembers that choice and the last vehicle you selected on this Mac.

Under [**Settings → General**](docs/preferences.png), choose the theme, accent colour and language. The app supports English, Spanish, French, Portuguese, Catalan and German. **Automatic** follows the first supported language in your macOS preferences and falls back to Spanish.

### Default request identifiers

Open **Merche → Settings… → Advanced → Request identifiers** to review the values Merche sends to the service. These defaults apply to all accounts and can differ from the software versions installed on your Mac.

| Setting | Default value |
| --- | --- |
| App | `mycar-store-ece` |
| App version | `1.68.0` |
| Operating system | `android` |
| System version | `15` |
| SDK version | `4.10.0` |

Leave **User-Agent** blank to generate it automatically from these values. To reconnect with the defaults, choose **Restore defaults**, **Save** and then **Refresh** (⌘R).

## Explore a vehicle

### Overview

The map shows the last reported location and measurement time when available. Drag the vehicle photo horizontally to rotate it when multiple views are available. Click the info button beside the model for its VIN and FIN.

Consumption figures use the unit and period reported by the service. Hybrids can show fuel and electricity separately. A yellow line on the battery marks the reported charging limit.

**Vehicle status** shows tabs for tyres, windows, doors, roof and climate as readings become available. An orange dot flags a condition such as an open window or an unlocked door. Hover over a reading to locate it on the vehicle.

### Telemetry and history

In **Telemetry**, scroll to **Signals** to search by name, technical key, type or data source.

| View | What it shows |
| --- | --- |
| **Received** | Usable readings for the vehicle, including zero and `false`. Expand **Vehicle status** to see individual readings for each wheel, door or window. |
| **Full catalogue** | All known signals, even those the vehicle has yet to report. It also shows invalid or unavailable readings and new fields received from the service. |

If a signal arrives in both typed and **VEP** formats, you’ll see two readings for the same key. Use **Compare measurements** to switch between groups that share a unit. Small charts show up to 120 samples from the current connection.

**Telemetry → History** shows readings recorded on this Mac while connected. Choose a preset from one hour to 30 days, all recorded data or a custom date range. The timeline uses the time your Mac received each sample. Individual readings can carry an earlier measurement time. Choose **File → Local telemetry history…** to browse the archive offline.

### How fresh are the readings?

- **Saved status** means the app is still waiting for fresh readings.
- **Includes saved readings** means only some values have been updated.

Merche listens for live updates and requests a partial update every 15 minutes while a vehicle is selected. If the current session has no recent readings for that vehicle, Merche makes the first request after one second. **Partial status from query** identifies these readings. The vehicle and service determine when each measurement changes.

A partial update changes only the fields it contains. A full update replaces the corresponding data for that vehicle and source. Choose **Refresh** (⌘R) to reload the garage and reopen each account’s connection.

## Vehicle controls

Open **Controls** to see which actions your account can perform on the selected vehicle. The app hides actions with unsupported parameters.

Check the account and registration plate before confirming. Merche checks availability again before sending a command and cancels the request if you switch accounts or vehicles during that check. Some actions require your four-digit Mercedes me PIN. The app asks for it each time and keeps it out of Keychain, telemetry history and the request log.

- [**Adjust windows**](docs/adjust-windows.png) uses an opening percentage. **0%** closes a window. **Unchanged** leaves it out of the command.
- Saving a weekly departure profile replaces the entire schedule. Include every departure you want to keep.

When you see **PIN verified · Waiting for vehicle**, wait for **Execution confirmed** before treating the action as complete. If you see **No confirmation from vehicle**, check the vehicle’s state and the time of its latest reading before deciding whether to try again. Merche never resends a command automatically after reconnecting.

## Privacy and local data

Merche uses the macOS web authentication session for OAuth sign-in with PKCE. It stores each account’s tokens in macOS Keychain. Opening account details requests profile information, the account photo and agreements. The app keeps the profile and photo in memory.

Merche sends [request identifiers](#default-request-identifiers) and locale information with service requests.

Snapshots and history can contain vehicle identifiers, registration plates, timestamps and precise locations.

| Data | Path relative to `Library` in the app’s macOS sandbox |
| --- | --- |
| Latest garage, consumption and telemetry for each account | `Application Support/Merche/Instantaneas/` |
| Copy of the last imported snapshot | `Application Support/Merche/garaje.json` |
| Local telemetry history | `Application Support/Merche/telemetria.sqlite` |
| Cached vehicle images | `Caches/Merche/Imagenes/` |

Choosing **Sign out…** for an account closes its connection and removes its Keychain entry and saved snapshot. Other accounts, the imported file copy and local history remain on the Mac. Shared vehicles have one history across accounts. Only the account selected for each vehicle contributes new readings.

### Import your own snapshot

Use **File → Import snapshot…** to open a version 1 JSON file up to **32 MiB**. An invalid import leaves the previous garage intact. Imported readings stay separate from the history recorded through Mercedes me.

Minimal snapshot with one battery reading ([full example](Tests/Sample%20Garage.json))

```json
{
  "version": 1,
  "garage": {
    "assignedVehicles": [
      { "vin": "DEMO-EQE", "carline": "EQE 350+", "licensePlate": "EQ · DEMO" }
    ]
  },
  "consumptionByVehicle": {},
  "statusByVehicle": {
    "DEMO-EQE": {
      "soc": { "value": 72, "unit": "PERCENT", "metadata": { "status": "VALUE_SET" } }
    }
  }
}
```

The garage can contain `assignedVehicles`, `fleets[].bookedVehicles` or both. Key the consumption and status maps by VIN, falling back to FIN when the VIN is missing. Include the optional `vepByVehicle` map for VEP readings. Unknown keys and nested JSON values are preserved. Convert other formats, including Mercedes-Benz Privacy Centre exports, to this structure before importing them.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| Sign-in succeeds but the garage stays empty | Open **Settings → Accounts** and check the connection for that account. Choose **Retry** if it failed. Sign-in and vehicle access are separate steps. |
| A reading seems stale or missing | Check the measurement time and the source label. Look in **Full catalogue** for unavailable readings. A catalogue entry alone does not establish support for your vehicle. |
| Controls are offline | Close any imported file, check the selected account and choose **Refresh** (⌘R). |
| The app reports an incomplete sequence | Choose **Refresh** to reopen the connection. |

Enable **Settings → Advanced → Debug mode** to inspect a reading and expand **Raw data**, or open **Network requests** in the toolbar to check an HTTP status. Turn debug mode off again when finished.

**Keep diagnostics private.** The **Copy curl with credentials** action can put access tokens, refresh tokens or one-time authorisation codes on your clipboard. Never post those commands, PINs, personal snapshots or unredacted screenshots.

For a public bug report, include the app version and build, macOS version, steps to reproduce, expected and actual results, and any relevant HTTP status. Use the sample garage whenever possible.

## Development

The tests use synthetic data and simulated services, so you can run them without an account. Press **⌘U** in Xcode or run this command from the repository root.

```sh
xcodebuild -project Merche.xcodeproj -scheme Merche \
  -destination 'platform=macOS' -derivedDataPath DerivedData \
  -parallel-testing-enabled NO test
```

On Linux, `LANGUAGE=es swift test` runs the tests that don't depend on SwiftUI. The keychain tests need an unlocked Secret Service, and the tests that build GTK widgets need a display; without one they're skipped, unless `MERCHE_REQUIRE_DISPLAY` is set, as on CI.

The shared test scheme runs UI assertions in Spanish. To regenerate the Xcode project and `Info.plist` after changing [project.yml](project.yml), run `xcodegen generate` with XcodeGen installed.

The [telemetry schema](Merche/Schema.json) covers 273 typed vehicle attributes and 83 properties of a VEP attribute value. The [decoder](Merche/Telemetry.swift) preserves unknown fields in known messages as `campo_N`, where `N` is the Protobuf field number.

## Licence

Merche’s original source code, tests and documentation are licensed under the [GNU General Public License, version 3 only](LICENSE) (`GPL-3.0-only`).

**The licence excludes Mercedes-Benz logos, icons and artwork**, including those shown in the screenshots. See [NOTICE](NOTICE) for details and contact information.
