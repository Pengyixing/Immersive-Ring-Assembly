import CoreML
import CoreVideo
import Foundation

/// One photo supplies the rolled spherical batch and overlapping tangent views. Ordinary photos use only one view.
/// No inference service and no scene data leave the Mac.
nonisolated struct SingleFrameDepth {
    let panorama: Bool
    private var width: Int { panorama ? 1036 : 518 }
    private var height: Int { panorama ? 518 : 392 }
    func predict(in folder: URL, modelURL: URL, progress: @escaping @Sendable (String) -> Void) throws {
        let input = folder.appendingPathComponent(panorama ? "sphere.bgra" : "views.bgra")
        let output = folder.appendingPathComponent(panorama ? "range.f16" : "estimates.f16")
        let planes = try Data(contentsOf: input, options: .mappedIfSafe)
        let planeSize = width * height * 4
        let count = planes.count / planeSize
        guard panorama ? count == 4 : count == 1 || count == 20, planes.count == count * planeSize else {
            throw SceneError("单帧投影数据不完整。")
        }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        try Task.checkCancellation()
        progress(panorama ? "加载 DA360 全景距离模型…" : "加载局部深度模型…")
        let model = try MLModel(contentsOf: modelURL, configuration: config)
        var pixel: CVPixelBuffer?
        guard
            CVPixelBufferCreate(
                nil, width, height, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixel) == kCVReturnSuccess, let pixel
        else { throw SceneError("无法创建深度模型所需的图像缓冲区。") }
        let provider = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: pixel)])
        var result = Data(capacity: count * width * height * 2)
        for i in 0..<count {
            try Task.checkCancellation()
            progress(
                panorama ? "全景距离估计  \(i+1) / \(count)" : count == 1 ? "估计图像深度…" : "细化局部轮廓  \(i + 1) / \(count)")
            try autoreleasepool {
                try fill(pixel, from: planes, offset: i * planeSize)
                let prediction = try model.prediction(from: provider)
                guard let depth = prediction.featureValue(for: panorama ? "disparity" : "depth")?.imageBufferValue,
                    CVPixelBufferGetWidth(depth) == width, CVPixelBufferGetHeight(depth) == height,
                    CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_OneComponent16Half,
                    CVPixelBufferLockBaseAddress(depth, .readOnly) == kCVReturnSuccess
                else { throw SceneError("模型输出深度格式不匹配。") }
                defer { CVPixelBufferUnlockBaseAddress(depth, .readOnly) }
                guard let src = CVPixelBufferGetBaseAddress(depth) else { throw SceneError("无法读取模型输出。") }
                for y in 0..<height {
                    result.append(
                        src.advanced(by: y * CVPixelBufferGetBytesPerRow(depth)).assumingMemoryBound(
                            to: UInt8.self), count: width * 2)
                }
            }
        }
        try Task.checkCancellation()
        try result.write(to: output)
    }

    private func fill(_ pixel: CVPixelBuffer, from data: Data, offset: Int) throws {
        guard CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { throw SceneError("深度输入暂不可用。") }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let dst = CVPixelBufferGetBaseAddress(pixel) else { throw SceneError("模型输入无效。") }
        data.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { return }
            for y in 0..<height {
                memcpy(
                    dst.advanced(by: y * CVPixelBufferGetBytesPerRow(pixel)),
                    start.advanced(by: offset + y * width * 4), width * 4)
            }
        }
    }
}
