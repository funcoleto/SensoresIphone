import Foundation
import AVFoundation
import SensoresCore

final class AudioCaptureService {
    private let audioEngine = AVAudioEngine()
    private var isCapturing = false
    private let onAudioFrame: ([Float]) -> Void
    
    init(onAudioFrame: @escaping ([Float]) -> Void) {
        self.onAudioFrame = onAudioFrame
    }
    
    func start() {
        guard !isCapturing else { return }
        
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        } catch {
            print("Error al configurar AVAudioSession: \(error)")
            return
        }
        
        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] (buffer, _) in
            guard let channelData = buffer.floatChannelData else { return }
            let frameLength = Int(buffer.frameLength)
            let channelDataPointer = channelData.pointee
            
            let samples = Array(UnsafeBufferPointer(start: channelDataPointer, count: frameLength))
            // Enviar los frames recolectados
            self?.onAudioFrame(samples)
        }
        
        do {
            try audioEngine.start()
            isCapturing = true
        } catch {
            print("No se pudo iniciar AVAudioEngine: \(error)")
        }
    }
    
    func stop() {
        guard isCapturing else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        isCapturing = false
    }
}
