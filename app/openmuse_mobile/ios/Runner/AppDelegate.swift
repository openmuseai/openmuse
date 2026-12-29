import CryptoKit
import Flutter
import Security
import UIKit
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate {
  // An engine with a running shell must exist before the scene creates its
  // FlutterViewController. The implicit engine can race viewDidLoad on iOS
  // ProMotion devices and crash in VSyncClient before Dart starts.
  private let turnMedia = TurnMediaPicker()
  let flutterEngine = FlutterEngine(name: "OpenMuseEngine")

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    precondition(openmuse_paired_abi_version() == 1, "Unsupported OpenMuse Paired ABI")
    guard flutterEngine.run() else { return false }
    GeneratedPluginRegistrant.register(with: flutterEngine)
    turnMedia.register(flutterEngine)
    FlutterMethodChannel(name: "io.openmuse/config_export", binaryMessenger: flutterEngine.binaryMessenger)
      .setMethodCallHandler { [weak self] call, result in
        guard call.method == "share", let text = call.arguments as? String,
          text.utf8.count <= 16384, let presenter = self?.flutterEngine.viewController,
          presenter.presentedViewController == nil else {
            result(FlutterError(code: "UNAVAILABLE", message: nil, details: nil))
            return
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("decision.json")
        do {
          try text.write(to: file, atomically: true, encoding: .utf8)
          let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
          share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: file) }
          share.popoverPresentationController?.sourceView = presenter.view
          share.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX,
            y: presenter.view.bounds.midY, width: 1, height: 1)
          presenter.present(share, animated: true)
          result(nil)
        } catch {
          result(FlutterError(code: "SHARE_FAILED", message: nil, details: nil))
        }
      }
    DeviceKeyStoreBridge.register(messenger: flutterEngine.binaryMessenger)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

private enum DeviceKeyStoreBridge {
  private static let channelName = "io.openmuse/device_keystore"
  private static let service = "io.openmuse.device-seed.v1"

