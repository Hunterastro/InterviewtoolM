import SwiftUI
import AVFoundation
import CoreGraphics

struct ContentView: View {
    @StateObject private var othersWhisper = WhisperManager(streamName: "系统音")
    @StateObject private var selfWhisper = WhisperManager(streamName: "麦克风")
    @AppStorage("qwenRealtimeBaseURL") private var qwenRealtimeBaseURL = "http://WINDOWS_IP:8000"
    
    private let sysEngine = AudioCaptureEngine()
    private let micEngine = MicCaptureManager()
    
    private let sysVAD = VoiceActivityDetector(threshold: 0.02, hangoverMax: 4, activationBlocksRequired: 2)
    private let micVAD = VoiceActivityDetector(threshold: 0.025, hangoverMax: 3, activationBlocksRequired: 2)
    
    @State private var isRunning = false
    @State private var sysEnabled = true
    @State private var micEnabled = true
    @State private var sysActive = false
    @State private var micActive = false
    @State private var sysWasActive = false
    @State private var micWasActive = false
    
    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack {
                    Toggle("系统音 (他人)", isOn: $sysEnabled).toggleStyle(.switch)
                        .disabled(isRunning)
                    Spacer().frame(width: 40)
                    Toggle("麦克风 (自己)", isOn: $micEnabled).toggleStyle(.switch)
                        .disabled(isRunning)
                    Spacer()
                    Text("Qwen3-ASR Realtime · Stable Client ID")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                HStack(spacing: 12) {
                    Text("Windows ASR").font(.subheadline).bold()
                    TextField("http://WINDOWS_IP:8000", text: $qwenRealtimeBaseURL)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isRunning)
                }
            }
            .padding().background(Color.secondary.opacity(0.05))

            HSplitView {
                TranscriptionPane(title: "对方发言", color: .blue, isActive: sysActive, manager: othersWhisper)
                TranscriptionPane(title: "我的发言", color: .green, isActive: micActive, manager: selfWhisper)
            }

            HStack(spacing: 20) {
                Button(action: toggleEngine) {
                    Label(isRunning ? "停止记录" : "开始转录",
                          systemImage: isRunning ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(isRunning ? .red : .blue)

                Button(action: forceTranscribe) {
                    Text("强制收录").frame(width: 80)
                }.buttonStyle(.bordered).disabled(!isRunning)
            }
            .padding()
        }
        .frame(width: 800, height: 600)
    }

    func toggleEngine() {
        if isRunning {
            isRunning = false
            sysEngine.stop()
            micEngine.stop()
            sysActive = false
            micActive = false
            sysWasActive = false
            micWasActive = false
            forceTranscribe()

            Task {
                await othersWhisper.stopSession()
                await selfWhisper.stopSession()
            }
        } else {
            setupCallbacks()

            Task {
                guard sysEnabled || micEnabled else {
                    othersWhisper.showConfigurationError("请至少开启一路音源")
                    return
                }

                do {
                    try await requestPermissionsIfNeeded()
                } catch {
                    othersWhisper.showConfigurationError(error.localizedDescription)
                    selfWhisper.showConfigurationError(error.localizedDescription)
                    return
                }

                do {
                    if sysEnabled {
                        try await othersWhisper.startSession(baseURLString: qwenRealtimeBaseURL)
                    }

                    if micEnabled {
                        try await selfWhisper.startSession(baseURLString: qwenRealtimeBaseURL)
                    }

                    await MainActor.run {
                        isRunning = true
                        sysWasActive = false
                        micWasActive = false
                    }

                    if sysEnabled {
                        await sysEngine.start()
                    }

                    if micEnabled {
                        micEngine.start()
                    }
                } catch {
                    await MainActor.run {
                        isRunning = false
                    }

                    othersWhisper.showConfigurationError(error.localizedDescription)
                    await othersWhisper.stopSession()
                    await selfWhisper.stopSession()
                }
            }
        }
    }

    func setupCallbacks() {
        sysVAD.reset()
        micVAD.reset()

        sysEngine.onAudioData = { frames in
            guard sysEnabled else { return }
            let active = sysVAD.hasSpeech(in: frames)
            DispatchQueue.main.async {
                self.sysActive = active

                if active {
                    self.othersWhisper.enqueueAudioFrames(frames)
                } else if self.sysWasActive {
                    self.othersWhisper.flushAudio()
                    self.othersWhisper.markSpeechEnded()
                }

                self.sysWasActive = active
            }
        }

        micEngine.onAudioData = { frames in
            guard micEnabled else { return }
            let active = micVAD.hasSpeech(in: frames)
            DispatchQueue.main.async {
                self.micActive = active

                if active {
                    self.selfWhisper.enqueueAudioFrames(frames)
                } else if self.micWasActive {
                    self.selfWhisper.flushAudio()
                    self.selfWhisper.markSpeechEnded()
                }

                self.micWasActive = active
            }
        }
    }

    func forceTranscribe() {
        othersWhisper.flushAudio()
        selfWhisper.flushAudio()
    }

    private func requestPermissionsIfNeeded() async throws {
        if micEnabled {
            let microphoneGranted = await requestMicrophonePermission()
            guard microphoneGranted else {
                throw PermissionError.microphoneDenied
            }
        }

        if sysEnabled {
            let screenStatus = await requestScreenRecordingPermission()
            switch screenStatus {
            case .granted:
                break
            case .grantedNeedsRestart:
                throw PermissionError.screenRecordingNeedsRestart
            case .denied:
                throw PermissionError.screenRecordingDenied
            }
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func requestScreenRecordingPermission() async -> ScreenRecordingPermissionStatus {
        if CGPreflightScreenCaptureAccess() {
            return .granted
        }

        let granted = CGRequestScreenCaptureAccess()
        if granted {
            return .grantedNeedsRestart
        }

        return .denied
    }
}

private enum ScreenRecordingPermissionStatus {
    case granted
    case grantedNeedsRestart
    case denied
}

private enum PermissionError: LocalizedError {
    case microphoneDenied
    case screenRecordingDenied
    case screenRecordingNeedsRestart

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "麦克风权限未授权，请在系统设置 > 隐私与安全性 > 麦克风 中允许 WhisperNative。"
        case .screenRecordingDenied:
            return "屏幕录制权限未授权，请在系统设置 > 隐私与安全性 > 屏幕与系统音频录制 中允许 WhisperNative。"
        case .screenRecordingNeedsRestart:
            return "已授予屏幕录制权限。macOS 需要你完全退出并重新打开 App 后，系统音采集才会生效。"
        }
    }
}

