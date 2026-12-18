import Testing
@testable import tsjy

struct MacPLCFeedbackTests {
    @Test func staleOrMissingFeedbackNeverClaimsHealthyOrRunning() {
        for age: Double? in [nil, -1, 1001, 5000] {
            for value: Double? in [nil, 0, 1] {
                let state = MacPLCFeedbackValue.resolve(value: value, ageMs: age, active: "故障", inactive: "无", isFault: true)
                #expect(state.text == "待确认")
                #expect(state.tone == .neutral)
            }
        }
    }

    @Test func freshFeedbackDistinguishesIdleReadyAndFault() {
        let ready = MacPLCFeedbackValue.resolve(value: 1, ageMs: 1000, active: "已就绪", inactive: "未就绪")
        #expect(ready.text == "已就绪" && ready.tone == .positive)
        let idle = MacPLCFeedbackValue.resolve(value: 0, ageMs: 0, active: "运行中", inactive: "未运行")
        #expect(idle.text == "未运行" && idle.tone == .neutral)
        let fault = MacPLCFeedbackValue.resolve(value: 1, ageMs: 50, active: "故障", inactive: "无", isFault: true)
        #expect(fault.text == "故障" && fault.tone == .fault)
        let healthy = MacPLCFeedbackValue.resolve(value: 0, ageMs: 50, active: "故障", inactive: "无", isFault: true)
        #expect(healthy.text == "无" && healthy.tone == .positive)
        for value: Double? in [nil, 2, -1, .nan] {
            #expect(MacPLCFeedbackValue.resolve(value: value, ageMs: 50, active: "故障", inactive: "无", isFault: true).text == "待确认")
        }
    }
}
