import AppKit
import Combine

// MARK: - Window

/// Borderless, transparent panel that floats over everything (full-screen
/// video included) without ever taking focus from the app you're watching.
final class CaptionPanel: NSPanel {
  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: 800, height: 100),
               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    level = .statusBar
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    animationBehavior = .none
  }
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

// MARK: - Drawing

final class CaptionView: NSView {
  var style = CaptionStyle() { didSet { needsDisplay = true } }
  private(set) var text = ""
  private var isPlaceholder = false
  private var hovering = false { didSet { needsDisplay = true } }
  private var resizing: (mouseX: CGFloat, width: CGFloat)?

  var onResize: ((CGFloat) -> Void)?  // new window width

  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  func update(text: String, placeholder: Bool) {
    guard text != self.text || placeholder != isPlaceholder else { return }
    self.text = text
    isPlaceholder = placeholder
    needsDisplay = true
  }

  static func font(for s: CaptionStyle) -> NSFont {
    let size = CGFloat(s.fontSize)
    var font: NSFont
    if s.fontFamily == CaptionStyle.systemFont {
      let weights: [Int: NSFont.Weight] = [5: .regular, 6: .medium, 8: .semibold, 9: .bold, 11: .heavy]
      font = .systemFont(ofSize: size, weight: weights[s.weight] ?? .semibold)
    } else {
      font = NSFontManager.shared.font(withFamily: s.fontFamily, traits: [], weight: s.weight, size: size)
        ?? .systemFont(ofSize: size, weight: .semibold)
    }
    if s.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
    return font
  }

  static func margin(_ s: CaptionStyle) -> CGFloat { ceil(s.fontSize * 0.3) }
  static func padX(_ s: CaptionStyle) -> CGFloat { ceil(s.fontSize * 0.5) }

  /// Window height that fits exactly `lines` lines.
  static func height(for s: CaptionStyle) -> CGFloat {
    let lineHeight = NSLayoutManager().defaultLineHeight(for: font(for: s))
    return ceil(lineHeight * CGFloat(s.lines) + margin(s) * 2)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard !text.isEmpty else { return }
    let s = style
    let font = Self.font(for: s)
    let margin = Self.margin(s), padX = Self.padX(s)

    let para = NSMutableParagraphStyle()
    para.alignment = s.align.ns
    para.lineBreakMode = .byWordWrapping
    let fg = s.textColor.ns.withAlphaComponent(isPlaceholder ? 0.7 : 1)
    let storage = NSTextStorage(string: text, attributes: [.font: font, .foregroundColor: fg, .paragraphStyle: para])
    let layout = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: max(40, bounds.width - padX * 2), height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    layout.ensureLayout(for: container)

    // Roll-up: only the last N lines are shown, newest at the bottom.
    var lines: [(rect: NSRect, glyphs: NSRange)] = []
    layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, range, _ in
      lines.append((rect, range))
    }
    let visible = Array(lines.suffix(s.lines))
    guard let first = visible.first, let last = visible.last else { return }
    let origin = NSPoint(x: padX, y: bounds.height - margin - last.rect.maxY)

    // Glyph extents of each line, ignoring the space it wrapped on.
    let ns = text as NSString
    let extents: [NSRect] = visible.map { line in
      var chars = layout.characterRange(forGlyphRange: line.glyphs, actualGlyphRange: nil)
      while chars.length > 0,
        let u = UnicodeScalar(ns.character(at: chars.location + chars.length - 1)),
        CharacterSet.whitespacesAndNewlines.contains(u)
      { chars.length -= 1 }
      let glyphs = layout.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
      let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
      return NSRect(x: box.minX + origin.x, y: line.rect.minY + origin.y, width: box.width, height: line.rect.height)
    }

