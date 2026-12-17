import AVFoundation
import UIKit
import XCTest
@testable import Parslia

@MainActor
final class VoiceInputAccessTests: XCTestCase {
    func testFirstVoiceUseAsksThenListensAfterBothPermissions() async {
        var record = VoiceRecordPermission.undetermined
        var speech = VoiceSpeechPermission.notDetermined
        var askedForMicrophone = false
        var askedForSpeech = false
        var activated = false
        let decision = await VoiceInputPreparation.prepare(using: VoiceInputPermissionClient(
            recordPermission: { record },
            speechPermission: { speech },
            requestRecord: {
                askedForMicrophone = true
                record = .granted
                return .granted
            },
            requestSpeech: {
                XCTAssertTrue(askedForMicrophone)
                askedForSpeech = true
                speech = .authorized
                return .authorized
            },
            activateAudioSession: { activated = true }
        ))
        XCTAssertEqual(decision, .startListening)
        XCTAssertTrue(askedForMicrophone)
        XCTAssertTrue(askedForSpeech)
        XCTAssertTrue(activated)
    }

    func testGrantedPermissionsSkipThePromptAndStillOpenTheAudioSession() async {
        var asked = false
        var activated = false
        let decision = await VoiceInputPreparation.prepare(using: client(
            record: .granted,
            speech: .authorized,
            requestRecord: { asked = true; return .granted },
            requestSpeech: { asked = true; return .authorized },
            activate: { activated = true }
        ))
        XCTAssertEqual(decision, .startListening)
        XCTAssertFalse(asked)
        XCTAssertTrue(activated)
    }

    func testDenyingTheMicrophonePromptExplainsSettingsAndSkipsSpeech() async {
        var askedForSpeech = false
        let decision = await VoiceInputPreparation.prepare(using: client(
            record: .undetermined,
            speech: .notDetermined,
            requestRecord: { .denied },
            requestSpeech: { askedForSpeech = true; return .authorized },
            activate: { XCTFail("denied voice input must not start the audio session") }
        ))
        XCTAssertEqual(decision, .showSettings(.microphoneOff))
        XCTAssertFalse(askedForSpeech)
        XCTAssertTrue(VoiceInputAccessMessage.microphoneOff.showsSettingsButton)
        XCTAssertTrue(VoiceInputAccessMessage.microphoneOff.body.contains("Settings"))
    }

    func testDenyingSpeechRecognitionShowsSettingsWithoutListening() async {
        let decision = await VoiceInputPreparation.prepare(using: client(
            record: .undetermined,
            speech: .notDetermined,
            requestRecord: { .granted },
            requestSpeech: { .denied },
            activate: { XCTFail("denied speech recognition must not start the audio session") }
        ))
        XCTAssertEqual(decision, .showSettings(.speechOff))
        XCTAssertTrue(VoiceInputAccessMessage.speechOff.body.contains("Speech Recognition"))
    }

    func testExistingDenialDoesNotPromptAgain() async {
        var asked = false
        let decision = await VoiceInputPreparation.prepare(using: client(
            record: .denied,
            speech: .denied,
            requestRecord: { asked = true; return .denied },
            requestSpeech: { asked = true; return .denied },
            activate: { XCTFail("denied voice input must not start the audio session") }
        ))
        XCTAssertEqual(decision, .showSettings(.voiceInputOff))
        XCTAssertFalse(asked)
    }

    func testRestrictedSpeechTellsTheUserHowToAllowIt() async {
        let decision = await VoiceInputPreparation.prepare(using: client(
            record: .granted,
            speech: .restricted,
            requestRecord: { .granted },
            requestSpeech: { .authorized },
            activate: { XCTFail("restricted speech recognition must not start the audio session") }
        ))
        XCTAssertEqual(decision, .showSettings(.speechRestricted))
        XCTAssertTrue(VoiceInputAccessMessage.speechRestricted.showsSettingsButton)
    }

    func testIPadAndIPhoneVoiceSessionsUseTheSpeaker() {
        for idiom in [UIUserInterfaceIdiom.phone, .pad] {
            let configuration = VoiceAudioSessionConfiguration.configuration(for: idiom)
            XCTAssertEqual(configuration.category, .playAndRecord)
            XCTAssertEqual(configuration.mode, .default)
            XCTAssertTrue(configuration.options.contains(.defaultToSpeaker))
            XCTAssertTrue(configuration.options.contains(.allowBluetoothHFP))
        }
        XCTAssertTrue(VoiceAudioSessionConfiguration.shouldForceSpeaker(outputPortTypes: []))
        XCTAssertTrue(VoiceAudioSessionConfiguration.shouldForceSpeaker(outputPortTypes: [.builtInSpeaker]))
        XCTAssertTrue(VoiceAudioSessionConfiguration.shouldForceSpeaker(outputPortTypes: [.builtInReceiver]))
        XCTAssertFalse(VoiceAudioSessionConfiguration.shouldForceSpeaker(outputPortTypes: [.headphones]))
        XCTAssertFalse(VoiceAudioSessionConfiguration.shouldForceSpeaker(outputPortTypes: [.bluetoothHFP]))
    }

