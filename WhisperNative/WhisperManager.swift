import Foundation
import SwiftUI
import Combine

final class WhisperManager: ObservableObject {
    @Published var finalText: String = ""
    @Published var stablePartialText: String = ""
    @Published var unstablePartialText: String = ""
    @Published var statusText: String = "未连接"
    @Published var errorMessage: String = ""
    @Published var clientID: String = ""

    private static let chunkFrameCount = 3_200
    private static let finalizationSilenceThresholdMS = 900
    private static let partialPromotionCharacterThreshold = 120
    private static let punctuationCharacterSet = CharacterSet(charactersIn: "，。！？；：、,.!?;:~…")

    private let streamName: String
    private let processingQueue: DispatchQueue
    private let realtimeService: RealtimeASRService

    private var pendingFrames: [Float] = []
    private var lastCommittedServerText: String = ""
    private var lastCommittedDisplayText: String = ""
    private var pendingStableText: String = ""
    private var pendingUnstableText: String = ""
    private var lastTrailingSilenceMS: Int = 0
    private var pendingSpeechBoundary = false
    private var committedTranscriptText: String = ""
    private var currentLiveText: String = ""
    private var lastNonPunctuationLiveText: String = ""

    init(streamName: String = "转写流") {
        self.streamName = streamName
        self.processingQueue = DispatchQueue(label: "com.whispernative.viewmodel.\(UUID().uuidString)")
        self.realtimeService = RealtimeASRService(streamName: streamName)
        self.clientID = realtimeService.clientID
        bindServiceCallbacks()
    }

    func startSession(baseURLString: String) async throws {
        try await realtimeService.connect(baseURLString: baseURLString)

        await MainActor.run {
            self.clientID = self.realtimeService.clientID
            self.errorMessage = ""
        }
    }

    func stopSession() async {
        flushAudio()
        finalizeCurrentUtteranceIfNeeded()
        await realtimeService.disconnect(sendFinalize: true)

        await MainActor.run {
            self.statusText = "未连接"
            self.stablePartialText = ""
            self.unstablePartialText = ""
            self.currentLiveText = ""
            self.refreshDisplayedTranscript()
        }
    }

    func enqueueAudioFrames(_ frames: [Float]) {
        guard !frames.isEmpty else { return }

        processingQueue.async { [weak self] in
            guard let self else { return }
            self.pendingFrames.append(contentsOf: frames)
            self.drainPendingFrames(forceFlush: false)
        }
    }

    func flushAudio() {
        processingQueue.sync {
            drainPendingFrames(forceFlush: true)
        }
    }

    func showConfigurationError(_ message: String) {
        Task { @MainActor in
            self.errorMessage = message
            self.statusText = "配置错误"
        }
    }

    func markSpeechEnded() {
        pendingSpeechBoundary = true
        finalizeCurrentUtteranceIfNeeded()
    }

    private func bindServiceCallbacks() {
        realtimeService.onStatusChange = { [weak self] status in
            Task { @MainActor in
                self?.statusText = status
                self?.clientID = self?.realtimeService.clientID ?? ""
            }
        }

        realtimeService.onReady = { [weak self] message in
            Task { @MainActor in
                self?.statusText = "服务端就绪"
                self?.clientID = message.clientID ?? self?.realtimeService.clientID ?? ""
            }
        }

        realtimeService.onStarted = { [weak self] _ in
            guard let self else { return }

            Task { @MainActor in
                self.statusText = "实时转写中"
                self.errorMessage = ""
            }

            self.processingQueue.async {
                self.drainPendingFrames(forceFlush: false)
            }
        }

        realtimeService.onPartial = { [weak self] message in
            self?.handlePartial(message)
        }

        realtimeService.onFinal = { [weak self] message in
            self?.handleFinal(message)
        }

        realtimeService.onError = { [weak self] message in
            Task { @MainActor in
                self?.errorMessage = message
            }
        }
    }

    private func handlePartial(_ message: RealtimeServerMessage) {
        let committedText = committedServerText(from: message)
        let stableText = sanitizeDisplayText(
            message.stablePartialText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )
        let unstableText = sanitizeDisplayText(
            message.unstablePartialText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )
        let trailingSilenceMS = message.vad?.trailingSilenceMS ?? 0
        let liveCandidate = bestLiveCandidate(
            stableText: stableText,
            unstableText: unstableText,
            committedText: committedText
        )
        var liveDisplayText = sanitizeDisplayText(
            incrementalSegment(from: liveCandidate, previousCommitted: lastCommittedDisplayText)
        )

        if shouldSuppressLiveUpdate(liveDisplayText) {
            liveDisplayText = currentLiveText
        } else if !liveDisplayText.isEmpty {
            lastNonPunctuationLiveText = liveDisplayText
        }

        clientID = message.clientID ?? realtimeService.clientID
        lastCommittedServerText = committedText
        pendingStableText = stableText
        pendingUnstableText = unstableText
        lastTrailingSilenceMS = trailingSilenceMS

        Task { @MainActor in
            self.stablePartialText = stableText
            self.unstablePartialText = unstableText
            self.currentLiveText = liveDisplayText
            self.refreshDisplayedTranscript()
        }

        if shouldPromoteStableToFinal(stableText: stableText, trailingSilenceMS: trailingSilenceMS) {
            finalizeCurrentUtteranceIfNeeded()
        }
    }

