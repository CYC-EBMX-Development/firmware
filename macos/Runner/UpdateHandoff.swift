import Cocoa
import CryptoKit
import FlutterMacOS
import Security

enum UpdateHandoff {
  private static let directoryName = "CYC-FirmwareTool-updates"

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "cyc.firmware_tool/update", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "install" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: String],
            let path = args["path"], let sha256 = args["sha256"] else {
        result(error("invalid_installer"))
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        guard let image = try? verifiedImage(
          path: path, sha256: sha256, temporaryDirectory: FileManager.default.temporaryDirectory
        ) else {
          DispatchQueue.main.async { result(error("invalid_installer")) }
          return
        }
        guard let team = runningTeam(), isTrusted(image: image, team: team) else {
          DispatchQueue.main.async { result(error("untrusted_installer")) }
          return
        }
        DispatchQueue.main.async {
          let mounter = URL(fileURLWithPath: "/System/Library/CoreServices/DiskImageMounter.app")
          NSWorkspace.shared.open(
            [image], withApplicationAt: mounter, configuration: NSWorkspace.OpenConfiguration()
          ) { application, failure in
            DispatchQueue.main.async {
              guard application != nil, failure == nil else {
                result(error("handoff_failed"))
                return
              }
              result(nil)
              NSApp.terminate(nil)
            }
          }
        }
      }
    }
  }

  static func verifiedImage(
    path: String, sha256: String, temporaryDirectory: URL
  ) throws -> URL? {
    let temp = temporaryDirectory.standardizedFileURL
    let supplied = URL(fileURLWithPath: path).standardizedFileURL
    let stage = supplied.deletingLastPathComponent()
    let image = supplied.resolvingSymlinksInPath()
    let relativePath = "\(directoryName)/\(stage.lastPathComponent)/\(supplied.lastPathComponent)"
    guard path.hasPrefix("/"), supplied.path == temp.appendingPathComponent(relativePath).path,
          image.path == temp.resolvingSymlinksInPath().appendingPathComponent(relativePath).path,
          stage.lastPathComponent.range(of: #"^download-[A-Za-z0-9-]+$"#, options: .regularExpression) != nil,
          image.lastPathComponent.range(
            of: #"^FirmwareTool-[0-9]+\.[0-9]+\.[0-9]+-macos-arm64\.dmg$"#, options: .regularExpression
          ) != nil,
          sha256.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil,
          try image.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
      return nil
    }
    let file = try FileHandle(forReadingFrom: image)
    defer { file.closeFile() }
    var hash = SHA256()
    while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
      hash.update(data: data)
    }
    let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
    return actual == sha256 ? image : nil
  }

  private static func runningTeam() -> String? {
    var current: SecCode?
    var code: SecStaticCode?
    var info: CFDictionary?
    let flags = SecCSFlags()
    guard SecCodeCopySelf(flags, &current) == errSecSuccess, let current,
          SecCodeCopyStaticCode(current, flags, &code) == errSecSuccess, let code,
          SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
            == errSecSuccess else { return nil }
    return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
  }

  static func isTrusted(image: URL, team: String) -> Bool {
    guard team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else {
      return false
    }
    let requirement = """
      identifier "com.cyc.firmwareTool.dmg" and anchor apple generic and \
      certificate leaf[field.1.2.840.113635.100.6.1.13] exists and \
      certificate leaf[subject.OU] = "\(team)" and notarized
      """
    return run("/usr/bin/codesign", ["--verify", "--strict", "-R=\(requirement)", image.path])
      && run("/usr/sbin/spctl", [
        "--assess", "--ignore-cache", "--type", "open", "--context", "context:primary-signature",
        image.path,
      ])
  }

  private static func run(_ tool: String, _ arguments: [String]) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      process.waitUntilExit()
      return process.terminationReason == .exit && process.terminationStatus == 0
    } catch {
      return false
    }
  }

  private static func error(_ code: String) -> FlutterError {
    FlutterError(code: code, message: nil, details: nil)
  }
}
