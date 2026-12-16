# Signing Glance on a personal Mac

Use the [quick start](../README.md#quick-start) to create your local configuration. The desktop app and the WidgetKit extension need the same Apple Development team and access to the same sandboxed App Group. Ad hoc signing can check compilation but does not establish that the installed widget can read the app’s data.

## What was verified

The app and extension were signed using a free Apple Personal Team on Apple silicon with macOS 27.3 and Xcode 27.3. The installed app registered one WidgetKit extension with Xcode closed. The actual timeline provider received successive demo generations written by the host. A separate signed probe exercised Keychain operations using synthetic values and received a local OAuth callback.

The installed host and widget had matching team signatures and App Sandbox entitlements. Only the host had incoming and outgoing network entitlements. Neither product contained an embedded provisioning profile. The macOS-specific group uses the form `<TeamID>.<host-bundle-id>.shared`. It is separate from Keychain access. See [Apple’s App Group guidance](https://developer.apple.com/documentation/xcode/accessing-app-group-containers).

This is a personal installation path. Other teams, OS versions, notarization and distribution to other Macs need separate verification.

## Check an installation

The verifier checks the effective signatures, group, names, bundle relationship, network capabilities and any embedded profile expiry. It also rejects a Google client configuration inside the widget.

```sh
app="$HOME/Applications/Glance.app"
widget="$app/Contents/PlugIns/GlanceWidget.appex"
scripts/verify-signing "$app"
pluginkit -mAvvv -i "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$widget/Contents/Info.plist")"
```

Check that the registered path belongs to the installed app. PlugInKit output contains local identifiers. Redact paths, team IDs and account information before sharing diagnostic output.

If the gallery omits Glance, close any development build, open the installed copy and check the Widgets controls in System Settings. If an older extension is still running after an update, quit the companion, rebuild, and run `scripts/install --restart-widget`. The installer checks the old executable path and leaves other widgets and system services alone.

## Check the shared snapshot

In a demo installation, open Diagnostics and note the demo marker. Choose **Refresh now** and compare the marker with the following filtered log. The extension emits this message only for a demo snapshot read outside gallery preview.

```sh
/usr/bin/log show --last 10m --style compact --predicate 'subsystem == "Glance" AND category == "DemoProof" AND process == "GlanceWidget"'
```

A new marker proves the provider read the shared file. WidgetKit controls when the desktop redraws.

## Renewal and follow-up

The certificate has its own expiration date. If it expires, renew it under the same team in Xcode. Renew a provisioning profile if your setup requires one. Rebuild and install using the same identifiers. The [Apple free-account limits](https://developer.apple.com/help/account/basics/about-your-developer-account) and [Google testing-grant expiration](https://support.google.com/cloud/answer/15549945?hl=en) are independent.

After the first seven full days, check the original installation before rebuilding. Reopen Glance with Xcode closed, verify the signatures and try a refresh. Repeat after a planned restart. Check Google authorization separately if the widgets work but events stop updating.
