import Foundation
import AVFoundation

class MicCaptureManager: NSObject {
    private let audioEngine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var isRunning = false
    
    // Whisper 要求的 16kHz 格式
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    
    var onAudioData: (([Float]) -> Void)?

    func start() {
        guard !isRunning else { return }
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.inputFormat(forBus: 0)
        
        // 1. 初始化重采样转换器
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        
        // 2. 在输入节点安装“听音器” (Tap)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] (buffer, time) in
            guard let self = self, let converter = self.converter else { return }
            
            // 准备输出缓冲区
            let ratio = 16000.0 / inputFormat.sampleRate
            let outputCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio)
            guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: self.targetFormat, frameCapacity: outputCapacity) else { return }
            
            var error: NSError?
            let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                outStatus.pointee = .haveData
                return buffer
            }
            
            converter.convert(to: outputBuffer, error: &error, withInputFrom: inputBlock)
            
            if let floatData = outputBuffer.floatChannelData?[0] {
                let count = Int(outputBuffer.frameLength)
                let frameArray = Array(UnsafeBufferPointer(start: floatData, count: count))
                
                // 实时回调麦克风采样数据
                self.onAudioData?(frameArray)
            }
        }
        
        // 3. 启动引擎
        do {
            audioEngine.prepare()
            try audioEngine.start()
            isRunning = true
            print("🎙️ 麦克风采集已启动 (16kHz)")
        } catch {
            print("❌ 麦克风启动失败: \(error.localizedDescription)")
        }
    }

    func stop() {
        guard isRunning else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        isRunning = false
        print("🔘 麦克风已停止")
    }
}