private struct TranscriptionPane: View {
    let title: String
    let color: Color
    let isActive: Bool

    @ObservedObject var manager: WhisperManager

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(isActive ? color : Color.gray.opacity(0.3)).frame(width: 8, height: 8)
                Text(title).font(.subheadline).bold().foregroundColor(color)
                Spacer()
                Text(manager.statusText).font(.caption2).foregroundColor(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            if !manager.clientID.isEmpty {
                Text("client_id: \(manager.clientID)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
            }

            if !manager.errorMessage.isEmpty {
                Text(manager.errorMessage)
                    .font(.caption2)
                    .foregroundColor(.red)
                    .padding(.horizontal, 10)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        textSection(
                            title: "Final",
                            text: manager.finalText,
                            placeholder: "等待最终文本..."
                        )

                        if !manager.stablePartialText.isEmpty || !manager.unstablePartialText.isEmpty {
                            Divider()

                            textSection(
                                title: "Stable Partial",
                                text: manager.stablePartialText,
                                placeholder: "等待稳定片段..."
                            )

                            textSection(
                                title: "Unstable Partial",
                                text: manager.unstablePartialText,
                                placeholder: "等待实时尾部..."
                            )
                        }
                    }
                    .padding()
                    .id("bottom")
                }
                .onChange(of: manager.finalText) { _, _ in
                    withAnimation {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
                .onChange(of: manager.stablePartialText) { _, _ in
                    withAnimation {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
                .onChange(of: manager.unstablePartialText) { _, _ in
                    withAnimation {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
            .background(color.opacity(0.03))
            .cornerRadius(10)
        }
        .padding(5)
    }

    @ViewBuilder
    private func textSection(title: String, text: String, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)

            Text(text.isEmpty ? placeholder : text)
                .font(.system(size: 14, design: .monospaced))
                .foregroundColor(text.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
