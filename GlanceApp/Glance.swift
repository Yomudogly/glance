import AppKit
import CalendarCore
import Carbon.HIToolbox
import SwiftUI

@main
@MainActor
final class Glance: NSObject, NSApplicationDelegate, NSPopoverDelegate {
  private let model = AppModel()
  private var status: NSStatusItem?
  private let popover = NSPopover()
  private var openedWithPointer = false
  private var settings: NSWindow?
  private var receivedURL = false
  private var loginLaunch = false

  static func main() {
    let app = NSApplication.shared
    let delegate = Glance()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    model.show = { [weak self] in self?.show($0) }
    model.updateMenu = { [weak self] in self?.updateStatus() }
    let menu = NSMenu()
    let appItem = menu.addItem(withTitle: "Glance", action: nil, keyEquivalent: "")
    let submenu = NSMenu(title: "Glance")
    submenu.addItem(withTitle: "Show Agenda", action: #selector(toggleMenu), keyEquivalent: "1")
      .target = self
    submenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
      .target = self
    submenu.addItem(withTitle: "Quit Glance", action: #selector(quit), keyEquivalent: "q").target =
      self
    appItem.submenu = submenu
    let editItem = menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "")
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(
      withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = edit
    NSApp.mainMenu = menu
  }

  private var fromLogin: Bool {
    let event = NSAppleEventManager.shared().currentAppleEvent
    return event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
      == OSType(keyAELaunchedAsLogInItem)
      || event?.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem)) != nil
  }

  func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
    loginLaunch = fromLogin
    return false
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    popover.behavior = .transient
    popover.delegate = self
    let agenda = NSHostingController(rootView: MenuAgenda(model: model))
    agenda.sizingOptions = [.preferredContentSize]
    popover.contentViewController = agenda
    let center = NotificationCenter.default
    for name in [
      Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged,
    ] {
      center.addObserver(self, selector: #selector(clockChanged), name: name, object: nil)
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(woke),
      name: NSWorkspace.didWakeNotification, object: nil)
    Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.updateStatus() }
    }.tolerance = 3
    model.start()
    // Launch Services delivers open-URL Apple events before the normal launch completes.
    guard !receivedURL, !loginLaunch, !fromLogin else { return }
    show(.setup)
  }

  func application(_ sender: NSApplication, open urls: [URL]) {
    receivedURL = true
    for url in urls {
      if let route = Route(url) { model.open(route) }
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show(settings == nil ? .setup : model.page)
    return true
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    model.resume()
  }

  @objc private func clockChanged() {
    model.resume(.time)
    updateStatus()
  }
  @objc private func woke() {
    model.resume()
    updateStatus()
  }
  @objc private func quit() { model.quit() }
  @objc private func openSettings() { show(.general) }

  private func show(_ page: SectionPage) {
    popover.performClose(nil)
    if settings == nil {
      let window = NSWindow(
        contentViewController: NSHostingController(rootView: SettingsView(model: model)))
      window.title = "Glance"
      window.setContentSize(NSSize(width: 760, height: 580))
      window.styleMask.insert(.resizable)
      window.isReleasedWhenClosed = false
      window.center()
      // Preserve the user's window placement across the rename.
      window.setFrameAutosaveName("DayviewSettings")
      settings = window
    }
    model.page = page
    settings?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  private func updateStatus() {
    let prefs = model.preferences
    guard prefs.showMenu else {
      if let status { NSStatusBar.system.removeStatusItem(status) }
      status = nil
      return
    }
    if status == nil {
      status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
      let image = NSImage(systemSymbolName: "calendar", accessibilityDescription: "Glance")
      image?.isTemplate = true
      status?.button?.image = image
      status?.button?.imagePosition = .imageLeading
      status?.button?.target = self
      status?.button?.action = #selector(toggleMenu)
      status?.button?.toolTip = "Glance"
    }
    let date = Date()
    var title = model.snapshot.demo ? " Demo" : ""
    if prefs.countdown && !prefs.hideCountdown && !prefs.privacy,
      let item = model.snapshot.agenda(at: date).items.first(where: {
        !$0.allDay && !$0.ongoing && !$0.row.declined && $0.row.color != nil
      })
    {
      let minutes = Int(ceil(item.start.timeIntervalSince(date) / 60))
      title += minutes < 60 ? " \(minutes)m" : " \(minutes / 60)h \(minutes % 60)m"
    }
    status?.button?.title = title
  }

  @objc private func toggleMenu() {
    guard let button = status?.button else {
      show(.setup)
      return
    }
    if popover.isShown {
      popover.performClose(nil)
      return
    }
    model.resume()
    openedWithPointer = NSApp.currentEvent?.type != .keyDown
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    clearInitialMouseFocus()
  }

  func popoverDidShow(_ notification: Notification) {
    // AppKit may assign a key view at the end of presentation, including on reopen.
    clearInitialMouseFocus()
  }

  private func clearInitialMouseFocus() {
    guard openedWithPointer else { return }
    popover.contentViewController?.view.window?.makeFirstResponder(nil)
  }
}
