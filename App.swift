import AppKit
import Carbon.HIToolbox
import SwiftUI

@main
enum Main {
  static func main() {
    MainActor.assumeIsolated {
      let app = NSApplication.shared
      let delegate = AppDelegate()
      app.delegate = delegate
      app.setActivationPolicy(.accessory)
      app.run()
    }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
  static private(set) var shared: AppDelegate!
  private var captions: CaptionController!
  private var statusItem: NSStatusItem!
  private let menu = NSMenu()
  private var toggleItem: NSMenuItem!
  private var statusLine: NSMenuItem!
  private var clickThroughItem: NSMenuItem!
  private var settingsWindow: NSWindow?
  private var hotKey: EventHotKeyRef?
  private var logHandle: FileHandle?

  func applicationDidFinishLaunching(_ note: Notification) {
    Self.shared = self
    captions = CaptionController()
    captions.onChange = { [weak self] in self?.updateMenu() }

    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    toggleItem = NSMenuItem(title: "Start Captions", action: #selector(toggle), keyEquivalent: "c")
    toggleItem.keyEquivalentModifierMask = [.option, .shift]
    statusLine = NSMenuItem(title: "Off", action: nil, keyEquivalent: "")
    statusLine.isEnabled = false
    clickThroughItem = NSMenuItem(title: "Click-Through", action: #selector(toggleClickThrough), keyEquivalent: "")
    menu.addItem(toggleItem)
    menu.addItem(statusLine)
    menu.addItem(.separator())
    menu.addItem(clickThroughItem)
    menu.addItem(NSMenuItem(title: "Reset Position", action: #selector(resetPosition), keyEquivalent: ""))
    menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
    menu.addItem(.separator())
    menu.addItem(NSMenuItem(title: "Quit Captioner", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    menu.delegate = self
    statusItem.menu = menu
    updateMenu()

    registerHotKey()
    applyTestOptions()
    captions.start()
  }

  func applicationWillTerminate(_ note: Notification) { captions.stop() }

  // MARK: Menu

  func menuWillOpen(_ menu: NSMenu) { updateMenu() }

  private func updateMenu() {
    guard let captions else { return }
    toggleItem.title = captions.running ? "Stop Captions" : "Start Captions"
    statusLine.title = captions.statusText
    clickThroughItem.state = captions.prefs.clickThrough ? .on : .off
    let symbol = captions.running ? "captions.bubble.fill" : "captions.bubble"
    statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Captioner")
  }

  @objc func toggle() { captions.toggle() }
  @objc private func toggleClickThrough() { captions.prefs.clickThrough.toggle(); updateMenu() }
  @objc private func resetPosition() { captions.resetPosition() }

  @objc private func openSettings() {
    if settingsWindow == nil {
      let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(prefs: captions.prefs, captions: captions)))
      w.title = "Captioner Settings"
      w.styleMask = [.titled, .closable, .miniaturizable]
      w.isReleasedWhenClosed = false
      w.delegate = self
      w.center()
      settingsWindow = w
    }
    captions.settingsOpen = true
    NSApp.activate(ignoringOtherApps: true)
    settingsWindow?.makeKeyAndOrderFront(nil)
  }

  func windowWillClose(_ note: Notification) {
    if (note.object as? NSWindow) === settingsWindow { captions.settingsOpen = false }
  }

  // MARK: Global shortcut ⌥⇧C

  private func registerHotKey() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
      DispatchQueue.main.async { MainActor.assumeIsolated { AppDelegate.shared.toggle() } }
      return noErr
    }, 1, &spec, nil, nil)
    let id = EventHotKeyID(signature: OSType(0x4341_5054), id: 1)  // 'CAPT'
    RegisterEventHotKey(UInt32(kVK_ANSI_C), UInt32(optionKey | shiftKey), id, GetApplicationEventTarget(), 0, &hotKey)
  }

  // MARK: Test hooks (unused in normal runs)
  //   --test-pid <pid>   caption only that process, muted, instead of all audio
  //   --log <file>       write recognizer results with timing
  //   --snapshot <dir>   save the caption window as PNG once a second

  private func applyTestOptions() {
    let args = CommandLine.arguments
    func value(_ flag: String) -> String? {
      guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
      return args[i + 1]
    }
    if let pid = value("--test-pid").flatMap(Int32.init) { captions.testProcesses = [pid] }
    if let path = value("--log") {
      FileManager.default.createFile(atPath: path, contents: nil)
      logHandle = FileHandle(forWritingAtPath: path)
      let start = CACurrentMediaTime()
      captions.log = { [weak self] line in
        let stamp = String(format: "%7.3f ", CACurrentMediaTime() - start)
        self?.logHandle?.write((stamp + line + "\n").data(using: .utf8)!)
      }
    }
    if let dir = value("--snapshot") {
      var n = 0
      Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          n += 1
          self?.captions.snapshot(to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "cap-%03d.png", n)))
        }
      }
    }
  }
}
