import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import tsjy

struct PanoramaRecordingTests {
    @Test func emptyRecordingRetainsAnExplicitNoFramesResult() async throws {
        let directory = recordingTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = PanoramaVideoRecorder(outputDirectory: directory)
        let movie = try recorder.startRecording()
        let armedState = recorder.recordingState
        #expect(armedState.isRecording)
        #expect(armedState.isWaitingForFirstFrame)
        #expect(armedState.writtenFrameCount == 0)
        let metadataURL = try #require(armedState.metadataURL)
        #expect(try readMetadata(at: metadataURL).status == "waiting_for_frames")

        let finishedMovie = try await recorder.stopRecording()
        let metadata = try readMetadata(at: metadataURL)
        #expect(finishedMovie == nil)
        #expect(!recorder.isRecording)
        #expect(recorder.latestCompletedOutputURL == nil)
        #expect(!FileManager.default.fileExists(atPath: movie.path))
        #expect(metadata.status == "no_frames")
        #expect(metadata.writtenFrameCount == 0)
        #expect(metadata.firstFrameCaptureEpochSeconds == nil)
        #expect(metadata.finishedAtEpochSeconds != nil)
    }

    @Test func writtenFramesHaveCaptureClockAndExactPresentationTimes() async throws {
        let directory = recordingTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = PanoramaVideoRecorder(outputDirectory: directory)
        let movie = try recorder.startRecording(filePrefix: "trial-001")
        let initialState = recorder.recordingState
        let metadataURL = try #require(initialState.metadataURL)
        let indexURL = try #require(initialState.frameIndexURL)
        let buffer = try recordingTestPixelBuffer()
        let firstPTS = CMTime(value: 30000, timescale: 30)
        try recorder.append(pixelBuffer: buffer, at: firstPTS, captureTimestamp: 1_790_000_000.125)
        #expect(!recorder.recordingState.isWaitingForFirstFrame)
        #expect(recorder.recordingState.writtenFrameCount == 1)
        // Duplicate, backwards, and invalid times must never enter the MP4 or frame index.
        try recorder.append(pixelBuffer: buffer, at: firstPTS, captureTimestamp: 1_790_000_000.126)
        try recorder.append(pixelBuffer: buffer, at: CMTime(value: 29999, timescale: 30))
        try recorder.append(pixelBuffer: buffer, at: .invalid)
        let completed = try await recorder.stopRecording()
        let metadata = try readMetadata(at: metadataURL)
        let rows = try String(contentsOf: indexURL, encoding: .utf8).split(separator: "\n")

        #expect(completed == movie)
        #expect(FileManager.default.fileExists(atPath: movie.path))
        #expect(metadata.status == "completed")
        #expect(metadata.writtenFrameCount == 1)
        #expect(metadata.droppedInvalidTimestampFrameCount == 3)
        #expect(metadata.firstFrameCaptureEpochSeconds == 1_790_000_000.125)
        #expect(metadata.firstPresentationTimeSeconds == 1000)
        #expect(metadata.width == 640)
        #expect(metadata.height == 320)
        #expect(rows.count == 2)
        #expect(rows[1] == "1,30000,30,1000.000000000,0.000000000,1790000000.125000")
        #expect(metadata.videoFileName == movie.lastPathComponent)
        #expect(metadata.frameIndexFileName == indexURL.lastPathComponent)
    }

    @Test func sessionDirectoryAndUnsafeTrialNamesCannotOverwriteEarlierRecordings() async throws {
        let directory = recordingTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let trialDirectory = directory.appendingPathComponent("trial-data", isDirectory: true)
        let recorder = PanoramaVideoRecorder(outputDirectory: directory)
        let first = try recorder.startRecording(filePrefix: "../../trial/001", outputDirectory: trialDirectory)
        let firstMetadata = try #require(recorder.recordingState.metadataURL)
        _ = try await recorder.stopRecording()
        let firstResult = try Data(contentsOf: firstMetadata)
        let second = try recorder.startRecording(filePrefix: "../../trial/001", outputDirectory: trialDirectory)
        #expect(first != second)
        #expect(first.deletingLastPathComponent().standardizedFileURL == trialDirectory.standardizedFileURL)
        #expect(second.deletingLastPathComponent().standardizedFileURL == trialDirectory.standardizedFileURL)
        #expect(!first.lastPathComponent.contains(".."))
        #expect(try Data(contentsOf: firstMetadata) == firstResult)
        _ = try await recorder.stopRecording()
    }

    @Test func queuedRecordingBoundsWorkAndAccountsForDroppedFrames() async throws {
        let directory = recordingTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = PanoramaVideoRecorder(outputDirectory: directory)
        _ = try recorder.startRecording()
        let metadataURL = try #require(recorder.recordingState.metadataURL)
        let buffer = try recordingTestPixelBuffer()
        let submittedFrames = 500
        for index in 0..<submittedFrames {
            recorder.enqueue(
                pixelBuffer: buffer,
                at: CMTime(value: Int64(index), timescale: 30),
                captureTimestamp: 1_790_000_000 + Double(index) / 30
            )
        }
        _ = try await recorder.stopRecording()
        let metadata = try readMetadata(at: metadataURL)
        #expect(metadata.writtenFrameCount > 0)
        #expect(metadata.droppedBackpressureFrameCount > 0)
        #expect(metadata.writtenFrameCount + metadata.droppedBackpressureFrameCount == submittedFrames)
        #expect(metadata.droppedInvalidTimestampFrameCount == 0)
        #expect(!recorder.recordingState.isFinishing)
    }
}

private func recordingTestDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("tsjy-recording-test-" + UUID().uuidString, isDirectory: true)
}

private func readMetadata(at url: URL) throws -> PanoramaRecordingMetadata {
    try JSONDecoder().decode(PanoramaRecordingMetadata.self, from: Data(contentsOf: url))
}

private func recordingTestPixelBuffer() throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault, 640, 320, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &buffer
    )
    guard status == kCVReturnSuccess, let buffer else {
        throw NSError(domain: "tsjy.recording.test", code: Int(status))
    }
    CVPixelBufferLockBaseAddress(buffer, [])
    if let address = CVPixelBufferGetBaseAddress(buffer) {
        memset(address, 128, CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer))
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
}
