import AppKit
import SwiftUI

struct RGB: Codable, Equatable {
  var r: Double, g: Double, b: Double
  init(_ r: Double, _ g: Double, _ b: Double) { (self.r, self.g, self.b) = (r, g, b) }
  init(_ color: Color) {
    let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
    (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
  }
  var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
  var color: Color { Color(nsColor: ns) }
  var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}

enum BackgroundMode: String, Codable, CaseIterable, Identifiable {
  case line, block, none
  var id: Self { self }
  var label: String {
    switch self {
    case .line: "Per line"
    case .block: "Block"
    case .none: "None"
    }
  }
}

enum EdgeStyle: String, Codable, CaseIterable, Identifiable {
  case none, shadow, outline
  var id: Self { self }
  var label: String { rawValue.capitalized }
}

enum TextAlign: String, Codable, CaseIterable, Identifiable {
  case left, center, right
  var id: Self { self }
  var label: String { rawValue.capitalized }
  var ns: NSTextAlignment {
    switch self {
    case .left: .left
    case .center: .center
    case .right: .right
    }
  }
}

struct CaptionStyle: Codable, Equatable {
  static let systemFont = "System"
  var fontFamily = CaptionStyle.systemFont
  var fontSize: Double = 30
  var weight = 8  // NSFontManager scale: 5 regular, 6 medium, 8 semibold, 9 bold, 11 heavy
  var italic = false
  var textColor = RGB(1, 1, 1)
  var backgroundColor = RGB(0, 0, 0)
  var backgroundOpacity: Double = 0.7
  var background = BackgroundMode.line
  var edge = EdgeStyle.shadow
  var lines = 2
  var align = TextAlign.center
  var width: Double = 0.6  // fraction of the screen's width
  var hideAfter: Double = 4  // seconds of silence before captions clear
}

struct Preset: Identifiable {
  let name: String
  let apply: (inout CaptionStyle) -> Void
  var id: String { name }

  static let all: [Preset] = [
    Preset(name: "Classic") {
      $0.textColor = RGB(1, 1, 1); $0.backgroundColor = RGB(0, 0, 0); $0.backgroundOpacity = 0.75
      $0.background = .line; $0.edge = .none; $0.weight = 6
    },
    Preset(name: "Cinema") {
      $0.textColor = RGB(1, 1, 1); $0.background = .none; $0.edge = .outline; $0.weight = 9
    },
    Preset(name: "Yellow") {
      $0.textColor = RGB(1, 0.88, 0.3); $0.backgroundColor = RGB(0, 0, 0); $0.backgroundOpacity = 0.55
      $0.background = .line; $0.edge = .shadow; $0.weight = 9
    },
    Preset(name: "Card") {
      $0.textColor = RGB(0.08, 0.08, 0.08); $0.backgroundColor = RGB(1, 1, 1); $0.backgroundOpacity = 0.92
      $0.background = .block; $0.edge = .none; $0.weight = 8
    },
  ]
}

final class Prefs: ObservableObject {
  static let shared = Prefs()
  private let defaults = UserDefaults.standard

  @Published var style: CaptionStyle {
    didSet { if let data = try? JSONEncoder().encode(style) { defaults.set(data, forKey: "style") } }
  }
  @Published var localeID: String { didSet { defaults.set(localeID, forKey: "locale") } }
  @Published var clickThrough: Bool { didSet { defaults.set(clickThrough, forKey: "clickThrough") } }

  /// Bottom-centre of the captions, in screen coordinates.
  var anchor: NSPoint? {
    get {
      guard let a = defaults.array(forKey: "anchor") as? [Double], a.count == 2 else { return nil }
      return NSPoint(x: a[0], y: a[1])
    }
    set {
      if let p = newValue { defaults.set([p.x, p.y], forKey: "anchor") } else { defaults.removeObject(forKey: "anchor") }
    }
  }

  private init() {
    style = defaults.data(forKey: "style").flatMap { try? JSONDecoder().decode(CaptionStyle.self, from: $0) } ?? CaptionStyle()
    localeID = defaults.string(forKey: "locale") ?? Locale.current.identifier(.bcp47)
    clickThrough = defaults.bool(forKey: "clickThrough")
  }
}

struct SettingsView: View {
  @ObservedObject var prefs: Prefs
  @ObservedObject var captions: CaptionController

  private let families = [CaptionStyle.systemFont]
    + NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted()
  private let weights = [("Regular", 5), ("Medium", 6), ("Semibold", 8), ("Bold", 9), ("Heavy", 11)]

  var body: some View {
    Form {
      Section {
        Picker("Language", selection: $prefs.localeID) {
          ForEach(captions.locales, id: \.self) { Text(Self.languageName($0)).tag($0) }
        }
        LabeledContent("Status", value: captions.statusText)
      }

      Section("Style") {
        LabeledContent("Presets") {
          HStack {
            ForEach(Preset.all) { p in Button(p.name) { p.apply(&prefs.style) } }
          }
        }
        Picker("Font", selection: $prefs.style.fontFamily) {
          ForEach(families, id: \.self) { Text($0).tag($0) }
        }
        slider("Size", $prefs.style.fontSize, 14...96, "\(Int(prefs.style.fontSize)) pt")
        Picker("Weight", selection: $prefs.style.weight) {
          ForEach(weights, id: \.1) { Text($0.0).tag($0.1) }
        }
        Toggle("Italic", isOn: $prefs.style.italic)
        ColorPicker("Text colour", selection: color(\.textColor), supportsOpacity: false)
        Picker("Edge", selection: $prefs.style.edge) {
          ForEach(EdgeStyle.allCases) { Text($0.label).tag($0) }
        }.pickerStyle(.segmented)
        Picker("Background", selection: $prefs.style.background) {
          ForEach(BackgroundMode.allCases) { Text($0.label).tag($0) }
        }.pickerStyle(.segmented)
        ColorPicker("Background colour", selection: color(\.backgroundColor), supportsOpacity: false)
        slider("Background opacity", $prefs.style.backgroundOpacity, 0...1, "\(Int(prefs.style.backgroundOpacity * 100))%")
      }

      Section("Layout") {
        Stepper("Lines: \(prefs.style.lines)", value: $prefs.style.lines, in: 1...5)
        Picker("Alignment", selection: $prefs.style.align) {
          ForEach(TextAlign.allCases) { Text($0.label).tag($0) }
        }.pickerStyle(.segmented)
        slider("Width", $prefs.style.width, 0.2...1, "\(Int(prefs.style.width * 100))%")
        slider("Clear after silence", $prefs.style.hideAfter, 1...15, "\(Int(prefs.style.hideAfter)) s")
        Toggle("Click-through (captions can't be dragged)", isOn: $prefs.clickThrough)
        HStack {
          Button("Reset position") { captions.resetPosition() }
          Button("Reset style") { prefs.style = CaptionStyle() }
        }
      }

      Section {
        Text("Drag the captions to move them; drag their bottom-right corner to resize. Start/stop anywhere with ⌥⇧C.")
          .font(.callout).foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .frame(width: 470, height: 720)
  }

  private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ text: String) -> some View {
    LabeledContent(label) {
      HStack {
        Slider(value: value, in: range)
        Text(text).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
      }
    }
  }

  private func color(_ key: WritableKeyPath<CaptionStyle, RGB>) -> Binding<Color> {
    Binding(get: { prefs.style[keyPath: key].color }, set: { prefs.style[keyPath: key] = RGB($0) })
  }

  static func languageName(_ id: String) -> String {
    Locale.current.localizedString(forIdentifier: id) ?? id
  }
}