    let bg = s.backgroundColor.ns.withAlphaComponent(CGFloat(s.backgroundOpacity) * (isPlaceholder ? 0.8 : 1))
    if s.backgroundOpacity > 0 {
      bg.setFill()
      switch s.background {
      case .line:
        for r in extents where r.width > 0 {
          NSBezierPath(roundedRect: r.insetBy(dx: -padX * 0.45, dy: 0), xRadius: s.fontSize * 0.12, yRadius: s.fontSize * 0.12).fill()
        }
      case .block:
        let union = extents.dropFirst().reduce(extents[0]) { $0.union($1) }
        NSBezierPath(roundedRect: union.insetBy(dx: -padX * 0.6, dy: -margin * 0.55), xRadius: s.fontSize * 0.25, yRadius: s.fontSize * 0.25).fill()
      case .none:
        break
      }
    }

    let range = NSRange(location: first.glyphs.location, length: NSMaxRange(last.glyphs) - first.glyphs.location)
    let edgeColor: NSColor = s.textColor.luminance > 0.4 ? .black : .white
    NSGraphicsContext.saveGraphicsState()
    switch s.edge {
    case .shadow:
      let shadow = NSShadow()
      shadow.shadowColor = edgeColor.withAlphaComponent(0.95)
      shadow.shadowBlurRadius = max(2, s.fontSize * 0.09)
      shadow.shadowOffset = NSSize(width: 0, height: -max(1, s.fontSize * 0.035))
      shadow.set()
    case .outline:
      let all = NSRange(location: 0, length: storage.length)
      storage.addAttributes([.strokeColor: edgeColor, .strokeWidth: 22], range: all)
      layout.drawGlyphs(forGlyphRange: range, at: origin)
      storage.removeAttribute(.strokeWidth, range: all)
    case .none:
      break
    }
    layout.drawGlyphs(forGlyphRange: range, at: origin)
    NSGraphicsContext.restoreGraphicsState()

    if hovering {
      let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
      outline.lineWidth = 1.5
      outline.setLineDash([5, 4], count: 2, phase: 0)
      NSColor.white.withAlphaComponent(0.7).setStroke()
      outline.stroke()
      let g = gripRect
      NSColor.white.withAlphaComponent(0.85).setStroke()
      for i in 0..<3 {
        let d = CGFloat(i) * 4
        let p = NSBezierPath()
        p.move(to: NSPoint(x: g.maxX - 3 - d, y: g.maxY - 3))
        p.line(to: NSPoint(x: g.maxX - 3, y: g.maxY - 3 - d))
        p.lineWidth = 1.5
        p.stroke()
      }
    }
  }

  private var gripRect: NSRect { NSRect(x: bounds.maxX - 18, y: bounds.maxY - 18, width: 18, height: 18) }

  // MARK: Mouse: drag anywhere to move, drag the corner grip to resize.

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { if resizing == nil { hovering = false } }

  override func mouseDown(with event: NSEvent) {
    if gripRect.contains(convert(event.locationInWindow, from: nil)) {
      resizing = (NSEvent.mouseLocation.x, window?.frame.width ?? bounds.width)
    } else {
      window?.performDrag(with: event)
    }
  }
  override func mouseDragged(with event: NSEvent) {
    guard let r = resizing else { return }
    onResize?(r.width + (NSEvent.mouseLocation.x - r.mouseX) * 2)  // stays centred
  }
  override func mouseUp(with event: NSEvent) {
    resizing = nil
    if let w = window, !w.frame.contains(NSEvent.mouseLocation) { hovering = false }
  }
}

// MARK: - Controller

@MainActor
final class CaptionController: ObservableObject {
  @Published private(set) var running = false
  @Published private(set) var statusText = "Off"
  @Published private(set) var locales: [String] = []

  let prefs = Prefs.shared
  let panel = CaptionPanel()
  let view = CaptionView()
  var onChange: (() -> Void)?
  var log: ((String) -> Void)?
  var testProcesses: [pid_t] = []
  var settingsOpen = false { didSet { refresh() } }

