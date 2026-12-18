import Foundation

// Real DNS-SD on the Mac's local-only interface. No connection is made to the synthetic addresses.
@main enum DiscoveryTest {
  @MainActor static func main() throws {
    let scan = BeamDiscovery()
    let first = BeamPacket.discoveryID(Data("abc".utf8))
    let second = BeamPacket.discoveryID(Data("second".utf8))
    var adverts: [Process] = []
    func announce(_ name: String, _ id: String, _ addr: String, _ port: Int = 48166, _ version: String = "1") throws -> Process {
      let p = Process()
      let token = String(UUID().uuidString.prefix(8))
      p.executableURL = URL(fileURLWithPath: "/usr/bin/dns-sd")
      p.arguments = ["-lo","-P", "Beam Test " + name + token, "_tsjy-beam._tcp", "local.", String(port),
                     "test-" + token + ".local.", addr, "v=" + version, "id=" + id]
      p.standardOutput = FileHandle.nullDevice
      try p.run()
      adverts.append(p)
      return p
    }
    func waitFor(_ label: String, _ test: () -> Bool) -> Bool {
      let until = Date().addingTimeInterval(10)
      while Date()<until {
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        if test() { print("PASS",label); return true }
      }
      print("FAIL",label,scan.message)
      return false
    }
    defer { scan.stop(); for p in adverts where p.isRunning { p.terminate() } }
    scan.start()
    let one = try announce("first", first, "192.168.231.71")
    _ = try announce("second", second, "192.168.231.72")
    _ = try announce("badPort", first, "192.168.231.73", 48167)
    _ = try announce("badVersion", first, "192.168.231.74", 48166, "2")
    _ = try announce("badID", "short", "192.168.231.75")
    let ids = Set([first, second])
    func testDevices() -> [BeamReceiver] { scan.devices.filter { ids.contains($0.id) } }
    guard waitFor("discover two service records", { Set(testDevices().map(\.id)) == ids }) else {
      throw CocoaError(.fileReadUnknown)
    }
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    guard Set(testDevices().map(\.address)) == Set(["192.168.231.71","192.168.231.72"]) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    print("PASS filter wrong protocol, port and identifier")
    one.terminate()
    guard waitFor("remove service", { testDevices().map(\.id) == [second] }) else {
      throw CocoaError(.fileReadUnknown)
    }
    _ = try announce("newAddress", first, "192.168.231.76")
    guard waitFor("rediscover same identity on new IP", {
      testDevices().contains { $0.id == first && $0.address == "192.168.231.76" }
    }) else { throw CocoaError(.fileReadUnknown) }
    scan.stop()
    precondition(!scan.searching && scan.devices.isEmpty)
    scan.start()
    guard waitFor("search again after dismissal", { Set(testDevices().map(\.id)) == ids }) else {
      throw CocoaError(.fileReadUnknown)
    }
  }
}
