import AVFoundation
import Speech
import UIKit

/// Strings that must ship in the built Info.plist. WebKit will not present a
/// permission dialog for `webkitSpeechRecognition` when the speech string is
/// missing, and the kitchen page then shows a browser error instead.
enum VoicePrivacy {
    static let microphoneUsage = "Parslia uses the microphone only when you choose voice input."
    static let speechRecognitionUsage = "Parslia uses speech recognition only when you choose voice input, so it can turn what you say into kitchen commands."
}

enum VoiceRecordPermission: Equatable {
    case undetermined, granted, denied
}

enum VoiceSpeechPermission: Equatable {
    case notDetermined, authorized, denied, restricted
}

struct VoiceInputAccessMessage: Equatable {
    let title: String
    let body: String
    let showsSettingsButton: Bool

    static let microphoneOff = VoiceInputAccessMessage(
        title: "Turn on the microphone",
        body: "Parslia needs the microphone for voice input. Open Settings, tap Parslia, and turn the microphone on.",
        showsSettingsButton: true
    )
    static let speechOff = VoiceInputAccessMessage(
        title: "Turn on speech recognition",
        body: "Parslia needs speech recognition to turn what you say into kitchen commands. Open Settings, tap Parslia, and turn Speech Recognition on.",
        showsSettingsButton: true
    )
    static let voiceInputOff = VoiceInputAccessMessage(
        title: "Turn on voice input",
        body: "Parslia needs the microphone and speech recognition for voice input. Open Settings, tap Parslia, and turn both on.",
        showsSettingsButton: true
    )
    static let speechRestricted = VoiceInputAccessMessage(
        title: "Speech recognition is restricted",
        body: "Speech recognition is restricted on this device, so voice input cannot start. A parent or the device manager can allow it from Settings.",
        showsSettingsButton: true
    )
    static let microphoneOffWhileSpeechRestricted = VoiceInputAccessMessage(
        title: "Voice input is unavailable",
        body: "The microphone is off, and speech recognition is restricted on this device. Turn the microphone on in Settings under Parslia. A parent or the device manager has to allow speech recognition.",
        showsSettingsButton: true
    )
    static let couldNotStart = VoiceInputAccessMessage(
        title: "Voice input did not start",
        body: "Parslia already has microphone and speech recognition access, but listening did not start. Wait a moment and try voice input again.",
        showsSettingsButton: false
    )
}

enum VoiceInputAccessDecision: Equatable {
    case request(microphone: Bool, speech: Bool)
    case startListening
    case showSettings(VoiceInputAccessMessage)
}

enum VoiceInputAccess {
    static func decision(record: VoiceRecordPermission, speech: VoiceSpeechPermission) -> VoiceInputAccessDecision {
        if let message = blockingMessage(record: record, speech: speech) {
            return .showSettings(message)
        }
        let needsMicrophone = record != .granted
        let needsSpeech = speech != .authorized
        if needsMicrophone || needsSpeech {
            return .request(microphone: needsMicrophone, speech: needsSpeech)
        }
        return .startListening
    }

    private static func blockingMessage(
        record: VoiceRecordPermission,
        speech: VoiceSpeechPermission
    ) -> VoiceInputAccessMessage? {
        if speech == .restricted && record == .denied {
            return .microphoneOffWhileSpeechRestricted
        }
        if speech == .restricted {
            return .speechRestricted
        }
        if record == .denied && speech == .denied {
            return .voiceInputOff
        }
        if record == .denied {
            return .microphoneOff
        }
        if speech == .denied {
            return .speechOff
        }
        return nil
    }
}

struct VoiceAudioSessionConfiguration: Equatable {
    var category: AVAudioSession.Category
    var mode: AVAudioSession.Mode
    var options: AVAudioSession.CategoryOptions

    /// iPad has no earpiece. `playAndRecord` without the speaker option routes
    /// to a receiver that is not there, so voice input and spoken replies fail.
    static let voiceInput = VoiceAudioSessionConfiguration(
        category: .playAndRecord,
        mode: .default,
        options: [.defaultToSpeaker, .allowBluetoothHFP]
    )

    static func configuration(for idiom: UIUserInterfaceIdiom) -> VoiceAudioSessionConfiguration {
        _ = idiom
        return voiceInput
    }

    static func shouldForceSpeaker(outputPortTypes: [AVAudioSession.Port]) -> Bool {
        let external: Set<AVAudioSession.Port> = [
            .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .headphones, .headsetMic,
            .usbAudio, .carAudio, .airPlay
        ]
        return !outputPortTypes.contains(where: external.contains)
    }

    static func activateForVoiceInput() {
        let session = AVAudioSession.sharedInstance()
        let configuration = configuration(for: UIDevice.current.userInterfaceIdiom)
        do {
            try session.setCategory(configuration.category, mode: configuration.mode, options: configuration.options)
            try session.setActive(true)
            if shouldForceSpeaker(outputPortTypes: session.currentRoute.outputs.map(\.portType)) {
                try session.overrideOutputAudioPort(.speaker)
            }
        } catch {
            // Recognition can still start from the session WebKit activates.
        }
    }
}

struct VoiceInputPermissionClient {
    var recordPermission: () -> VoiceRecordPermission
    var speechPermission: () -> VoiceSpeechPermission
    var requestRecord: () async -> VoiceRecordPermission
    var requestSpeech: () async -> VoiceSpeechPermission
    var activateAudioSession: () -> Void