    private func handleFinal(_ message: RealtimeServerMessage) {
        let committedText = committedServerText(from: message)
        let candidateText = bestFinalCandidate(from: message, committedText: committedText)

        clientID = message.clientID ?? realtimeService.clientID
        lastCommittedServerText = committedText
        pendingStableText = candidateText
        pendingUnstableText = ""

        Task { @MainActor in
            self.stablePartialText = candidateText
            self.unstablePartialText = ""
            self.currentLiveText = candidateText
            self.refreshDisplayedTranscript()
        }

        finalizeCurrentUtteranceIfNeeded(force: true)
    }

    private func committedServerText(from message: RealtimeServerMessage) -> String {
        if let finalText = message.finalText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !finalText.isEmpty {
            return finalText
        }

        if let text = message.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return text
        }

        return lastCommittedServerText
    }

    private func sanitizeDisplayText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let fillerOnlySet: Set<String> = [
            "嗯", "嗯嗯", "呃", "呃呃", "啊", "啊啊", "额", "唔", "哦", "噢"
        ]

        if fillerOnlySet.contains(trimmed) {
            return ""
        }

        let patterns = [
            #"(?:(?<=^)|(?<=[，。！？、,.!\?\s]))(?:嗯+|呃+|啊+|额+|唔+|哦+|噢+)(?:(?=$)|(?=[，。！？、,.!\?\s]))"#,
            #"\s{2,}"#
        ]

        var cleaned = trimmed

        if let fillerRegex = try? NSRegularExpression(pattern: patterns[0]) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = fillerRegex.stringByReplacingMatches(
                in: cleaned,
                options: [],
                range: range,
                withTemplate: ""
            )
        }

        if let spaceRegex = try? NSRegularExpression(pattern: patterns[1]) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = spaceRegex.stringByReplacingMatches(
                in: cleaned,
                options: [],
                range: range,
                withTemplate: " "
            )
        }

        if streamName == "系统音",
           let leadingRepeatRegex = try? NSRegularExpression(pattern: #"^(?:嗯+|呃+|啊+|额+|唔+|哦+|噢+)[，。！？、,.!\?\s]*"#) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = leadingRepeatRegex.stringByReplacingMatches(
                in: cleaned,
                options: [],
                range: range,
                withTemplate: ""
            )
        }

        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func bestFinalCandidate(from message: RealtimeServerMessage, committedText: String) -> String {
        let finalCandidate = sanitizeDisplayText(
            message.finalText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )

        if !finalCandidate.isEmpty {
            return finalCandidate
        }

        let stableCandidate = sanitizeDisplayText(
            message.stablePartialText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )

        if !stableCandidate.isEmpty {
            return stableCandidate
        }

        return sanitizeDisplayText(committedText)
    }

    private func bestLiveCandidate(stableText: String, unstableText: String, committedText: String) -> String {
        if !stableText.isEmpty || !unstableText.isEmpty {
            return stableText + unstableText
        }

        if !stableText.isEmpty {
            return stableText
        }

        if !unstableText.isEmpty {
            return unstableText
        }

        return sanitizeDisplayText(committedText)
    }

    private func shouldPromoteStableToFinal(stableText: String, trailingSilenceMS: Int) -> Bool {
        guard !stableText.isEmpty else { return false }

        if pendingSpeechBoundary {
            return true
        }

        if trailingSilenceMS >= Self.finalizationSilenceThresholdMS {
            return true
        }

        if stableText.count >= Self.partialPromotionCharacterThreshold,
           trailingSilenceMS >= Self.finalizationSilenceThresholdMS / 2 {
            return true
        }

        return false
    }

    private func finalizeCurrentUtteranceIfNeeded(force: Bool = false) {
        let candidate = sanitizeDisplayText(
            !pendingStableText.isEmpty ? pendingStableText : currentLiveText
        )

        guard !candidate.isEmpty else {
            pendingSpeechBoundary = false
            return
        }

        if !force,
           !pendingSpeechBoundary,
           lastTrailingSilenceMS < Self.finalizationSilenceThresholdMS,
           candidate.count < Self.partialPromotionCharacterThreshold {
            return
        }

        let incremental = sanitizeDisplayText(
            incrementalSegment(from: candidate, previousCommitted: lastCommittedDisplayText)
        )

        let finalSegment = !incremental.isEmpty ? incremental : currentLiveText.isEmpty ? candidate : currentLiveText
        let normalizedSegments = segmentUtterance(finalSegment)
        guard !normalizedSegments.isEmpty else {
            pendingSpeechBoundary = false
            return
        }

        lastCommittedDisplayText = candidate
        pendingStableText = ""
        pendingUnstableText = ""
        pendingSpeechBoundary = false
        lastTrailingSilenceMS = 0
        currentLiveText = ""
        lastNonPunctuationLiveText = ""

        Task { @MainActor in
            let timestamp = Date().formatted(date: .omitted, time: .shortened)
            for segment in normalizedSegments {
                self.committedTranscriptText += "[\(timestamp)] \(segment)\n"
            }

            self.stablePartialText = ""
            self.unstablePartialText = ""
            self.refreshDisplayedTranscript()
        }
    }

    private func segmentUtterance(_ text: String) -> [String] {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }

        let punctuationPattern = #"(?<=[。！？!?；;])"#
        let clauses: [String]

        if let regex = try? NSRegularExpression(pattern: punctuationPattern) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            var result: [String] = []
            var lastIndex = cleaned.startIndex

            regex.enumerateMatches(in: cleaned, options: [], range: range) { match, _, _ in
                guard let match, let matchRange = Range(match.range, in: cleaned) else { return }
                let piece = String(cleaned[lastIndex..<matchRange.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty {
                    result.append(piece)
                }
                lastIndex = matchRange.upperBound
            }

            let tail = String(cleaned[lastIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                result.append(tail)
            }

            clauses = result
        } else {
            clauses = [cleaned]
        }

        return mergeShortClauses(clauses)
    }

    private func mergeShortClauses(_ clauses: [String]) -> [String] {
        var merged: [String] = []
        var buffer = ""

        for clause in clauses {
            if buffer.isEmpty {
                buffer = clause
            } else if buffer.count < 12 {
                buffer += clause
            } else {
                merged.append(buffer)
                buffer = clause
            }
        }

        if !buffer.isEmpty {
            merged.append(buffer)
        }

        return merged.filter { !isPunctuationOnly($0) }
    }

    private func incrementalSegment(from latestText: String, previousCommitted: String) -> String {
        let latest = latestText.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = previousCommitted.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !latest.isEmpty else { return "" }
        guard !previous.isEmpty else { return latest }

        if latest == previous {
            return ""
        }

        if latest.hasPrefix(previous) {
            return String(latest.dropFirst(previous.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let overlap = longestOverlapLength(previous: previous, next: latest)
        if overlap > 0 {
            return String(latest.dropFirst(overlap)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return latest
    }

    private func longestOverlapLength(previous: String, next: String) -> Int {
        let maxOverlap = min(previous.count, next.count)
        guard maxOverlap > 0 else { return 0 }

        for length in stride(from: maxOverlap, through: 1, by: -1) {
            if String(previous.suffix(length)) == String(next.prefix(length)) {
                return length
            }
        }

        return 0
    }

    private func drainPendingFrames(forceFlush: Bool) {
        guard realtimeService.canSendAudio else { return }

        while pendingFrames.count >= Self.chunkFrameCount {
            let chunk = Array(pendingFrames.prefix(Self.chunkFrameCount))
            pendingFrames.removeFirst(Self.chunkFrameCount)
            send(chunk)
        }

        if forceFlush, !pendingFrames.isEmpty {
            let remaining = pendingFrames
            pendingFrames.removeAll()
            send(remaining)
        }
    }

    private func send(_ frames: [Float]) {
        guard !frames.isEmpty else { return }

        let data = Self.makePCM16Data(from: frames)
        Task {
            await realtimeService.sendAudioChunk(data)
        }
    }

    @MainActor
    private func refreshDisplayedTranscript() {
        if currentLiveText.isEmpty {
            finalText = committedTranscriptText
        } else if committedTranscriptText.isEmpty {
            finalText = "[进行中] \(currentLiveText)"
        } else {
            finalText = committedTranscriptText + "[进行中] \(currentLiveText)"
        }
    }

    private func shouldSuppressLiveUpdate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        if isPunctuationOnly(trimmed) {
            return true
        }

        if !lastNonPunctuationLiveText.isEmpty,
           let baseRange = trimmed.range(of: lastNonPunctuationLiveText),
           baseRange.lowerBound == trimmed.startIndex {
            let suffix = String(trimmed[baseRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if suffix.isEmpty || isPunctuationOnly(suffix) {
                return true
            }
        }

        return false
    }

    private func isPunctuationOnly(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let stripped = trimmed.unicodeScalars.filter { scalar in
            !Self.punctuationCharacterSet.contains(scalar) && !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }

        return stripped.isEmpty
    }

    private static func makePCM16Data(from frames: [Float]) -> Data {
        var data = Data(capacity: frames.count * MemoryLayout<Int16>.size)

        for sample in frames {
            let clamped = max(-1, min(1, sample))
            let scaled = clamped >= 0
                ? clamped * Float(Int16.max)
                : clamped * 32768.0
            var intSample = Int16(scaled).littleEndian
            withUnsafeBytes(of: &intSample) { bytes in
                data.append(contentsOf: bytes)
            }
        }

        return data
    }
}
