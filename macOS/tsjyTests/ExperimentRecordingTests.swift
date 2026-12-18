import Foundation
import Testing
@testable import tsjy

@MainActor
struct ExperimentRecordingTests {
    @Test func commandEchoAndSharedRunningBitDoNotConfirmPhysicalTravel() throws {
        let model = AppModel(prepareServices: false)
        let start = Date()
        model.queuePendingCommandLifecycleForTesting(action: "moveForward", commandID: "no-sensor",
            clientSendTime: start, gatewayReceiveTime: start)
        model.recordPLCFeedbackForTesting(summary: "14=1, 100=1, 101=1", at: start.addingTimeInterval(0.1))
        let result = try #require(model.commandLifecycleOutcomeForTesting(commandID: "no-sensor"))
        #expect(result.feedbackMatched != true)
        #expect(result.finalResult == "WAITING_FEEDBACK")
        #expect(!result.actualFeedback.contains("travelActualDirection"))
        #expect(result.actualFeedback.contains("assemblerRunning=1"))
        #expect(!result.actualFeedback.contains("pumpRunningFeedback"))
    }

    private func model() throws -> AppModel {
        let model = AppModel(prepareServices: false)
        model.configureStateExportDirectory(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return model
    }

    private func json(_ model: AppModel, _ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: model.experimentArchiveDirectoryPath).appendingPathComponent(name)
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    @Test func rawEvidenceExistsDuringTrialAndPreservesFractionalClock() async throws {
        let model = try model()
        let start = Date(timeIntervalSince1970: 1_800_000_000.123456)
        model.startMonitoringRecordingForTesting(at: start)
        let manifest = try json(model, "manifest.json")
        #expect(manifest["status"] as? String == "recording")
        #expect(abs((manifest["startedAt"] as? Double ?? 0) - start.timeIntervalSince1970) < 0.00001)
        model.recordVisionOperationForTesting(actionName: "前进", phase: "测试", detail: "保留原文,包含逗号\n和换行", commandID: "", roundTripMs: nil, at: start.addingTimeInterval(0.125))
        model.stopMonitoringRecordingForTesting(notes: "原始记录测试", at: start.addingTimeInterval(2))
        await model.waitForExperimentExportForTesting()
        let directory = URL(fileURLWithPath: model.experimentArchiveDirectoryPath)
        let events = try String(contentsOf: directory.appendingPathComponent("events.jsonl"), encoding: .utf8)
            .split(separator: "\n")
        #expect(events.count >= 3)
        for line in events { _ = try JSONSerialization.jsonObject(with: Data(line.utf8)) }
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("commands.csv").path))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("trial_summary.csv").path))
        #expect(try json(model, "manifest.json")["status"] as? String == "completed")
    }

    @Test func outcomeIsPendingByDefaultAndExplicitFailureIsPreserved() async throws {
        let model = try model()
        model.startMonitoringRecording()
        model.stopMonitoringRecording()
        await model.waitForExperimentExportForTesting()
        let pending = try #require(model.monitoringTrialHistory.last)
        #expect(pending.success == nil)
        #expect(pending.validSample == nil)
        #expect(pending.outcome == "pending")
        let firstDirectory = model.experimentArchiveDirectoryPath
        model.startMonitoringRecording()
        model.completeMonitoringTrial(success: false, notes: "独立观察未完成动作")
        await model.waitForExperimentExportForTesting()
        let failure = try #require(model.monitoringTrialHistory.last)
        #expect(failure.success == false)
        #expect(failure.validSample == true)
        #expect(failure.outcome == "failure")
        #expect(model.experimentArchiveDirectoryPath != firstDirectory)
        #expect(try json(model, "manifest.json")["outcome"] as? String == "failure")
    }

    @Test func duplicateAckCannotEraseMeasuredRTTAndCommandCountsAreUnique() async throws {
        let model = try model()
        let start = Date().addingTimeInterval(-1)
        model.startMonitoringRecordingForTesting(at: start)
        model.queuePendingCommandLifecycleForTesting(action: "moveForward", commandID: "command-a",
            clientSendTime: start.addingTimeInterval(-30), gatewayReceiveTime: start.addingTimeInterval(0.1))
        model.recordReceiptForTesting(commandID: "command-a", roundTripMs: 0, clock: "vp_monotonic")
        model.recordReceiptForTesting(commandID: "command-a", roundTripMs: nil, clock: nil)
        model.recordPLCFeedbackForTesting(summary: "travelActualDirection=1", at: start.addingTimeInterval(0.2))
        model.queuePendingCommandLifecycleForTesting(action: "moveBackward", commandID: "after-cutoff",
            clientSendTime: nil, gatewayReceiveTime: start.addingTimeInterval(30))
        model.stopMonitoringRecordingForTesting(notes: "保留真正的零值RTT，拒绝跨钟推算", at: start.addingTimeInterval(1))
        await model.waitForExperimentExportForTesting()
        let url = URL(fileURLWithPath: model.experimentArchiveDirectoryPath).appendingPathComponent("commands.json")
        let records = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        #expect(records.count == 1)
        #expect(records[0]["clientMeasuredRoundTripMs"] as? Int == 0)
        #expect(records[0]["roundTripClock"] as? String == "vp_monotonic")
        #expect(records[0]["simulatorReadTimestamp"] == nil)
        #expect(records[0]["logicFinishTimestamp"] == nil)
        #expect(records[0]["feedbackWriteTimestamp"] == nil)
        #expect(model.monitoringCommandLatencyText.contains("0 ms"))
    }

    @Test func unsynchronizedFrameRawEvidenceIsRetainedButCrossClockLatencyIsBlank() async throws {
        let model = try model()
        let start = Date().addingTimeInterval(-1)
        model.startMonitoringRecordingForTesting(at: start)
        let frame = VideoReceiverFrameMetric(sequence: 1, captureTimestamp: start.addingTimeInterval(0.1).timeIntervalSince1970,
            receiveTimestamp: 9000.0, decodeFinishTimestamp: 9000.01, displayTimestamp: 9000.02, endToEndLatencyMs: 12345)
        let batch = VideoMetricBatchPayload(sessionID: model.monitoringSessionID, frames: [frame],
            receivedFrameCount: 100, decodedFrameCount: 100, displayedFrameCount: 100,
            networkMissingFrameCount: 3, decodeDroppedFrameCount: 0, displayDroppedFrameCount: 0,
            latestEndToEndLatencyMs: 12345, clockSyncValid: false)
        model.recordReceiverBatchForTesting(batch)
        model.stopMonitoringRecordingForTesting(notes: "两台设备墙钟差异", at: start.addingTimeInterval(2))
        await model.waitForExperimentExportForTesting()
        let dir = URL(fileURLWithPath: model.experimentArchiveDirectoryPath)
        let csv = try String(contentsOf: dir.appendingPathComponent("video_frames.csv"), encoding: .utf8)
        let lines = csv.split(separator: "\n")
        let columns = lines[1].split(separator: ",", omittingEmptySubsequences: false)
        #expect(columns[10].isEmpty)
        #expect(columns[11] == "false")
        #expect(abs((Double(columns[9]) ?? 0) - 20) < 0.001)
        let raw = try String(contentsOf: dir.appendingPathComponent("video_batches.jsonl"), encoding: .utf8)
        #expect(raw.contains("12345"))
        #expect(model.monitoringVideoLatencyText.contains("不可用"))
    }

    @Test func syncedSubmissionAndThrottleDropPreserveDistinctS5Columns() async throws {
        let model = try model()
        let start = Date().addingTimeInterval(-1)
        model.startMonitoringRecordingForTesting(at: start)
        var first = VideoReceiverFrameMetric(sequence: 41, captureTimestamp: start.timeIntervalSince1970 + 0.1,
            receiveTimestamp: 30, decodeFinishTimestamp: 30.1, displayTimestamp: 30.2)
        first.frameAoI = SyncedFrameAoISample(frameID: 41, captureMs: 1250, decodeDoneMs: 1300,
            displayMs: 1390, throttleDropped: false, latencyMs: 140, previousPeakMs: nil, clockOffsetMs: -10, clockBoundMs: 2)
        var second = first
        second.sequence = 42
        second.frameAoI = SyncedFrameAoISample(frameID: 42, captureMs: 1270, decodeDoneMs: 1410,
            displayMs: nil, throttleDropped: true, latencyMs: nil, previousPeakMs: nil, clockOffsetMs: -10, clockBoundMs: 2)
        let batch = VideoMetricBatchPayload(sessionID: model.monitoringSessionID, frames: [first, second],
            receivedFrameCount: 2, decodedFrameCount: 2, displayedFrameCount: 1, networkMissingFrameCount: 0,
            decodeDroppedFrameCount: 0, displayDroppedFrameCount: 1, latestEndToEndLatencyMs: 140, clockSyncValid: true)
        model.recordReceiverBatchForTesting(batch)
        model.stopMonitoringRecording()
        await model.waitForExperimentExportForTesting()
        let dir = URL(fileURLWithPath: model.experimentArchiveDirectoryPath)
        let rows = try String(contentsOf: dir.appendingPathComponent("S5_synced_frame_aoi.csv"), encoding: .utf8)
            .split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false) }
        #expect(rows.count == 3)
        #expect(rows[1][5] == "140.0")
        #expect(rows[1][6].isEmpty)
        #expect(rows[2][3].isEmpty && rows[2][4] == "1" && rows[2][5].isEmpty)
    }

    @Test func recordingSnapshotDoesNotExportDashboardCredentials() async throws {
        let model = try model()
        model.startMonitoringRecording()
        var source = ContentSourceItem.makeURL(id: "secret-dashboard", name: "看板", url: "https://user:private-pass@example.test/?token=private-token", sortOrder: 0, group: "test", description: "")
        source.username = "private-user"
        source.password = "private-password"
        model.latestSnapshot.contentSources = [source]
        model.persistSiteSnapshotForTesting()
        model.stopMonitoringRecording()
        await model.waitForExperimentExportForTesting()
        let url = URL(fileURLWithPath: model.experimentArchiveDirectoryPath).appendingPathComponent("plc_snapshots.jsonl")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("private-"))
        #expect(!text.contains("contentSources"))
    }

    @Test func failureToCreateArchiveDoesNotPretendRecordingStarted() throws {
        let model = try model()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("ordinary file".utf8).write(to: file)
        model.configureStateExportDirectory(url: file)
        model.startMonitoringRecording()
        #expect(!model.isTrialRecording)
        #expect(model.monitoringCurrentTrialState == "记录启动失败")
        #expect(model.experimentRecordingMessage.contains("无法开始"))
    }

    @Test func sessionCannotBeResetDuringAnActiveTrial() throws {
        let model = try model()
        model.startMonitoringRecording()
        let session = model.monitoringSessionID
        model.startNewMonitoringSession()
        #expect(model.monitoringSessionID == session)
        #expect(model.isTrialRecording)
        model.stopMonitoringRecording()
    }

    @Test func asynchronousWriteFailureCannotBeMarkedAsSuccessfulExport() async throws {
        let model = try model()
        model.startMonitoringRecording()
        let destination = URL(fileURLWithPath: model.experimentArchiveDirectoryPath).appendingPathComponent("commands.csv")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        model.stopMonitoringRecording()
        await model.waitForExperimentExportForTesting()
        #expect(model.monitoringCurrentTrialState == "结束但导出失败")
        #expect(model.monitoringTrialHistory.last?.exported == false)
        #expect(try json(model, "manifest.json")["status"] as? String == "export_failed")
    }

    @Test func oneClickStartCompletesPartialCaptureAndEmptyVideoRemainsExplicit() async throws {
        let model = try model()
        model.startMonitoringRecording()
        let trial = model.monitoringTrialID
        model.startExperimentCapture()
        #expect(model.isTrialRecording)
        #expect(model.isVideoRecording)
        #expect(model.videoRecordingStatus.contains("等待首帧"))
        #expect(model.monitoringTrialID == trial)
        await model.finishExperimentCapture()
        #expect(!model.isTrialRecording)
        #expect(!model.isVideoRecording)
        let manifest = try json(model, "manifest.json")
        #expect(manifest["videoFile"] as? String != nil)
        #expect(manifest["videoWrittenFrames"] as? Int == 0)
        #expect(model.videoRecordingStatus.contains("未写入") || model.videoRecordingStatus.contains("无视频帧"))
    }

    @Test func histogramAndEmptyStatisticsUseExplicitSampleCounts() {
        let empty = ExperimentDistribution([])
        #expect(empty.count == 0)
        #expect(empty.mean == nil)
        #expect(empty.p95 == nil)
        var histogram = ExperimentLatencyAccumulator()
        for value in [0.0, 10.0, 20.0, 30.0] { histogram.add(value) }
        histogram.add(-10)
        histogram.add(.nan)
        #expect(histogram.distribution.count == 4)
        #expect(histogram.distribution.mean == 15)
        #expect(histogram.distribution.median == 15)
        #expect(histogram.distribution.p95 == 30)
    }
}
