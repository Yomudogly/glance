<p align="center">
  <img src="docs/assets/glance.png" width="100%" alt="Glance for macOS. A small date widget, an interactive month with event cards, and a large agenda with Google Tasks and a Join button.">
</p>

<h1 align="center">Glance</h1>
<p align="center">
  <strong>Google Calendar and Google Tasks on your Mac desktop.</strong><br>
  Check what’s next, pick a day, or join a meeting without hunting for a browser tab.
</p>

<p align="center">
  <a href="#choose-a-widget">Widgets</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#connect-google">Google setup</a> ·
  <a href="#privacy-and-security">Privacy</a> ·
  <a href="#development">Development</a> ·
  <a href="#troubleshooting">Troubleshooting</a>
</p>

Glance pairs a native **WidgetKit** extension with a small **SwiftUI** menu bar app. The app reads your selected calendars, keeps an agenda on your Mac, and sends the widget just enough information to draw it. Your default browser handles Google Calendar, Meet, and Zoom.

- **Read-only Google access.** Browse personal and shared calendars, with optional tasks from all your lists.
- **One click to join.** A separate **Join** action appears for supported meetings starting within ten minutes and stays available until they end.
- **Room for privacy.** Replace details with **Busy**, hide the menu bar countdown, or keep locations off.
- **Local operation.** No hosted backend, analytics, or third-party Swift packages. Try the app with sample data before connecting an account.

## Choose a widget

<table>
  <tr>
    <td width="36%" align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/small-desktop.png">
        <img src="docs/screenshots/small-light.png" width="164" alt="Small widget with today's date and one upcoming meeting">
      </picture>
    </td>
    <td>
      <strong>Small · What’s next?</strong>
      <p>Today’s date and one item. Glance checks today before looking ahead. Within each day, a current or upcoming meeting comes first, followed by a dated task or an all-day event.</p>
      <a href="docs/screenshots/small-task-only.png">Task example</a>
    </td>
  </tr>
  <tr>
    <td align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/medium-selected.png">
        <img src="docs/screenshots/medium-tasks.png" width="344" alt="Medium widget with a month grid beside Google Calendar and Tasks cards">
      </picture>
    </td>
    <td>
      <strong>Medium · Explore a date</strong>
      <p>Select a day to see its full schedule, including earlier events. Click the highlighted date to open it on the web. Click outlined today or the return arrow to restore Today and Tomorrow.</p>
      <a href="docs/screenshots/medium-tomorrow.png">Tomorrow example</a>
    </td>
  </tr>
  <tr>
    <td align="center">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/large-desktop.png">
        <img src="docs/screenshots/large-tasks.png" width="280" alt="Large widget with a dated agenda, tasks, meeting actions, and an Event shortcut">
      </picture>
    </td>
    <td>
      <strong>Large · See the week ahead</strong>
      <p>Scan events and tasks grouped by day. Day headings open Google Calendar. When the list fills up, the overflow link shows how many items remain.</p>
      <p>Small and large look ahead seven local calendar days, counting today. Each occurrence appears once, even when it crosses midnight.</p>
      <a href="docs/screenshots/large-compact-rtl.png">Right-to-left example</a>
    </td>
  </tr>
</table>

The [preview gallery](docs/screenshots) uses fictional events and tasks rendered with the same SwiftUI views as the extension. Desktop tint, margins, and refresh timing depend on macOS.

## Quick start

Glance is distributed as source for personal installation. You can run the tests and render previews without Google credentials or an Apple signing identity. A desktop widget needs a signed app and extension.

| Requirement | What you need |
| --- | --- |
| Mac | macOS 14 Sonoma or later as the deployment target. Tested on Apple silicon with macOS 27.3. |
| Build tools | Full Xcode with a Swift 6 toolchain, command-line tools, and Python 3 for the signing check. |
| Desktop install | An Apple Development certificate and its private key. A free Personal Team worked in the [tested setup](docs/Signing.md). |
| Live sync | Your own Google Cloud project and a Desktop OAuth client. Skip this for demo mode. |

### 1. Get the source

```sh
git clone https://github.com/Yomudogly/glance.git
cd glance
```

<details>
<summary><strong>Try the tests and visual previews without signing in</strong></summary>

Run from the repository root on a Mac with Xcode installed.

```sh
swift test --package-path Packages/CalendarCore
swift run --package-path Packages/CalendarCore RenderSamples .build/previews
open .build/previews
```

To compile both native targets without signing, run `scripts/build clean build CODE_SIGNING_ALLOWED=NO`. Use the signed steps below for installation.

</details>

### 2. Configure Apple signing

In **Xcode → Settings → Accounts**, select your Apple account and team. Under **Manage Certificates**, create an Apple Development certificate if you need one.

```sh
security find-identity -v -p codesigning
cp -n Config/Local.example.xcconfig Config/Local.xcconfig
```

