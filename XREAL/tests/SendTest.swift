import Foundation

@main enum SendTest {
    @MainActor static func wait(line: Int = #line, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<120 {
            if condition() { return }
            try await Task.sleep(for:.milliseconds(50))
        }
        preconditionFailure("Timed out waiting for local receiver at step \(line)")
    }

    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let pin=try String(contentsOfFile:"pair",encoding:.utf8)
        let id=try String(contentsOfFile:"device",encoding:.utf8)
        let wrong=(id.hasSuffix("A") ? "B" : "A")
        let wrongID=String(id.dropLast())+wrong
        let host="127.0.0.1"
        for trust in [BeamTrust.manual(pin=="000000000000" ? "111111111111" : "000000000000"),
                      .nearby(wrongID), .paired(wrongID)] {
            let bad=BeamTransport(host:host,trust:trust)
            var closed=false
            bad.onStatus={print("negative", $0)}
            bad.onClosed={reason in print("closed",reason);closed=true}
            bad.start()
            try await wait { closed }
            precondition(!bad.ready && !bad.send(.idle))
        }
        print("PASS reject manual mismatch, false advertisement, changed certificate")
        let cancel=BeamTransport(host:host,trust:.nearby(id))
        var pending:BeamIdentityProof?
        cancel.onCompare={ pending=$0 }
        cancel.onStatus={print("cancel", $0)}
        cancel.onClosed={print("cancel closure", $0)}
        cancel.start()
        try await wait { pending != nil }
        precondition(!cancel.ready && !cancel.send(.idle))
        cancel.close("user cancelled")
        let refused=BeamTransport(host:host,trust:.paired(id))
        var rejected=false
        refused.onClosed={reason in print("refused",reason);rejected=true}
        refused.start()
        try await wait { rejected }
        precondition(!refused.ready && !refused.send(.idle))
        print("PASS local cancel and Beam reject")

        let newLink=BeamTransport(host:host,trust:.nearby(id))
        var displayed:BeamIdentityProof?
        newLink.onCompare={displayed=$0}
        newLink.onClosed={print("new link", $0)}
        newLink.onStatus={print("compare", $0)}
        newLink.start()
        try await wait { displayed != nil && FileManager.default.fileExists(atPath:"approved") }
        precondition(displayed?.code==pin && displayed?.id==id)
        newLink.confirm(BeamIdentityProof(Data("stale sheet".utf8)))
        try await Task.sleep(for:.milliseconds(7100))
        precondition(!newLink.ready && !newLink.send(.pose,Data([1])))
        newLink.confirm(displayed!)
        try await wait { newLink.ready }
        precondition(newLink.send(.idle))
        try await wait { FileManager.default.fileExists(atPath:"first") }
        newLink.close("first pairing")
        print("PASS Beam first, no payload before code comparison even after 7 seconds")

        let rejoin=BeamTransport(host:host,trust:.paired(id))
        rejoin.onCompare={_ in preconditionFailure("known receiver prompted for code")}
        rejoin.start()
        try await wait { rejoin.ready }
        precondition(rejoin.proof?.id==id && rejoin.send(.idle))
        try await wait { FileManager.default.fileExists(atPath:"second") }
        rejoin.close("saved")
        print("PASS saved identity, one tap and viewer consent, no code entry")

        let localFirst=BeamTransport(host:host,trust:.nearby(id))
        localFirst.onCompare={ [weak localFirst] proof in
            localFirst?.confirm(proof)
            precondition(localFirst?.send(.idle) == false)
        }
        localFirst.start()
        try await wait { localFirst.ready }
        precondition(localFirst.send(.idle))
        try await wait { FileManager.default.fileExists(atPath:"third") }
        localFirst.close("local first")
        print("PASS Vision first, no payload before viewer consent")

        let link=BeamTransport(host:host,pin:pin)
        link.start()
        try await wait { link.ready }
        for kind in [BeamPacket.pose,.configuration,.avcc,.idle]{
            let bytes=try kind == .idle ? Data() : Data(contentsOf:URL(fileURLWithPath:"sample\(kind.rawValue)"))
            precondition(link.send(kind,bytes))
            try await Task.sleep(for:.milliseconds(180))
        }
        link.close("test finished")
    }
}
