import Foundation
import Testing
@testable import tsjy_V

@MainActor
struct RecordingTelemetryTests {
    @Test func reorderedAcknowledgementsReportEveryCommandWithoutReplacingLatestUI() async throws {
        var reports: [ControlClientMessage] = []
        let client = ControlClient(feedbackReportObserver: { reports.append($0) })
        let model = AppModel(controlClient: client)
        model.recordCommandSentForTesting(commandID: "older", action: "moveForward")
        model.recordCommandSentForTesting(commandID: "newer", action: "stopTravel")
        try await Task.sleep(for: .milliseconds(15))

        model.applyServerMessageForTesting(reply(commandID: "newer"))
        let newestDetail = model.latestCommandDetail
        model.applyServerMessageForTesting(reply(commandID: "older", accepted: false))

        #expect(reports.map(\.commandID) == ["newer", "older"])
        #expect(reports.allSatisfy { $0.roundTripClock == "vp_monotonic" })
        #expect(reports.allSatisfy { ($0.clientMeasuredRoundTripMs ?? -1) >= 10 })
        #expect(reports.allSatisfy { ($0.clientMeasuredRoundTripMs ?? Int.max) < 2_000 })
        #expect(model.latestCommandID == "newer")
        #expect(model.latestCommandDetail == newestDetail)
        #expect(model.latestCommandPhaseText == "Mac 已回执")
    }

    @Test func missingOrDuplicateAcknowledgementNeverFabricatesZeroRTT() {
        var reports: [ControlClientMessage] = []
        let model = AppModel(controlClient: ControlClient(feedbackReportObserver: { reports.append($0) }))
        model.recordCommandSentForTesting(commandID: "once", action: "startPump")
        model.applyServerMessageForTesting(reply(commandID: "once"))
        model.applyServerMessageForTesting(reply(commandID: "once"))
        model.applyServerMessageForTesting(reply(commandID: "unknown"))

        #expect(reports.count == 3)
        #expect(reports[0].clientMeasuredRoundTripMs != nil)
        #expect(reports[1].clientMeasuredRoundTripMs == nil)
        #expect(reports[2].clientMeasuredRoundTripMs == nil)
        #expect(reports[1].roundTripClock == nil)
        #expect(reports[2].roundTripClock == nil)
    }

    @Test func optionalRTTTelemetryPreservesOlderMessageCompatibility() throws {
        let oldJSON = Data(#"{"type":"vpFeedbackRendered","commandID":"legacy","clientSendTimestamp":1234}"#.utf8)
        let oldReport = try JSONDecoder().decode(ControlClientMessage.self, from: oldJSON)
        #expect(oldReport.clientMeasuredRoundTripMs == nil)
        #expect(oldReport.roundTripClock == nil)

        var reports: [ControlClientMessage] = []
        let client = ControlClient(feedbackReportObserver: { reports.append($0) })
        client.sendFeedbackRendered(for: "measured", roundTripMs: 47)
        client.sendFeedbackRendered(for: "invalid", roundTripMs: -1)
        let encoded = try JSONEncoder().encode(reports[0])
        let decoded = try JSONDecoder().decode(ControlClientMessage.self, from: encoded)
        #expect(decoded.clientMeasuredRoundTripMs == 47)
        #expect(decoded.roundTripClock == "vp_monotonic")
        #expect(reports[1].clientMeasuredRoundTripMs == nil)
        #expect(reports[1].roundTripClock == nil)
    }

    private func reply(commandID: String, accepted: Bool = true) -> ControlServerMessage {
        ControlServerMessage(
            type: "commandResult", accepted: accepted, message: "ack \(commandID)",
            sessionID: "test", snapshot: nil, commandID: commandID,
            resultSendTimestamp: Date().timeIntervalSince1970 + 86_400
        )
    }
}