  static func register(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        do {
          switch call.method {
          case "ensure":
            let arguments = try dictionary(call.arguments)
            result(
              try ensure(
                accountRef: try reference(arguments["accountRef"]),
                deviceRef: try reference(arguments["deviceRef"])
              )
            )
          case "delete":
            let arguments = try dictionary(call.arguments)
            try delete(keyRef: try reference(arguments["keyRef"]))
            result(nil)
          case "publicIdentity":
            let arguments = try dictionary(call.arguments)
            result(try publicIdentity(keyRef: try reference(arguments["keyRef"])))
          case "issueOffer":
            let arguments = try dictionary(call.arguments)
            result(
              try issueOffer(
                keyRef: try reference(arguments["keyRef"]),
                accountRef: try reference(arguments["accountRef"]),
                deviceRef: try reference(arguments["deviceRef"]),
                registrationGeneration: try generation(arguments["registrationGeneration"])
              )
            )
          case "beginHandshake":
            let arguments = try dictionary(call.arguments)
            result(
              try beginHandshake(
                keyRef: try reference(arguments["keyRef"]),
                localOfferJson: try json(arguments["localOfferJson"]),
                remoteOfferJson: try json(arguments["remoteOfferJson"]),
                localRegistrationJson: try json(arguments["localRegistrationJson"]),
                remoteRegistrationJson: try json(arguments["remoteRegistrationJson"])
              )
            )
          case "confirmHandshake":
            let arguments = try dictionary(call.arguments)
            result(
              try confirmHandshake(
                handle: try handle(arguments["handshakeHandle"]),
                code: try confirmationCode(arguments["confirmationCode"])
              )
            )
          case "channelSeal":
            let arguments = try dictionary(call.arguments)
            result(
              try channelSeal(
                handle: try handle(arguments["channelHandle"]),
                plaintext: try bytes(arguments["plaintext"])
              )
            )
          case "channelOpen":
            let arguments = try dictionary(call.arguments)
            result(
              FlutterStandardTypedData(
                bytes: try channelOpen(
                  handle: try handle(arguments["channelHandle"]),
                  envelopeJson: try json(arguments["envelopeJson"])
                )
              )
            )
          case "closeNativeHandle":
            let arguments = try dictionary(call.arguments)
            guard openmuse_paired_native_handle_close(try handle(arguments["handle"])) == 0
            else { throw KeyStoreError.operation }
            result(nil)
          default:
            result(FlutterMethodNotImplemented)
          }
        } catch {
          result(
            FlutterError(
              code: "device_keystore",
              message: "Device key operation failed",
              details: nil
            )
          )
        }
      }
  }

  private static func publicIdentity(keyRef: String) throws -> [String: Any] {
    try withDeviceSeed(keyRef: keyRef) { seed in
      var output = [UInt8](repeating: 0, count: 64)
      defer {
        output.withUnsafeMutableBytes { buffer in
          buffer.initializeMemory(as: UInt8.self, repeating: 0)
        }
      }
      let status = seed.withUnsafeBytes { seedBuffer in
        output.withUnsafeMutableBytes { outputBuffer in
          openmuse_paired_device_public(
            seedBuffer.bindMemory(to: UInt8.self).baseAddress,
            seedBuffer.count,
            outputBuffer.bindMemory(to: UInt8.self).baseAddress,
            outputBuffer.count
          )
        }
      }
      guard status == 0 else { throw KeyStoreError.operation }
      return [
        "signingPublic": Data(output[0..<32]),
        "agreementPublic": Data(output[32..<64]),
      ]
    }
  }

  private static func issueOffer(
    keyRef: String,
    accountRef: String,
    deviceRef: String,
    registrationGeneration: UInt64
  ) throws -> String {
    var nonce = Data(count: 32)
    guard nonce.withUnsafeMutableBytes({ buffer in
      SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
    }) == errSecSuccess else { throw KeyStoreError.operation }
    defer { nonce.resetBytes(in: 0..<nonce.count) }
    let account = Data(accountRef.utf8)
    let device = Data(deviceRef.utf8)
    return try withDeviceSeed(keyRef: keyRef) { seed in
      let buffer = seed.withUnsafeBytes { seedBuffer in
        account.withUnsafeBytes { accountBuffer in
          device.withUnsafeBytes { deviceBuffer in
            nonce.withUnsafeBytes { nonceBuffer in
              openmuse_paired_issue_offer(
                seedBuffer.bindMemory(to: UInt8.self).baseAddress,
                seedBuffer.count,
                accountBuffer.bindMemory(to: UInt8.self).baseAddress,
                accountBuffer.count,
                deviceBuffer.bindMemory(to: UInt8.self).baseAddress,
                deviceBuffer.count,
                nonceBuffer.bindMemory(to: UInt8.self).baseAddress,
                nonceBuffer.count,
                registrationGeneration
              )
            }
          }
        }
      }
      defer { openmuse_paired_buffer_free(buffer) }
      guard buffer.status == 0, let pointer = buffer.ptr,
        let value = String(bytes: UnsafeBufferPointer(start: pointer, count: buffer.len), encoding: .utf8)
      else { throw KeyStoreError.operation }
      return value
    }
  }

  private static func beginHandshake(
    keyRef: String,
    localOfferJson: String,
    remoteOfferJson: String,
    localRegistrationJson: String,
    remoteRegistrationJson: String
  ) throws -> String {
    let localOffer = Data(localOfferJson.utf8)
    let remoteOffer = Data(remoteOfferJson.utf8)
    let localRegistration = Data(localRegistrationJson.utf8)
    let remoteRegistration = Data(remoteRegistrationJson.utf8)
    return try withDeviceSeed(keyRef: keyRef) { seed in
      let buffer = seed.withUnsafeBytes { seedBytes in
        localOffer.withUnsafeBytes { localOfferBytes in
          remoteOffer.withUnsafeBytes { remoteOfferBytes in
            localRegistration.withUnsafeBytes { localRegistrationBytes in
              remoteRegistration.withUnsafeBytes { remoteRegistrationBytes in
                openmuse_paired_begin_handshake(
                  seedBytes.bindMemory(to: UInt8.self).baseAddress, seedBytes.count,
                  localOfferBytes.bindMemory(to: UInt8.self).baseAddress, localOfferBytes.count,
                  remoteOfferBytes.bindMemory(to: UInt8.self).baseAddress, remoteOfferBytes.count,
                  localRegistrationBytes.bindMemory(to: UInt8.self).baseAddress,
                  localRegistrationBytes.count,
                  remoteRegistrationBytes.bindMemory(to: UInt8.self).baseAddress,
                  remoteRegistrationBytes.count
                )
              }
            }
          }
        }
      }
      guard let value = String(data: try consume(buffer), encoding: .utf8)
      else { throw KeyStoreError.operation }
      return value
    }
  }

  private static func confirmHandshake(handle: UInt64, code: String) throws -> String {
    let codeData = Data(code.utf8)
    let buffer = codeData.withUnsafeBytes { codeBytes in
      openmuse_paired_confirm_handshake(
        handle,
        codeBytes.bindMemory(to: UInt8.self).baseAddress,
        codeBytes.count
      )
    }
    guard let value = String(data: try consume(buffer), encoding: .utf8)
    else { throw KeyStoreError.operation }
    return value
  }

  private static func channelSeal(handle: UInt64, plaintext: Data) throws -> String {
    guard !plaintext.isEmpty, plaintext.count <= 64 * 1024 else { throw KeyStoreError.invalid }
    let buffer = plaintext.withUnsafeBytes { plaintextBytes in
      openmuse_paired_channel_seal(
        handle,
        plaintextBytes.bindMemory(to: UInt8.self).baseAddress,
        plaintextBytes.count
      )
    }
    guard let value = String(data: try consume(buffer), encoding: .utf8)
    else { throw KeyStoreError.operation }
    return value
  }

  private static func channelOpen(handle: UInt64, envelopeJson: String) throws -> Data {
    let envelope = Data(envelopeJson.utf8)
    let buffer = envelope.withUnsafeBytes { envelopeBytes in
      openmuse_paired_channel_open(
        handle,
        envelopeBytes.bindMemory(to: UInt8.self).baseAddress,
        envelopeBytes.count
      )
    }
    return try consume(buffer)
  }

  private static func consume(_ buffer: OpenMusePairedBuffer) throws -> Data {
    defer { openmuse_paired_buffer_free(buffer) }
    guard buffer.status == 0, let pointer = buffer.ptr else {
      throw KeyStoreError.operation
    }
    return Data(bytes: pointer, count: buffer.len)
  }

  private static func withDeviceSeed<T>(
    keyRef: String,
    operation: (Data) throws -> T
  ) throws -> T {
    try validateKeyRef(keyRef)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: keyRef,
      kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
      kSecReturnData as String: kCFBooleanTrue as Any,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
      var seed = item as? Data,
      seed.count == 32
    else { throw KeyStoreError.operation }
    defer { seed.resetBytes(in: 0..<seed.count) }
    return try operation(seed)
  }

  private static func ensure(accountRef: String, deviceRef: String) throws -> [String: Any] {
    let identity = Data((accountRef + "\0" + deviceRef).utf8)
    let digest = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
    let keyRef = "device-key:\(digest)"
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: keyRef,
      kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    let lookup = SecItemCopyMatching(query as CFDictionary, nil)
    var created = false
    if lookup == errSecItemNotFound {
      var seed = Data(count: 32)
      let status = seed.withUnsafeMutableBytes { buffer in
        SecRandomCopyBytes(kSecRandomDefault, 32, buffer.baseAddress!)
      }
      guard status == errSecSuccess else { throw KeyStoreError.operation }
      defer { seed.resetBytes(in: 0..<seed.count) }
      let add: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: keyRef,
        kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        kSecValueData as String: seed,
      ]
      guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else {
        throw KeyStoreError.operation
      }
      created = true
    } else if lookup != errSecSuccess {
      throw KeyStoreError.operation
    }
    return [
      "keyRef": keyRef,
      "storage": "ios-keychain-this-device-only",
      "hardwareBacked": false,
      "created": created,
    ]
  }

  private static func delete(keyRef: String) throws {
    try validateKeyRef(keyRef)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: keyRef,
      kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
    ]
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeyStoreError.operation
    }
  }

  private static func validateKeyRef(_ keyRef: String) throws {
    guard keyRef.range(of: #"^device-key:[0-9a-f]{64}$"#, options: .regularExpression) != nil
    else { throw KeyStoreError.invalid }
  }

  private static func dictionary(_ value: Any?) throws -> [String: Any] {
    guard let result = value as? [String: Any] else { throw KeyStoreError.invalid }
    return result
  }

  private static func reference(_ value: Any?) throws -> String {
    guard let result = value as? String,
      !result.isEmpty,
      result.count <= 256,
      !result.contains("\0")
    else { throw KeyStoreError.invalid }
    return result
  }

  private static func generation(_ value: Any?) throws -> UInt64 {
    guard let number = value as? NSNumber, number.int64Value > 0
    else { throw KeyStoreError.invalid }
    return number.uint64Value
  }

  private static func handle(_ value: Any?) throws -> UInt64 {
    guard let number = value as? NSNumber, number.int64Value > 0
    else { throw KeyStoreError.invalid }
    return number.uint64Value
  }

  private static func confirmationCode(_ value: Any?) throws -> String {
    guard let code = value as? String,
      code.range(of: #"^[0-9]{6}$"#, options: .regularExpression) != nil
    else { throw KeyStoreError.invalid }
    return code
  }

  private static func json(_ value: Any?) throws -> String {
    guard let json = value as? String, !json.isEmpty, json.utf8.count <= 64 * 1024
    else { throw KeyStoreError.invalid }
    return json
  }

  private static func bytes(_ value: Any?) throws -> Data {
    if let typed = value as? FlutterStandardTypedData { return typed.data }
    if let data = value as? Data { return data }
    throw KeyStoreError.invalid
  }

  private enum KeyStoreError: Error { case invalid, operation }
}

private final class TurnMediaPicker: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate, PHPickerViewControllerDelegate {
  private var completion: FlutterResult?
  private weak var engine: FlutterEngine?
  private var root: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("om-inputs", isDirectory: true)
  }
  private func finish(_ value: Any?) {
    let reply = completion
    completion = nil
    reply?(value)
  }
  private func failed() {
    finish(FlutterError(code: "UNAVAILABLE", message: nil, details: nil))
  }

  func register(_ engine: FlutterEngine) {
    self.engine = engine
    FlutterMethodChannel(name: "io.openmuse/turn_media", binaryMessenger: engine.binaryMessenger)
      .setMethodCallHandler { [weak self] call, result in
        if call.method == "historyDirectory" {
          do {
            let fm = FileManager.default
            var directory = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
              appropriateFor: nil, create: true).appendingPathComponent("turns-v1", isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try directory.setResourceValues(flags)
            result(directory.path)
          } catch {
            result(FlutterError(code: "STORAGE", message: nil, details: nil))
          }
          return
        }
        guard let self, let presenter = self.engine?.viewController, self.completion == nil,
          presenter.presentedViewController == nil else {
          result(FlutterError(code: "BUSY", message: nil, details: nil))
          return
        }
        self.completion = result
        do { try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true) }
        catch { self.failed(); return }
        if call.method == "camera" {
          guard UIImagePickerController.isSourceTypeAvailable(.camera) else { self.failed(); return }
          let picker = UIImagePickerController()
          picker.delegate = self
          picker.sourceType = .camera
          presenter.present(picker, animated: true)
        } else if call.method == "media" {
          var config = PHPickerConfiguration()
          config.filter = .any(of: [.images, .videos])
          config.selectionLimit = max(1, min(10, call.arguments as? Int ?? 1))
          if #available(iOS 15, *) { config.selection = .ordered }
          let picker = PHPickerViewController(configuration: config)
          picker.delegate = self
          presenter.present(picker, animated: true)
        } else { self.finish(FlutterMethodNotImplemented) }
      }
  }
  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
    picker.dismiss(animated: true) { self.finish(nil) }
  }
  func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
    picker.dismiss(animated: true)
    guard let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.92) else { failed(); return }
    let url = root.appendingPathComponent(UUID().uuidString + ".jpg")
    do {
      try data.write(to: url, options: [.atomic, .completeFileProtection])
      finish([["path": url.path]])
    } catch { failed() }
  }
  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    load(results[...], rows: [], total: 0)
  }
  private func load(_ results: ArraySlice<PHPickerResult>, rows: [[String:String]], total: Int) {
    guard let item = results.first else { finish(rows); return }
    let provider = item.itemProvider
    let video = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
    let identifier = video ? UTType.movie.identifier : UTType.image.identifier
    let folder = root
    provider.loadFileRepresentation(forTypeIdentifier: identifier) { source, _ in
      var created: [URL] = []
      do {
        guard let source, let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 64 << 20, total + size <= 128 << 20 else { throw CocoaError(.fileReadTooLarge) }
        let url = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension)
        try FileManager.default.copyItem(at: source, to: url)
        created.append(url)
        var row = ["path": url.path]
        row["id"] = item.assetIdentifier
        if video {
          let asset = AVURLAsset(url: url)
          let seconds = CMTimeGetSeconds(asset.duration)
          if seconds.isFinite, seconds >= 0 {
            row["duration"] = String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
          }
          let frame = AVAssetImageGenerator(asset: asset)
          frame.maximumSize = CGSize(width: 240, height: 240)
          frame.appliesPreferredTrackTransform = true
          if let preview = try? frame.copyCGImage(at: .zero, actualTime: nil),
             let data = UIImage(cgImage: preview).jpegData(compressionQuality: 0.85) {
            let thumb = folder.appendingPathComponent(UUID().uuidString + ".jpg")
            try data.write(to: thumb, options: [.atomic, .completeFileProtection])
            created.append(thumb)
            row["thumbnail"] = thumb.path
          }
        }
        let next = rows + [row]
        DispatchQueue.main.async { self.load(results.dropFirst(), rows: next, total: total + size) }
      } catch {
        for url in created { try? FileManager.default.removeItem(at: url) }
        for row in rows {
          for key in ["path", "thumbnail"] {
            if let path = row[key] { try? FileManager.default.removeItem(atPath: path) }
          }
        }
        DispatchQueue.main.async { self.failed() }
      }
    }
  }
}
