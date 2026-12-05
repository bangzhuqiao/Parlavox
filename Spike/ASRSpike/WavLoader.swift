// 最小 16kHz mono Float32 WAV loader（约 40 行，不 import 主模块）
// 非 16kHz 输入直接 fatalError：转换交给外部 `afconvert -f WAVE -d LEF32@16000 input.wav output.wav`

import Foundation

struct WavFile {
    let samples: [Float]        // 16kHz mono PCM
    let durationSeconds: Double
}

func loadWav(path: String) -> WavFile {
    guard let data = FileManager.default.contents(atPath: path) else {
        fatalError("Cannot read file: \(path)")
    }
    return data.withUnsafeBytes { raw in
        let ptr = raw.bindMemory(to: UInt8.self)
        func u16(_ offset: Int) -> UInt16 {
            UInt16(ptr[offset]) | (UInt16(ptr[offset+1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(ptr[offset]) | (UInt32(ptr[offset+1]) << 8) |
            (UInt32(ptr[offset+2]) << 16) | (UInt32(ptr[offset+3]) << 24)
        }
        // RIFF header validation
        guard ptr.count > 44,
              String(bytes: [ptr[0],ptr[1],ptr[2],ptr[3]], encoding: .ascii) == "RIFF",
              String(bytes: [ptr[8],ptr[9],ptr[10],ptr[11]], encoding: .ascii) == "WAVE"
        else { fatalError("Not a WAV file: \(path)") }

        let channels   = Int(u16(22))
        let sampleRate = Int(u32(24))
        let bitsPerSample = Int(u16(34))

        guard sampleRate == 16000 else {
            fatalError("Expected 16000 Hz, got \(sampleRate) Hz. Convert with: afconvert -f WAVE -d LEF32@16000 '\(path)' out.wav")
        }
        guard channels == 1 else { fatalError("Expected mono, got \(channels) channels") }

        // Find "data" chunk
        var offset = 36
        while offset + 8 < ptr.count {
            let tag = String(bytes: [ptr[offset],ptr[offset+1],ptr[offset+2],ptr[offset+3]], encoding: .ascii) ?? ""
            let chunkSize = Int(u32(offset + 4))
            if tag == "data" {
                let dataStart = offset + 8
                var samples: [Float]
                if bitsPerSample == 32 {
                    samples = (0..<chunkSize/4).map { i in
                        let bits = UInt32(ptr[dataStart+i*4]) | (UInt32(ptr[dataStart+i*4+1]) << 8) |
                                   (UInt32(ptr[dataStart+i*4+2]) << 16) | (UInt32(ptr[dataStart+i*4+3]) << 24)
                        return Float(bitPattern: bits)
                    }
                } else if bitsPerSample == 16 {
                    samples = (0..<chunkSize/2).map { i in
                        let s = Int16(bitPattern: u16(dataStart + i*2))
                        return Float(s) / 32768.0
                    }
                } else {
                    fatalError("Unsupported bits-per-sample: \(bitsPerSample)")
                }
                return WavFile(samples: samples, durationSeconds: Double(samples.count) / 16000.0)
            }
            offset += 8 + chunkSize
        }
        fatalError("No 'data' chunk found in WAV file")
    }
}