Edit the ignored `Config/Local.xcconfig` file. Set `DEVELOPMENT_TEAM` to your ten-character team ID and `DAYVIEW_ID` to a unique reverse-DNS identifier you control. The name in parentheses on the certificate can differ from your team ID. Keep both settings stable across updates.

<details>
<summary>Why does the setting still say DAYVIEW_ID?</summary>

Glance was originally called Dayview. Its bundle IDs, shared container, Keychain service, widget kind, and private URL scheme retain their earlier identifiers so existing installations keep working. If you already installed Dayview, keep your existing local config and quit the old app before installing Glance.

</details>

### 3. Build and install

```sh
scripts/build clean build
scripts/verify-signing
scripts/install --restart-widget
```

The installer checks both signatures, copies the app to `~/Applications/Glance.app`, and opens it. It refuses a mismatched app or signing team. You can also open [Glance.xcodeproj](Glance.xcodeproj) in Xcode and select the shared **Glance** scheme.

### 4. Put Glance on the desktop

1. Choose **Try demo** for a local sample schedule, or [connect Google](#connect-google) for live data.
2. Control-click the desktop and choose **Edit Widgets**.
3. Search for **Glance**, choose a size, and add it. You can also use Notification Center.
4. In **General**, turn on **Launch Glance at login** if you want automatic startup.

Close the window when you’re done. **Keep Glance running in the menu bar for live updates.** If you hide its icon, reopen Glance from Applications to reach Settings or Quit.

## Connect Google

> [!IMPORTANT]
> Use a dedicated **Desktop app** OAuth client. Keep the downloaded JSON and your configured app bundle private. The build embeds a copy in the host app. Never attach a configured build, credentials, or a real schedule to an issue or release.

### Configure the project

1. Create a dedicated project in [Google Cloud Console](https://console.cloud.google.com/). Enable **Google Calendar API**. Enable **Google Tasks API** only if you plan to show tasks.
2. Open **Google Auth Platform** and configure branding, audience, and data access. Choose the audience carefully. Google documents the [available options and restrictions](https://support.google.com/cloud/answer/15549945?hl=en).
3. Under **Clients**, create a **Desktop app** client and download its JSON. See the [placeholder file](Config/GoogleClient.example) for the expected structure.
4. Save the download as `Config/GoogleClient.json`, then quit Glance and rebuild.

```sh
chmod 600 Config/GoogleClient.json
scripts/build build
scripts/install --restart-widget
```

| Audience | Best fit | What to expect |
| --- | --- | --- |
| Personal, where offered | One Google login, including shared calendars | Only the creator can sign in. This project choice is permanent. |
| External / Testing | Trying several Google logins | Add each test user. Calendar grants typically expire after seven days. |
| Internal | A managed Workspace organization | Your administrator can restrict access. |

### Grant only the permissions you need

| Scope | Purpose |
| --- | --- |
| `openid` and `email` | Identify the connected account and display its email address. |
| `https://www.googleapis.com/auth/calendar.calendarlist.readonly` | List calendars, access roles, and colors. |
| `https://www.googleapis.com/auth/calendar.events.readonly` | Read event times, titles, responses, and meeting information. |
| `https://www.googleapis.com/auth/tasks.readonly` | Optional. Read task lists and unfinished tasks. |

Choose **Connect Google** in Glance and finish consent in your browser. Only the primary readable calendar is selected initially. Use **Calendars** to choose others. Your Google grant can cover more calendars than you select for sync.

**For Tasks**, add the optional scope under Data Access and choose **Calendars → Connect Google Tasks**. Use the same Google account. Tasks appear on their scheduled day, or on a full deadline date if no scheduled day exists. Google’s [Tasks API](https://developers.google.com/workspace/tasks/reference/rest/v1/tasks) omits the scheduled time, so Glance never invents one. **Stop syncing tasks** clears local tasks and leaves Calendar connected.

## Everyday controls

| Action | Result |
| --- | --- |
| Click an event | Open that occurrence using the original Google event link. |
| Click a task | Open Google Calendar’s day view for its date. |
| Select **Join** | Open a supported Google Meet or Zoom link. The browser or meeting host may still ask for confirmation. |
| Select **+ Event** | Open an unsaved Google Calendar draft in the browser. Glance never saves it. |
| Select **Refresh now** | Request a sync. Server cooldowns and WidgetKit’s redraw schedule still apply. |

With Glance active, press <kbd>⌘</kbd> <kbd>1</kbd> for the agenda, <kbd>⌘</kbd> <kbd>,</kbd> for Settings, or <kbd>⌘</kbd> <kbd>Q</kbd> to quit. In **Display**, choose a time format and adjust all-day events, invitations, and locations.

## Privacy and security

The companion handles Google sign-in and networking. The widget reads a local, sanitized snapshot. Its signed extension has no network entitlements.

- **Credentials** live in the app’s Keychain service. Access tokens stay in memory. The [Desktop OAuth flow](https://developers.google.com/identity/protocols/oauth2/native-app) uses PKCE and a short-lived loopback listener.
- **Meeting URLs** stay in the app’s private action index. The widget gets opaque identifiers. Glance checks the current record and destination again when you click.
- **Privacy mode** replaces details with **Busy** and removes per-item actions. Private and confidential events are redacted by default. Locations are opt-in. Previously drawn widgets can remain visible briefly.
- **Local storage** uses sandboxed files with owner-only permissions. Glance does not independently encrypt the event cache.

### When the schedule gets old

Glance checks for changes roughly every ten minutes while the Mac is awake and online. Closing Settings keeps sync active. Quitting the app stops new fetches. WidgetKit can still advance through cached entries.

| Last successful update | Widget behavior |
| --- | --- |
| Fresh | Eligible meetings offer Join from ten minutes before the start until the meeting ends. |
| Fetch failed or 30 minutes old | Affected sources show stale information and lose Join. Healthy sources continue independently. |
| 24 hours old, or coverage expired sooner | Affected details and actions expire. Open Glance to refresh. |

## Troubleshooting

<details>
<summary><strong>Glance is missing from Edit Widgets</strong></summary>

Launch the installed app once, then check **Diagnostics → Check widget placement**. Confirm you’re running the copy in `~/Applications`. Quit any development copy and follow the [signing checks](docs/Signing.md). For a stale extension after an update, quit Glance and run `scripts/install --restart-widget` from the checkout. It targets only the previous extension belonging to this installation.

</details>

<details>
<summary><strong>Connect Google is unavailable or consent expired</strong></summary>

Check the client filename, the top-level `installed` object and the selected Cloud project. Rebuild after changing the file. Check the Calendar API, project audience and test-user list. Choose **Accounts → Reconnect** for the original account. If a managed account blocks access, contact its administrator. Unlock Keychain if prompted.

</details>

<details>
<summary><strong>Calendar opens under the wrong account</strong></summary>

Glance uses your default browser. Google sign-in inside the app and the browser’s active profile are independent. Switch accounts in Calendar. Glance does not put an email address or profile number into the browser shortcut.

</details>

<details>
<summary><strong>Events are missing or stale</strong></summary>

Check the selected calendars and invitation filters. Open **Diagnostics** for the last attempt, last complete sync, next planned refresh, widget count and error category. **Clear cache** removes cached rows and actions while retaining accounts and selections, then requests a fresh sync. Check free disk space and [API quotas](https://developers.google.com/workspace/calendar/api/guides/quotas) if errors persist.

</details>

<details>
<summary><strong>Update, disconnect or uninstall</strong></summary>

For updates, quit Glance, pull the current source, and repeat the build and install commands. Keep both local config files.

**Remove from this Mac** disconnects one account locally. **Revoke Google access** also requests remote revocation, which may affect other clients of the same Cloud project. If offline, check [Google Account connections](https://myaccount.google.com/connections) afterward.

Before uninstalling, choose **General → Remove all local data**. Confirm that startup is off and no removal is pending. Remove the desktop widget, quit, and move the app to Trash. Remove private client files and local builds separately. Deleting the bundle alone can leave Keychain entries.

</details>

## Development

The [Glance scheme](Glance.xcodeproj/xcshareddata/xcschemes/Glance.xcscheme) includes a [shared test plan](Glance.xctestplan). Run from the repository root.

```sh
swift test --package-path Packages/CalendarCore
scripts/build test
scripts/build analyze
scripts/test-install
```

| Component | Responsibility |
| --- | --- |
| [GlanceApp](GlanceApp) | AppKit lifecycle, menu bar, Settings, launch at login, browser handoff. |
| [GlanceWidget](GlanceWidget) | WidgetKit timelines and interactive date selection through App Intents. |
| [CalendarCore](Packages/CalendarCore/Sources/CalendarCore) | Civil dates, ranking, freshness, typed routes, and the snapshot format. |
| [DayviewServices](Packages/CalendarCore/Sources/DayviewServices) | Host-only OAuth, Calendar and Tasks transports, sync, private storage, and privacy filtering. |
| [DayviewUI](Packages/CalendarCore/Sources/DayviewUI) | Shared SwiftUI layouts used by the widgets and previews. |
| [Tests](Packages/CalendarCore/Tests) | Fixed clocks, synthetic HTTP responses, failure injection, and layout checks. |

The companion fetches the visible month plus boundary days, replaces each source only after successful pagination, and writes the private action index before publishing the shared snapshot. Date selection reads that snapshot locally. Medium widgets share a selection until local midnight. The app preview has its own selection.

See [verification and known limits](docs/Verification.md) for what was tested on a Mac and what still needs a device check.
