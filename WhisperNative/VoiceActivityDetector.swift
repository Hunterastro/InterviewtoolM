import Foundation
import Accelerate

class VoiceActivityDetector {
    var threshold: Float

    private let hangoverMax: Int
    private let activationBlocksRequired: Int
    private var hangoverCount: Int = 0
    private var activationCount: Int = 0

    init(
        threshold: Float = 0.015,
        hangoverMax: Int = 5,
        activationBlocksRequired: Int = 1
    ) {
        self.threshold = threshold
        self.hangoverMax = hangoverMax
        self.activationBlocksRequired = activationBlocksRequired
    }

    func hasSpeech(in frames: [Float]) -> Bool {
        guard !frames.isEmpty else { return false }

        var rms: Float = 0
        vDSP_rmsqv(frames, 1, &rms, vDSP_Length(frames.count))

        if rms > threshold {
            activationCount += 1

            if activationCount >= activationBlocksRequired {
                hangoverCount = hangoverMax
                return true
            }

            return false
        }

        activationCount = 0

        if hangoverCount > 0 {
            hangoverCount -= 1
            return true
        }

        return false
    }

    func adjustThreshold(_ newThreshold: Float) {
        threshold = newThreshold
    }

    func reset() {
        hangoverCount = 0
        activationCount = 0
    }
}