  private let tap = SystemAudioTap()
  private let engine = SpeechEngine()
  private var chain: Task<Void, Never>?
  private var finals: [String] = []
  private var volatileText = ""
  private var lastSpeech: CFTimeInterval = 0
  private var placeholderUntil: CFTimeInterval = 0
  private var placeholder = "Listening…"
  private var timer: Timer?
  private var bag = Set<AnyCancellable>()

  init() {
    panel.contentView = view
    view.style = prefs.style
    view.onResize = { [weak self] width in self?.resize(to: width) }
    tap.onBuffer = { [engine] buffer in engine.feed(buffer) }

    prefs.$style.dropFirst().sink { [weak self] s in
      DispatchQueue.main.async {
        self?.view.style = s
        self?.layoutPanel()
        self?.refresh()
      }
    }.store(in: &bag)
    prefs.$localeID.dropFirst().removeDuplicates().sink { [weak self] _ in
      DispatchQueue.main.async { if self?.running == true { self?.restart() } }
    }.store(in: &bag)
    prefs.$clickThrough.dropFirst().sink { [weak self] _ in
      DispatchQueue.main.async { self?.refresh() }
    }.store(in: &bag)
    NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.saveAnchor() }
    }
    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.layoutPanel() }
    }

    layoutPanel()
    panel.orderFrontRegardless()
    timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
    Task { await loadLocales() }
  }

  // MARK: Start / stop

  func toggle() { running ? stop() : start() }

  func start() {
    guard !running else { return }
    running = true
    statusText = "Starting…"
    onChange?()
    let localeID = prefs.localeID
    enqueue { [self] in
      do {
        let resolved = try await engine.start(
          localeID: localeID,
          progress: { [weak self] p in
            self?.statusText = "Downloading \(SettingsView.languageName(localeID)) speech model… \(p)%"
            self?.onChange?()
          },
          onResult: { [weak self] final, text, end in self?.handle(final: final, text: text, end: end) })
        guard running else { return await engine.stop() }
        try await waitForTestProcesses()
        guard running else { return await engine.stop() }
        tap.onlyProcesses = testProcesses
        try tap.start()
        statusText = "Listening · \(SettingsView.languageName(resolved))"
        showPlaceholder("Listening…", for: 2.5)
        log?("ready \(resolved)")
      } catch {
        tap.stop()
        await engine.stop()
        running = false
        statusText = "Error: \(error.localizedDescription)"
        log?("error \(error.localizedDescription)")
      }
      onChange?()
    }
  }

  func stop() {
    guard running else { return }
    running = false
    tap.stop()
    enqueue { [self] in await engine.stop() }
    finals.removeAll()
    volatileText = ""
    statusText = "Off"
    refresh()
    onChange?()
  }

  private func restart() {
    stop()
    start()
  }

  /// Engine start/stop calls run strictly one after another.
  private func enqueue(_ op: @escaping @MainActor () async -> Void) {
    let previous = chain
    chain = Task { @MainActor in
      await previous?.value
      await op()
    }
  }

  private func waitForTestProcesses() async throws {
    for _ in 0..<50 where testProcesses.contains(where: { SystemAudioTap.processObject(for: $0) == nil }) {
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  private func loadLocales() async {
    var list = await SpeechEngine.supportedLocales()
    if !list.contains(prefs.localeID) {
      let resolved = await SpeechEngine.resolve(prefs.localeID) ?? "en-US"
      if !list.contains(resolved) { list.append(resolved) }
      prefs.localeID = resolved
    }
    locales = list.sorted { SettingsView.languageName($0) < SettingsView.languageName($1) }
  }

  // MARK: Captions

  private func handle(final: Bool, text raw: String, end: Double) {
    guard running else { return }
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let now = CACurrentMediaTime()
    if final {
      // A final can cover only the start of what was showing; keep the rest.
      let rest = Self.remainder(of: volatileText, after: text)
      if !text.isEmpty { finals.append(text) }
      volatileText = rest
      lastSpeech = max(lastSpeech, min(now, engine.hostTime(ofAudioSecond: end)))
      // Keep enough history to fill the lines; dropping more would reflow them.
      while finals.count > 1, finals.dropFirst().joined(separator: " ").count > 600 { finals.removeFirst() }
    } else {
      if !text.isEmpty { lastSpeech = now }
      volatileText = text
    }
    log?(String(format: "%@ %.3f lag %.0fms | %@", final ? "FINAL" : "vol  ", end,
                (now - engine.hostTime(ofAudioSecond: end)) * 1000, text))
    refresh()
  }

  static func remainder(of shown: String, after final: String) -> String {
    let norm: (Substring) -> String = { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
    let a = shown.split(separator: " "), b = final.split(separator: " ")
    guard a.count > b.count, zip(a, b).allSatisfy({ norm($0) == norm($1) }) else { return "" }
    return a.dropFirst(b.count).joined(separator: " ")
  }

  func refresh() {
    let now = CACurrentMediaTime()
    if (!finals.isEmpty || !volatileText.isEmpty), now - lastSpeech > prefs.style.hideAfter {
      finals.removeAll()
      volatileText = ""
    }
    var text = (finals + (volatileText.isEmpty ? [] : [volatileText])).joined(separator: " ")
    var isPlaceholder = false
    if text.isEmpty, settingsOpen || now < placeholderUntil {
      text = settingsOpen ? "Captions appear here · drag to move" : placeholder
      isPlaceholder = true
    }
    view.update(text: text, placeholder: isPlaceholder)
    // Transparent and click-through when empty; grabbable while showing text.
    panel.ignoresMouseEvents = prefs.clickThrough || text.isEmpty
  }

  func showPlaceholder(_ text: String, for seconds: Double) {
    placeholder = text
    placeholderUntil = CACurrentMediaTime() + seconds
    refresh()
  }

  // MARK: Placement

  private var currentScreen: NSScreen {
    if let a = prefs.anchor, let s = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(a) }) { return s }
    return NSScreen.main ?? NSScreen.screens[0]
  }

  private var defaultAnchor: NSPoint {
    let f = (NSScreen.main ?? NSScreen.screens[0]).frame
    return NSPoint(x: f.midX, y: f.minY + f.height * 0.07)
  }

  private var applyingLayout = false

  func layoutPanel() {
    let screen = currentScreen.frame
    let s = prefs.style
    let width = min(screen.width, max(220, screen.width * s.width))
    let height = CaptionView.height(for: s)
    var anchor = prefs.anchor ?? defaultAnchor
    anchor.x = min(max(anchor.x, screen.minX + width / 2), screen.maxX - width / 2)
    anchor.y = min(max(anchor.y, screen.minY), screen.maxY - height)
    applyingLayout = true
    panel.setFrame(NSRect(x: anchor.x - width / 2, y: anchor.y, width: width, height: height), display: true)
    applyingLayout = false
  }

  private func saveAnchor() {
    guard !applyingLayout else { return }
    prefs.anchor = NSPoint(x: panel.frame.midX, y: panel.frame.minY)
  }

  private func resize(to width: CGFloat) {
    let screen = currentScreen.frame.width
    prefs.style.width = Double(min(screen, max(220, width)) / screen)
  }

  func resetPosition() {
    prefs.anchor = nil
    layoutPanel()
    showPlaceholder("Captions appear here · drag to move", for: 3)
  }

  /// Test mode: save what the caption window shows, on a grey backdrop.
  func snapshot(to url: URL) {
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
    let r = NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
    NSColor(white: 0.45, alpha: 1).setFill()
    r.fill()
    rep.draw(in: r)
    NSGraphicsContext.restoreGraphicsState()
    try? out.representation(using: .png, properties: [:])?.write(to: url)
  }
}
