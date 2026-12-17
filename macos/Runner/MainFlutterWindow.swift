import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    contentMinSize = NSSize(width: 800, height: 600)
    if let workArea = (self.screen ?? NSScreen.main)?.visibleFrame {
      let minimumFrame = frameRect(forContentRect: NSRect(origin: .zero, size: contentMinSize))
      let width = max(minimumFrame.width, min(1280, workArea.width))
      let height = max(minimumFrame.height, min(800, workArea.height))
      self.setFrame(
        NSRect(x: max(workArea.minX, workArea.midX - width / 2),
               y: min(workArea.maxY - height, workArea.midY - height / 2),
               width: width, height: height),
        display: false)
    }

    RegisterGeneratedPlugins(registry: flutterViewController)
    UpdateHandoff.register(with: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}
