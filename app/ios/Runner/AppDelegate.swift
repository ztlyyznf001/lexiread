import AVFoundation
import Flutter
import Security
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let speechSynthesizer = AVSpeechSynthesizer()
  private let keychainService = "com.lexiread.auth"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()
    registerTtsChannel(messenger: messenger)
    registerSecureStorageChannel(messenger: messenger)
  }

  // MARK: - Offline Native TTS (AVSpeechSynthesizer)

  private func registerTtsChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.lexiread/tts",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      switch call.method {
      case "speak":
        guard
          let args = call.arguments as? [String: Any],
          let text = args["text"] as? String,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
          result(false)
          return
        }
        let language = (args["language"] as? String) ?? "en-US"
        let rateMultiplier = (args["rate"] as? Double) ?? 0.92
        self.speakOffline(text: text, language: language, rateMultiplier: rateMultiplier)
        result(true)
      case "stop":
        self.speechSynthesizer.stopSpeaking(at: .immediate)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func speakOffline(text: String, language: String, rateMultiplier: Double) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      let audioSession = AVAudioSession.sharedInstance()
      try? audioSession.setCategory(
        .playback,
        mode: .spokenAudio,
        options: [.duckOthers]
      )
      try? audioSession.setActive(true, options: [.notifyOthersOnDeactivation])

      if self.speechSynthesizer.isSpeaking {
        self.speechSynthesizer.stopSpeaking(at: .immediate)
      }

      let utterance = AVSpeechUtterance(string: text)
      utterance.voice = AVSpeechSynthesisVoice(language: language)
        ?? AVSpeechSynthesisVoice(language: "en-US")
      let targetRate = AVSpeechUtteranceDefaultSpeechRate * Float(rateMultiplier)
      utterance.rate = min(
        max(targetRate, AVSpeechUtteranceMinimumSpeechRate),
        AVSpeechUtteranceMaximumSpeechRate
      )
      utterance.pitchMultiplier = 1.0
      self.speechSynthesizer.speak(utterance)
    }
  }

  // MARK: - iOS Keychain Secure Token Vault

  private func registerSecureStorageChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.lexiread/secure_storage",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any]
      guard let key = args?["key"] as? String, !key.isEmpty else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing key", details: nil))
        return
      }

      switch call.method {
      case "read":
        let (value, status) = self.readKeychain(account: key)
        if status == errSecSuccess {
          result(value)
        } else if status == errSecItemNotFound {
          result(nil)
        } else {
          result(
            FlutterError(
              code: "KEYCHAIN_READ_ERROR",
              message: "OSStatus \(status)",
              details: nil
            )
          )
        }
      case "write":
        guard let value = args?["value"] as? String else {
          result(FlutterError(code: "INVALID_ARGS", message: "Missing value", details: nil))
          return
        }
        let status = self.writeKeychain(account: key, value: value)
        if status == errSecSuccess {
          result(true)
        } else {
          result(
            FlutterError(
              code: "KEYCHAIN_WRITE_ERROR",
              message: "OSStatus \(status)",
              details: nil
            )
          )
        }
      case "delete":
        let status = self.deleteKeychain(account: key)
        if status == errSecSuccess || status == errSecItemNotFound {
          result(true)
        } else {
          result(
            FlutterError(
              code: "KEYCHAIN_DELETE_ERROR",
              message: "OSStatus \(status)",
              details: nil
            )
          )
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func readKeychain(account: String) -> (String?, OSStatus) {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else {
      return (nil, status)
    }
    return (String(data: data, encoding: .utf8), errSecSuccess)
  }

  private func writeKeychain(account: String, value: String) -> OSStatus {
    let data = Data(value.utf8)
    _ = deleteKeychain(account: account)
    let attributes: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account,
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    return SecItemAdd(attributes as CFDictionary, nil)
  }

  private func deleteKeychain(account: String) -> OSStatus {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account,
    ]
    return SecItemDelete(query as CFDictionary)
  }
}
