import SwiftUI
import AppKit

@main
enum Main {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--make-iconset"), i + 1 < args.count {
            IconMaker.make(into: args[i + 1])
            return
        }
        TonieTauschApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct TonieTauschApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared
    private let player = Player.shared

    var body: some Scene {
        WindowGroup("TonieTausch") {
            ContentView()
                .environmentObject(model)
                .environmentObject(player)
                .frame(minWidth: 900, minHeight: 600)
                .task { await model.start() }
        }
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

enum IconMaker {
    @MainActor
    static func make(into dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let specs: [(String, Int)] = [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
                                      ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256),
                                      ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)]
        for (n, s) in specs {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: s, pixelsHigh: s, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            let size = CGFloat(s)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            let rect = NSRect(x: 0, y: 0, width: size, height: size).insetBy(dx: size * 0.09, dy: size * 0.09)
            let path = NSBezierPath(roundedRect: rect, xRadius: size * 0.18, yRadius: size * 0.18)
            NSGradient(starting: NSColor(calibratedRed: 1.0, green: 0.80, blue: 0.40, alpha: 1),
                       ending: NSColor(calibratedRed: 0.93, green: 0.42, blue: 0.30, alpha: 1))?.draw(in: path, angle: -90)
            let str = NSAttributedString(string: "🧸", attributes: [.font: NSFont.systemFont(ofSize: size * 0.52)])
            let sz = str.size()
            str.draw(at: NSPoint(x: (size - sz.width) / 2, y: (size - sz.height) / 2))
            NSGraphicsContext.restoreGraphicsState()
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(n + ".png"))
            }
        }
    }
}