    func testMediaCaptureGrantsTheAppMicrophoneAndRefusesOtherSites() {
        let host = "parslia-kitchen-os-667132.onhercules.app"
        XCTAssertEqual(
            WebMediaCapturePolicy.choice(scheme: "https", host: host, port: 443, kind: .microphone, record: .undetermined, appHost: host),
            .grant
        )
        XCTAssertEqual(
            WebMediaCapturePolicy.choice(scheme: "https", host: host, port: 0, kind: .cameraAndMicrophone, record: .granted, appHost: host),
            .grant
        )
        XCTAssertEqual(
            WebMediaCapturePolicy.choice(scheme: "https", host: host, port: 443, kind: .microphone, record: .denied, appHost: host),
            .showSettings(.microphoneOff)
        )
        XCTAssertEqual(
            WebMediaCapturePolicy.choice(scheme: "https", host: "evil.example", port: 443, kind: .microphone, record: .granted, appHost: host),
            .deny
        )
        XCTAssertEqual(
            WebMediaCapturePolicy.choice(scheme: "http", host: host, port: 80, kind: .microphone, record: .granted, appHost: host),
            .deny
        )
        XCTAssertEqual(
            WebMediaCapturePolicy.choice(scheme: "https", host: host, port: 8443, kind: .camera, record: .granted, appHost: host),
            .deny
        )
    }

    func testVoiceScriptAsksNativeBeforeStartingRecognition() {
        let script = ParsliaWebView.voiceInputScript
        XCTAssertTrue(script.contains("window.location.hostname === \"\(ParsliaWebView.appHost)\""))
        XCTAssertTrue(script.contains("window.webkit.messageHandlers.parsliaMicrophone.postMessage({action: \"prepare\"})"))
        XCTAssertTrue(script.contains("window.parsliaMicrophoneReady"))
        XCTAssertTrue(script.contains("service-not-allowed"))
        XCTAssertTrue(script.contains("not-allowed"))
        XCTAssertFalse(script.contains("browser settings"))
        guard let ready = script.range(of: "window.parsliaMicrophoneReady"),
              let start = script.range(of: "originalStart.call") else {
            return XCTFail("voice script is missing the native permission handoff")
        }
        XCTAssertLessThan(ready.lowerBound, start.lowerBound)
    }

    func testSettingsButtonOpensTheAppSettingsPage() {
        XCTAssertEqual(VoiceInputSettings.settingsURL, URL(string: UIApplication.openSettingsURLString))
    }

    func testPrivacyStringsAndIPhoneBuildShipAboveTheRejectedBuild() throws {
        let iosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let project = try String(contentsOf: iosRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(project.contains("MARKETING_VERSION: \"1.0\""))
        XCTAssertTrue(project.contains("TARGETED_DEVICE_FAMILY: \"1\""))
        XCTAssertFalse(project.contains("TARGETED_DEVICE_FAMILY: \"1,2\""))
        XCTAssertTrue(project.contains("NSMicrophoneUsageDescription: \(VoicePrivacy.microphoneUsage)"))
        XCTAssertTrue(project.contains("NSSpeechRecognitionUsageDescription: \(VoicePrivacy.speechRecognitionUsage)"))
        XCTAssertFalse(VoicePrivacy.microphoneUsage.isEmpty)
        XCTAssertFalse(VoicePrivacy.speechRecognitionUsage.isEmpty)

        let plistData = try Data(contentsOf: iosRoot.appendingPathComponent("Parslia/Info.plist"))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        XCTAssertEqual(info["NSMicrophoneUsageDescription"] as? String, VoicePrivacy.microphoneUsage)
        XCTAssertEqual(info["NSSpeechRecognitionUsageDescription"] as? String, VoicePrivacy.speechRecognitionUsage)
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, "$(MARKETING_VERSION)")
        XCTAssertEqual(info["CFBundleVersion"] as? String, "$(CURRENT_PROJECT_VERSION)")

        let workflow = try String(contentsOf: iosRoot.deletingLastPathComponent().appendingPathComponent(".github/workflows/ios-cloud-build.yml"), encoding: .utf8)
        XCTAssertTrue(workflow.contains("CURRENT_PROJECT_VERSION=\"$GITHUB_RUN_NUMBER\""))
        XCTAssertTrue(workflow.contains("GITHUB_RUN_NUMBER\" -le 28"))
    }

    private func client(
        record: VoiceRecordPermission,
        speech: VoiceSpeechPermission,
        requestRecord: @escaping () async -> VoiceRecordPermission,
        requestSpeech: @escaping () async -> VoiceSpeechPermission,
        activate: @escaping () -> Void
    ) -> VoiceInputPermissionClient {
        VoiceInputPermissionClient(
            recordPermission: { record },
            speechPermission: { speech },
            requestRecord: requestRecord,
            requestSpeech: requestSpeech,
            activateAudioSession: activate
        )
    }
}
