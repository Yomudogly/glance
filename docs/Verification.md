# Glance verification

Glance targets macOS 14 and later. The native checks below were performed on Apple silicon with macOS 27.3, Xcode 27.3 and Swift 6.4.4 in Swift 6 language mode. Other macOS versions and Intel hardware have not been verified.

## Reproduce the checks

Run the first three commands from a fresh checkout with full Xcode installed. They need neither a live Google account nor a signing identity.

```sh
swift test --package-path Packages/CalendarCore
swift run --package-path Packages/CalendarCore RenderSamples .build/previews
scripts/build clean build CODE_SIGNING_ALLOWED=NO
```

After [configuring signing](../README.md#2-configure-apple-signing), use the shared scheme to test and install.

```sh
scripts/build test
scripts/build analyze
scripts/build clean build
scripts/verify-signing
scripts/test-install
scripts/install --restart-widget
```

The package and Xcode plan exercise the same 96 tests. The installer test uses disposable directories to check a clean install, an update, migration from Dayview, a name collision, and rollback after failure.

## Test coverage

| Area | Evidence |
| --- | --- |
| Authentication | A local HTTP callback with synthetic Google responses covers PKCE, host and state validation, cancellation, timeout and scope denial. Tests cover grant rotation, duplicate logins, removal during refresh and simulated Keychain locks. |
| Calendar and Tasks | Synthetic HTTP responses cover pagination, empty pages, changed or deleted items, recurrence exceptions, retries, cooldowns, and partial source failures. The signed app also completed live read-only sync for Calendar and Tasks. |
| Calendar math | Fixed-clock tests cover spring and autumn daylight saving changes, travel, leap days, six-week grids, all-day ranges, overnight meetings and midnight rollover. |
| Actions | Tests cover canonical dates, opaque item IDs, invalid schemes, spoofed provider domains, stale or replaced rooms and disabled sources. No automated test opens a real meeting. |
| Privacy and storage | Tests check redacted snapshots, old links after privacy changes, corrupt or oversized files, incomplete writes, simulated disk exhaustion and delayed responses after removal. |
| Layout | Synthetic renders cover light and dark modes, long multilingual titles, narrow layouts, empty and stale states, selection, tasks, and overflow. A bitmap regression checks the agenda area and headers with App Intent buttons. |
| Native integration | A signed build passed [the shared storage check](Signing.md#check-the-shared-snapshot). The app and widget retained their identifiers through the Glance rename. The installed app kept existing widget placements, login preferences and Google access. |

## Visual examples

| Small | Medium | Large |
| --- | --- | --- |
| ![One upcoming task](screenshots/small-task-only.png) | ![Calendar and task cards](screenshots/medium-tasks.png) | ![Grouped agenda](screenshots/large-desktop.png) |

[Selected date](screenshots/medium-selected.png) · [No items](screenshots/medium-selected-empty.png) · [Tomorrow](screenshots/medium-tomorrow.png) · [Right to left](screenshots/large-compact-rtl.png) · [Stale data](screenshots/medium-stale.png)

These are fictional schedules rendered through SwiftUI. They show the content layout. WidgetKit’s desktop renderer may apply its own margins, tint and redraw schedule. A previous countdown layout passed preview tests but disrupted the desktop agenda. Limiting the timer width restored the medium widget on the desktop. Check a timed meeting as well as a task-only day when changing the cards.

## Device checks still worth running

- Add each size from Edit Widgets and Notification Center. Check a busy day, the highlighted date, outlined today, and the return arrow. The updated small and large designs were checked in the app and synthetic previews. Their desktop presentation still needs a visual check.
- Try VoiceOver, reduced transparency, increased contrast, alternate tint and both clock formats. Verify event and Join controls separately, including an expired meeting and a previously visible action after hiding details.
- Try a second permitted account, sign out of the browser, and repeat with another default browser. Check organizational restrictions and revoked grants using test identities.
- Check quiet startup after a planned reboot, extended offline use, physical wake, and the [day-eight signing check](Signing.md#renewal-and-follow-up).
- Use a disposable event to measure edit and cancellation latency. Record the time of the change in Google Calendar, the next successful fetch, and the first visible widget redraw separately. Glance does not modify events or promise instant updates.
