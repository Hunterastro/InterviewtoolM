import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreMedia

class AudioCaptureEngine: NSObject, SCStreamOutput {
    private var stream: SCStream?
    private var converter: AVAudioConverter?
    private var isCapturing = false
    
    // Whisper 固定的 16kHz 采样率要求
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    
    // ✅ 关键优化 1：创建一个专门的高优先级串行队列
    // 使用 .userInteractive 确保音频采集在系统调度中具有最高优先级，防止因 AI 推理导致的音频丢帧
    private let audioQueue = DispatchQueue(label: "com.whisper.audioCapture", qos: .userInteractive)
    
    var onAudioData: (([Float]) -> Void)?

    func start() async {
        guard !isCapturing else { return }
        print("📍 [打卡 1] 进入 start() 函数")
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            print("📍 [打卡 2] 成功获取屏幕内容列表")
            
            guard let display = content.displays.first else {
                print("❌ 错误：没找到显示器")
                return
            }
            
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            
            // 配置系统音采集。ScreenCaptureKit 仍要求有效的显示尺寸，不能传 0。
            config.capturesAudio = true
            config.captureMicrophone = false
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            config.queueDepth = 3
            config.width = max(display.width, 2)
            config.height = max(display.height, 2)
            
            stream = SCStream(filter: filter, configuration: config, delegate: nil)
            
            // ✅ 关键优化 3：将全局队列换成我们的专用高优先级队列
            try stream?.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            
            print("📍 [打卡 3] 准备请求系统权限并启动...")
            try await stream?.startCapture()
            isCapturing = true
            print("✅ [打卡 4] 系统采集流已成功开启！display: \(display.width)x\(display.height)")
            
        } catch {
            print("❌ 启动失败，原因：\(error.localizedDescription)")
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // 仅处理音频数据
        guard type == .audio, sampleBuffer.isValid else { return }
        
        guard let description = sampleBuffer.formatDescription else { return }
        let inputFormat = AVAudioFormat(cmAudioFormatDescription: description)
        
        // 动态初始化转换器
        if converter == nil {
            converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        }
        
        guard let converter = converter else { return }
        
        // 准备输入 Buffer
        let frameCount = AVAudioFrameCount(sampleBuffer.numSamples)
        guard let inputBus = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else { return }
        inputBus.frameLength = frameCount
        
        // 填充音频数据
        try? sampleBuffer.copyPCMData(fromRange: 0..<sampleBuffer.numSamples, into: inputBus.mutableAudioBufferList)
        
        // 准备输出 Buffer (降采样至 16kHz)
        let ratio = 16000.0 / inputFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(frameCount) * ratio)
        guard let outputBus = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else { return }
        
        var error: NSError?
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            outStatus.pointee = .haveData
            return inputBus
        }
        
        // 执行重采样转换
        converter.convert(to: outputBus, error: &error, withInputFrom: inputBlock)
        
        if let floatData = outputBus.floatChannelData?[0] {
            let count = Int(outputBus.frameLength)
            let frameArray = Array(UnsafeBufferPointer(start: floatData, count: count))
            
            // 只有在非静音或有数据时才向外传递，减少下游负担
            if frameArray.count > 0 {
                onAudioData?(frameArray)
            }
        }
    }
    
    // ✅ 补充：优雅停止功能
    func stop() {
        guard isCapturing || stream != nil else { return }
        stream?.stopCapture()
        isCapturing = false
        stream = nil
        converter = nil
        print("🔘 系统音采集已安全停止")
    }
}
