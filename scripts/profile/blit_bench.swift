// Times a texture -> shared buffer blit, the copy the GPU keypoint pyramids make (min of K).
// Usage: swift blit_bench.swift [width] [height]
import Foundation
import Metal

let width = CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1])! : 6000
let height = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 4000
let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: width,
                                                          height: height, mipmapped: false)
descriptor.storageMode = .private
let texture = device.makeTexture(descriptor: descriptor)!
let length = width * height * 4
let buffer = device.makeBuffer(length: length, options: .storageModeShared)!
var best = Double.infinity
for _ in 0..<30 {
    let commands = queue.makeCommandBuffer()!
    let blit = commands.makeBlitCommandEncoder()!
    blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
              sourceSize: MTLSize(width: width, height: height, depth: 1),
              to: buffer, destinationOffset: 0, destinationBytesPerRow: width * 4,
              destinationBytesPerImage: length)
    blit.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    best = min(best, commands.gpuEndTime - commands.gpuStartTime)
}
print("blit_bytes=\(length) best_seconds=\(best) bytes_per_second=\(Double(length) / best)")
