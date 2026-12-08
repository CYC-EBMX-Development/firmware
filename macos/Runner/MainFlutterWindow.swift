import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    if let workArea = (self.screen ?? NSScreen.main)?.visibleFrame {
      let width = min(CGFloat(1280), workArea.width)
      let height = min(CGFloat(800), workArea.height)
      self.setFrame(
        NSRect(x: workArea.midX - width / 2, y: workArea.midY - height / 2,
               width: width, height: height),
        display: false)
    }

    RegisterGeneratedPlugins(registry: flutterViewController)
    UpdateHandoff.register(with: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}