    @MainActor
    static let live = VoiceInputPermissionClient(
        recordPermission: { VoicePermissionStatus.record(AVAudioApplication.shared.recordPermission) },
        speechPermission: { VoicePermissionStatus.speech(SFSpeechRecognizer.authorizationStatus()) },
        requestRecord: {
            let granted = await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
            }
            return granted ? .granted : .denied
        },
        requestSpeech: {
            let status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            return VoicePermissionStatus.speech(status)
        },
        activateAudioSession: { VoiceAudioSessionConfiguration.activateForVoiceInput() }
    )
}

enum VoicePermissionStatus {
    static func currentRecord() -> VoiceRecordPermission {
        record(AVAudioApplication.shared.recordPermission)
    }

    static func currentSpeech() -> VoiceSpeechPermission {
        speech(SFSpeechRecognizer.authorizationStatus())
    }

    static func record(_ permission: AVAudioApplication.recordPermission) -> VoiceRecordPermission {
        switch permission {
        case .undetermined: .undetermined
        case .denied: .denied
        case .granted: .granted
        @unknown default: .denied
        }
    }

    static func speech(_ status: SFSpeechRecognizerAuthorizationStatus) -> VoiceSpeechPermission {
        switch status {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .restricted: .restricted
        case .authorized: .authorized
        @unknown default: .denied
        }
    }
}

@MainActor
enum VoiceInputPreparation {
    static func prepare() async -> VoiceInputAccessDecision {
        await prepare(using: .live)
    }

    static func prepare(using client: VoiceInputPermissionClient) async -> VoiceInputAccessDecision {
        let record = client.recordPermission()
        let speech = client.speechPermission()
        let initial = VoiceInputAccess.decision(record: record, speech: speech)
        guard case .request(let microphone, let needsSpeech) = initial else {
            if case .startListening = initial {
                client.activateAudioSession()
            }
            return initial
        }

        var resolvedRecord = record
        var resolvedSpeech = speech
        if microphone {
            resolvedRecord = await client.requestRecord()
        }
        if needsSpeech && resolvedRecord != .denied {
            resolvedSpeech = await client.requestSpeech()
        }
        let resolved = VoiceInputAccess.decision(record: resolvedRecord, speech: resolvedSpeech)
        switch resolved {
        case .startListening:
            client.activateAudioSession()
            return .startListening
        case .showSettings:
            return resolved
        case .request:
            return .showSettings(.voiceInputOff)
        }
    }
}

enum VoiceInputSettings {
    static var settingsURL: URL {
        URL(string: UIApplication.openSettingsURLString)!
    }

    @MainActor
    static func open() {
        UIApplication.shared.open(settingsURL)
    }
}

enum WebCaptureKind: Equatable {
    case microphone, camera, cameraAndMicrophone
}

enum WebMediaCaptureChoice: Equatable {
    case grant, deny, showSettings(VoiceInputAccessMessage)
}

enum WebMediaCapturePolicy {
    static func choice(
        scheme: String?,
        host: String?,
        port: Int,
        kind: WebCaptureKind,
        record: VoiceRecordPermission,
        appHost: String
    ) -> WebMediaCaptureChoice {
        let allowedOrigin = scheme == "https" && host == appHost && (port == 0 || port == 443)
        guard allowedOrigin else { return .deny }
        switch kind {
        case .camera:
            return .grant
        case .microphone, .cameraAndMicrophone:
            if record == .denied { return .showSettings(.microphoneOff) }
            return .grant
        }
    }
}

enum VoiceInputScript {
    static func source(appHost: String, handlerName: String) -> String {
        """
        if (window.location.hostname === "\(appHost)") {
          try {
            const Ctor = window.SpeechRecognition || window.webkitSpeechRecognition;
            if (Ctor && !Ctor.prototype.parsliaVoiceWrapped) {
              const originalStart = Ctor.prototype.start;
              const pending = [];
              window.parsliaMicrophoneReady = function(granted) {
                const waiters = pending.splice(0, pending.length);
                if (!granted) return;
                waiters.forEach(function(recognition) {
                  try { originalStart.call(recognition); } catch (e) {}
                });
              };
              Ctor.prototype.start = function() {
                pending.push(this);
                try {
                  window.webkit.messageHandlers.\(handlerName).postMessage({action: "prepare"});
                } catch (e) {
                  pending.pop();
                  try { originalStart.call(this); } catch (err) {}
                }
              };
              Ctor.prototype.parsliaVoiceWrapped = true;
              try {
                Object.defineProperty(Ctor.prototype, "onerror", {
                  configurable: true,
                  enumerable: true,
                  set: function(handler) {
                    Object.defineProperty(this, "onerror", {
                      configurable: true,
                      enumerable: true,
                      writable: true,
                      value: function(event) {
                        const blocked = event && (event.error === "not-allowed" || event.error === "service-not-allowed");
                        if (blocked) {
                          try {
                            window.webkit.messageHandlers.\(handlerName).postMessage({action: "denied"});
                          } catch (e) {}
                          if (typeof handler === "function") handler.call(this, {error: "aborted"});
                          return;
                        }
                        if (typeof handler === "function") handler.call(this, event);
                      }
                    });
                  }
                });
              } catch (e) {}
            }
          } catch (e) {}
        }
        """
    }
}
