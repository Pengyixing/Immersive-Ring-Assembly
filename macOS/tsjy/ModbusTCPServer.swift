import Foundation
import Network

struct ModbusTCPFrameBuffer {
    private var buffer = Data()

    mutating func append(_ data: Data) {
        buffer.append(data)
    }

    mutating func popNextFrame() -> Data? {
        guard buffer.count >= 6 else { return nil }

        let bytes = [UInt8](buffer)
        let payloadLength = Int(bytes[4]) << 8 | Int(bytes[5])
        let frameLength = 6 + payloadLength

        guard buffer.count >= frameLength else { return nil }

        let frame = buffer.prefix(frameLength)
        buffer.removeFirst(frameLength)
        return Data(frame)
    }
}

class ModbusTCPServer {
    static func listeningMessage(port: UInt16) -> String {
        "已启动本地 Modbus TCP Server，监听端口: \(port)，等待 PLC 连接"
    }

    private var listener: NWListener?
    private var registers: [UInt16]
    private let queue = DispatchQueue(label: "com.tsjy.modbusServer")
    private let queueKey = DispatchSpecificKey<Void>()
    private var receiveBuffers: [ObjectIdentifier: ModbusTCPFrameBuffer] = [:]
    var onListenerStatus: ((String) -> Void)?
    var onDiagnosticLog: ((String) -> Void)?
    var onRegistersWritten: (([(address: Int, value: UInt16)]) -> Void)?
    
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    // Updated only by accepted FC06/16/23 reports. An FC03 read never refreshes this clock.
    private var statusStamps = [UInt64?](repeating: nil, count: 5)
    private let sourceID = UUID().uuidString
    private var reportSequence: UInt64 = 0

    var onControlSourceEvent: ((String, [RegisterWriteEvent]) -> Void)?
    private let now: () -> UInt64
    private let usesSystemClock: Bool
    private var sourceStamp: UInt64?
    private var localHeld: Bool?
    private var takeoverCount: UInt16?
    private var counterFault = false
    private var handbackConfirmed = false
    private var neutralReadAt: UInt64?
    private var feedbackAfterNeutral = Set<Int>()
    private var observedReportGap = false
    private var reportPeer: ObjectIdentifier?
    private var headsetDirections: Set<Int> = []
    private var boundToken: String?
    private var invalidationReason = "请在 Mac 重新准许"
    private var heartbeatDeadline: UInt64 = 0
    private var fieldDeadline: UInt64 = .max
    private var watchdog: DispatchSourceTimer?

    init(port: UInt16, registerCount: Int, listen: Bool = true,
         now: (() -> UInt64)? = nil) {
        self.usesSystemClock = now == nil
        self.now = now ?? { DispatchTime.now().uptimeNanoseconds }
        self.registers = Array(repeating: 0, count: registerCount)
        queue.setSpecific(key: queueKey, value: ())
        if listen { startListening(port: port) }
    }

    var hasActiveListener: Bool {
        withRegisterAccess {
            guard let listener else { return false }
            switch listener.state {
            case .setup, .waiting, .ready: return true
            default: return false
            }
        }
    }

    func startListening(port: UInt16, loopbackOnly: Bool = false, onReady: ((UInt16) -> Void)? = nil) {
        do {
            let portNW: NWEndpoint.Port = port == 0 ? .any : NWEndpoint.Port(rawValue: port)!
            
            // Listen on the requested port without restricting the network interface.
            // PLC 现场通常走有线网卡，如果把 requiredInterfaceType 设成 .other，
            // 会把 wiredEthernet / Wi-Fi 之类正常接口排除掉。
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.enableKeepalive = true
            let parameters = NWParameters(tls: nil, tcp: tcpOptions)
            parameters.allowLocalEndpointReuse = true
            
            if loopbackOnly {
                parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: portNW)
            }
            listener = try NWListener(using: parameters, on: portNW)
            listener?.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .setup:
                    self.emitDiagnosticLog("ModbusTCPServer setup on port \(port)")
                case .waiting(let error):
                    self.onListenerStatus?("Modbus 等待网络（端口 \(port)）：\(error.localizedDescription)")
                    self.emitDiagnosticLog("ModbusTCPServer waiting on port \(port): \(error)")
                case .ready:
                    let boundPort = self.listener?.port?.rawValue ?? port
                    onReady?(boundPort)
                    self.onListenerStatus?(Self.listeningMessage(port: boundPort))
                    self.emitDiagnosticLog("ModbusTCPServer ready on port \(port)")
                case .failed(let error):
                    self.onListenerStatus?("Modbus 监听失败（端口 \(port)）：\(error.localizedDescription)")
                    self.emitDiagnosticLog("ModbusTCPServer failed on port \(port): \(error)")
                case .cancelled:
                    self.emitDiagnosticLog("ModbusTCPServer cancelled on port \(port)")
                default:
                    break
                }
            }
            
            listener?.newConnectionHandler = { [weak self] connection in
                self?.emitDiagnosticLog("ModbusTCPServer accepted connection from PLC: \(String(describing: connection.endpoint))")
                self?.handleConnection(connection)
            }
            
            listener?.start(queue: queue)
            emitDiagnosticLog("ModbusTCPServer started on port \(port), listening on all available interfaces")
        } catch {
            onListenerStatus?("Modbus 无法启动（端口 \(port)）：\(error.localizedDescription)")
            emitDiagnosticLog("Failed to start ModbusTCPServer: \(error)")
        }
    }
    
    func stop() {
        withRegisterAccess {
            resetReportSource(reason: "PLC 连接已断开")
            listener?.cancel()
            listener = nil
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
            receiveBuffers.removeAll()
        }
    }

    func executeOnServerQueue(_ work: @escaping () -> Void) {
        queue.async(execute: work)
    }
    
    @discardableResult
    func applyLocalWrites(_ writes: [RegisterWriteEvent], emergencyStop: Bool = false) -> Bool {
        withRegisterAccess {
            checkDeadlines()
            guard emergencyStop || controlSource == "remote",
                  writes.allSatisfy({ registers.indices.contains($0.address) }) else { return false }
            for write in writes {
                registers[write.address] = write.value
                headsetDirections.remove(write.address)
            }
            updateWatchdog()
            return true
        }
    }

    func setRegister(address: Int, value: UInt16) {
        withRegisterAccess {
            guard address >= 0 && address < registers.count else { return }
            registers[address] = value
        }
    }
    
    func getRegister(address: Int) -> UInt16 {
        withRegisterAccess {
            guard address >= 0 && address < registers.count else { return 0 }
            return registers[address]
        }
    }
    
    private func handleConnection(_ connection: NWConnection) {
        connections[ObjectIdentifier(connection)] = connection
        receiveBuffers[ObjectIdentifier(connection)] = ModbusTCPFrameBuffer()
        connection.start(queue: queue)
        receiveLoop(on: connection)
    }
    
    private func receiveLoop(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 260) { [weak self] content, context, isComplete, error in
            guard let self = self, let data = content, !data.isEmpty else {
                if let error = error {
                    self?.emitDiagnosticLog("Modbus connection error: \(error)")
                } else if isComplete {
                    self?.emitDiagnosticLog("Modbus connection closed by PLC: \(String(describing: connection.endpoint))")
                }
                self?.removeConnection(ObjectIdentifier(connection))
                connection.cancel()
                return
            }


            let key = ObjectIdentifier(connection)
            guard var frameBuffer = self.receiveBuffers[key] else { connection.cancel(); return }
            frameBuffer.append(data)
            self.receiveBuffers[key] = frameBuffer

            self.processNextBufferedFrame(on: connection)
        }
    }
    
    private func removeConnection(_ key: ObjectIdentifier) {
        connections.removeValue(forKey: key)
        receiveBuffers.removeValue(forKey: key)
        if reportPeer == key { resetReportSource(reason: "PLC 连接已断开") }
    }

    func handleModbusRequest(data: Data) -> Data? {
        withRegisterAccess { processRequest(data, peer: nil) }
    }

    private func processRequest(_ data: Data, peer: ObjectIdentifier?) -> Data? {
        checkDeadlines()
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes.count <= 260, bytes[2] == 0, bytes[3] == 0,
              (Int(bytes[4]) << 8 | Int(bytes[5])) == bytes.count - 6 else { return nil }
        
        let transactionID = [bytes[0], bytes[1]]
        let protocolID = [bytes[2], bytes[3]]
        let unitID = bytes[6]
        let functionCode = bytes[7]

        if functionCode == 0x03 {
            guard bytes.count >= 12 else {
                emitDiagnosticLog("ModbusTCPServer rejected FC3 request: bytes=\(bytes.count), reason=short_frame")
                return buildExceptionResponse(
                    transactionID: transactionID,
                    protocolID: protocolID,
                    unitID: unitID,
                    functionCode: functionCode,
                    exceptionCode: 0x03
                )
            }

            let rawStartAddress = Int(bytes[8]) << 8 | Int(bytes[9])
            let startAddress = normalizeRegisterAddress(rawStartAddress)

            // Read Holding Registers
            let quantity = Int(bytes[10]) << 8 | Int(bytes[11])
            guard quantity > 0 && quantity <= 125 && startAddress >= 0 && startAddress + quantity <= registers.count else {
                emitDiagnosticLog("ModbusTCPServer rejected FC3 request: rawStart=\(rawStartAddress), normalizedStart=\(startAddress), quantity=\(quantity), registerCount=\(registers.count)")
                return buildExceptionResponse(
                    transactionID: transactionID,
                    protocolID: protocolID,
                    unitID: unitID,
                    functionCode: functionCode,
                    exceptionCode: 0x02
                )
            }

            
            let byteCount = UInt8(quantity * 2)
            let newLength = UInt16(3 + byteCount)
            
            var response = [UInt8]()
            response.append(contentsOf: transactionID)
            response.append(contentsOf: protocolID)
            response.append(UInt8(newLength >> 8))
            response.append(UInt8(newLength & 0xFF))
            response.append(unitID)
            response.append(functionCode)
            response.append(byteCount)
            
            for i in 0..<quantity {
                let value = getRegister(address: startAddress + i)
                response.append(UInt8(value >> 8))
                response.append(UInt8(value & 0xFF))
            }
            observeNeutralRead(start: startAddress, count: quantity, peer: peer)
            return Data(response)
            
        } else if functionCode == 0x06 {
            guard bytes.count >= 12 else {
                emitDiagnosticLog("ModbusTCPServer rejected FC6 request: bytes=\(bytes.count), reason=short_frame")
                return buildExceptionResponse(
                    transactionID: transactionID,
                    protocolID: protocolID,
                    unitID: unitID,
                    functionCode: functionCode,
                    exceptionCode: 0x03
                )
            }

            let rawStartAddress = Int(bytes[8]) << 8 | Int(bytes[9])
            let startAddress = normalizeRegisterAddress(rawStartAddress)

            // Write Single Register
            let value = UInt16(bytes[10]) << 8 | UInt16(bytes[11])
            guard acceptsPLCWrite(startAddress, count: 1, peer: peer) else {
                emitDiagnosticLog("ModbusTCPServer rejected FC6 request: rawStart=\(rawStartAddress), normalizedStart=\(startAddress), value=\(value), registerCount=\(registers.count)")
                return buildExceptionResponse(
                    transactionID: transactionID,
                    protocolID: protocolID,
                    unitID: unitID,
                    functionCode: functionCode,
                    exceptionCode: 0x02
                )
            }
            guard acceptsReportPeer(peer, offset: startAddress, count: 1) else {
                return buildExceptionResponse(transactionID: transactionID, protocolID: protocolID,
                                              unitID: unitID, functionCode: functionCode, exceptionCode: 6)
            }
            setRegister(address: startAddress, value: value)
            notifyRemoteRegisterWrites([(address: startAddress, value: value)], functionCode: functionCode)
            
            // Response for 06 is an echo of the request
            var response = [UInt8]()
            response.append(contentsOf: bytes[0..<12])
            return Data(response)
            
        } else if functionCode == 0x10 { // 0x10 is 16 in decimal (Write Multiple Registers)
            guard bytes.count >= 13 else {
                emitDiagnosticLog("ModbusTCPServer rejected FC16 request: bytes=\(bytes.count), reason=short_frame")
                return buildExceptionResponse(
                    transactionID: transactionID,
                    protocolID: protocolID,
                    unitID: unitID,
                    functionCode: functionCode,
                    exceptionCode: 0x03
                )
            }

            let rawStartAddress = Int(bytes[8]) << 8 | Int(bytes[9])
            let startAddress = normalizeRegisterAddress(rawStartAddress)

            // Write Multiple Registers
            let quantity = Int(bytes[10]) << 8 | Int(bytes[11])
            let byteCount = Int(bytes[12])
            guard byteCount == quantity * 2, bytes.count >= 13 + byteCount else {
                emitDiagnosticLog("ModbusTCPServer rejected FC16 request: rawStart=\(rawStartAddress), normalizedStart=\(startAddress), quantity=\(quantity), byteCount=\(byteCount), bytes=\(bytes.count), reason=invalid_length")
                return buildExceptionResponse(
                    transactionID: transactionID,
                    protocolID: protocolID,
                    unitID: unitID,
                    functionCode: functionCode,
                    exceptionCode: 0x03
                )
            }
            guard acceptsPLCWrite(startAddress, count: quantity, peer: peer), quantity <= 123 else {
                emitDiagnosticLog("ModbusTCPServer rejected FC16 request: rawStart=\(rawStartAddress), normalizedStart=\(startAddress), quantity=\(quantity), byteCount=\(byteCount), registerCount=\(registers.count)")
                return buildExceptionResponse(
                    transactionID: transactionID,
                    protocolID: protocolID,
                    unitID: unitID,
                    functionCode: functionCode,
                    exceptionCode: 0x02
                )
            }


            guard acceptsReportPeer(peer, offset: startAddress, count: quantity) else {
                return buildExceptionResponse(transactionID: transactionID, protocolID: protocolID,
                                              unitID: unitID, functionCode: functionCode, exceptionCode: 6)
            }
            var writtenRegisters: [(address: Int, value: UInt16)] = []
            for i in 0..<quantity {
                let valueOffset = 13 + (i * 2)
                let value = UInt16(bytes[valueOffset]) << 8 | UInt16(bytes[valueOffset + 1])
                setRegister(address: startAddress + i, value: value)
                writtenRegisters.append((address: startAddress + i, value: value))
            }
            notifyRemoteRegisterWrites(writtenRegisters, functionCode: functionCode)
            
            // Response for 16 is echoing address and quantity
            let newLength = UInt16(6)
            var response = [UInt8]()
            response.append(contentsOf: transactionID)
            response.append(contentsOf: protocolID)
            response.append(UInt8(newLength >> 8))
            response.append(UInt8(newLength & 0xFF))
            response.append(unitID)
            response.append(functionCode)
            response.append(UInt8(rawStartAddress >> 8))
            response.append(UInt8(rawStartAddress & 0xFF))
            response.append(UInt8(quantity >> 8))
            response.append(UInt8(quantity & 0xFF))
            return Data(response)
        } else if functionCode == 0x17 {
            guard bytes.count >= 17 else {
                emitDiagnosticLog("ModbusTCPServer rejected FC23 request: bytes=\(bytes.count), reason=short_frame")
                return buildExceptionResponse(
                    transactionID: transactionID,
                    protocolID: protocolID,
                    unitID: unitID,
                    functionCode: functionCode,
                    exceptionCode: 0x03
                )
            }

            let rawReadStart = Int(bytes[8]) << 8 | Int(bytes[9])
            let readStart = normalizeRegisterAddress(rawReadStart)
            let readQuantity = Int(bytes[10]) << 8 | Int(bytes[11])
            let rawWriteStart = Int(bytes[12]) << 8 | Int(bytes[13])
            let writeStart = normalizeRegisterAddress(rawWriteStart)
            let writeQuantity = Int(bytes[14]) << 8 | Int(bytes[15])
            let byteCount = Int(bytes[16])


            guard byteCount == writeQuantity * 2, bytes.count >= 17 + byteCount else {
                emitDiagnosticLog("ModbusTCPServer rejected FC23 request: reason=invalid_length, readQuantity=\(readQuantity), writeQuantity=\(writeQuantity), byteCount=\(byteCount), bytes=\(bytes.count)")
                return buildExceptionResponse(
                    transactionID: transactionID,
                    protocolID: protocolID,
                    unitID: unitID,
                    functionCode: functionCode,
                    exceptionCode: 0x03
                )
            }

            guard readQuantity > 0, readQuantity <= 125, readStart >= 0, readStart + readQuantity <= registers.count, writeQuantity <= 121, acceptsPLCWrite(writeStart, count: writeQuantity, peer: peer) else {
                emitDiagnosticLog("ModbusTCPServer rejected FC23 request: rawReadStart=\(rawReadStart), normalizedReadStart=\(readStart), rawWriteStart=\(rawWriteStart), normalizedWriteStart=\(writeStart), readQuantity=\(readQuantity), writeQuantity=\(writeQuantity), registerCount=\(registers.count)")
                return buildExceptionResponse(
                    transactionID: transactionID,
                    protocolID: protocolID,
                    unitID: unitID,
                    functionCode: functionCode,
                    exceptionCode: 0x02
                )
            }

            guard acceptsReportPeer(peer, offset: writeStart, count: writeQuantity) else {
                return buildExceptionResponse(transactionID: transactionID, protocolID: protocolID,
                                              unitID: unitID, functionCode: functionCode, exceptionCode: 6)
            }
            var writtenRegisters: [(address: Int, value: UInt16)] = []
            for i in 0..<writeQuantity {
                let valueOffset = 17 + (i * 2)
                let value = UInt16(bytes[valueOffset]) << 8 | UInt16(bytes[valueOffset + 1])
                setRegister(address: writeStart + i, value: value)
                writtenRegisters.append((address: writeStart + i, value: value))
            }
            notifyRemoteRegisterWrites(writtenRegisters, functionCode: functionCode)

            let responseByteCount = UInt8(readQuantity * 2)
            let newLength = UInt16(3 + responseByteCount)
            var response = [UInt8]()
            response.append(contentsOf: transactionID)
            response.append(contentsOf: protocolID)
            response.append(UInt8(newLength >> 8))
            response.append(UInt8(newLength & 0xFF))
            response.append(unitID)
            response.append(functionCode)
            response.append(responseByteCount)
            for i in 0..<readQuantity {
                let value = getRegister(address: readStart + i)
                response.append(UInt8(value >> 8))
                response.append(UInt8(value & 0xFF))
            }
            observeNeutralRead(start: readStart, count: readQuantity, peer: peer)
            return Data(response)
        }
        emitDiagnosticLog("ModbusTCPServer unsupported function code FC\(functionCode)")

        return buildExceptionResponse(
            transactionID: transactionID,
            protocolID: protocolID,
            unitID: unitID,
            functionCode: functionCode,
            exceptionCode: 0x01
        )
    }

    // The external PLC owns reports. Command words 40011–40016 belong exclusively to the gateway.
    private func acceptsPLCWrite(_ offset: Int, count: Int, peer: ObjectIdentifier?) -> Bool {
        guard offset >= 0, count > 0, offset + count <= registers.count else { return false }
        let range = offset..<(offset + count)
        // Source and event sequence are one report. A partial write cannot refresh either word.
        if range.overlaps(120..<122) && !(range.contains(120) && range.contains(121)) {
            if reportPeer == nil || reportPeer == peer {
                resetHandback()
                localHeld = nil
                sourceStamp = nil
                _ = invalidateBinding(reason: "PLC 控制来源报告不完整", clearUnbound: true)
            }
            return false
        }
        return !range.overlaps(10..<16)
    }

    private func acceptsReportPeer(_ peer: ObjectIdentifier?, offset: Int, count: Int) -> Bool {
        let range = offset..<(offset + count)
        guard let peer, range.overlaps(100..<105) || range.overlaps(120..<122) else { return true }
        if let reportPeer { return peer == reportPeer }
        reportPeer = peer
        return true
    }

    private func reportAgeMs(in indices: Range<Int> = 0..<3) -> Double? {
        let stamps = statusStamps[indices]
        guard stamps.allSatisfy({ $0 != nil }), let oldest = stamps.compactMap({ $0 }).min() else { return nil }
        return Double(now() - oldest) / 1_000_000
    }

    func populateReport(_ snapshot: inout GatewaySnapshot) {
        withRegisterAccess {
            snapshot.plcReportSourceID = sourceID
            guard registers.count > 102, let age = reportAgeMs() else { return }
            snapshot.plcReportSequence = reportSequence
            snapshot.plcReportAgeMs = age
            snapshot.plcHeartbeat = registers[100]
            snapshot.plcRunning = registers[101]
            snapshot.plcVacuum = registers[102]
        }
    }

    private func resetHandback() {
        handbackConfirmed = false
        neutralReadAt = nil
        feedbackAfterNeutral.removeAll(keepingCapacity: true)
    }

    // The reporting PLC's next scan after handback must actually consume both zero
    // direction words. A read by a separate monitoring client proves nothing.
    private func observeNeutralRead(start: Int, count: Int, peer: ObjectIdentifier?) {
        let range = start..<(start + count)
        guard peer == reportPeer, !handbackConfirmed, neutralReadAt == nil,
              !counterFault, localHeld == false, let stamp = sourceStamp, now() - stamp <= 1_000_000_000,
              range.contains(14), range.contains(15), registers[14] == 0, registers[15] == 0 else { return }
        neutralReadAt = now()
    }

    private var controlSource: String {
        guard !counterFault, let stamp = sourceStamp, let localHeld else { return "unknown" }
        guard now() - stamp <= 1_000_000_000 else { return "stale" }
        if localHeld { return "local" }
        if observedReportGap { return "stale" }
        guard handbackConfirmed else { return "awaitingNeutral" }
        guard let age = reportAgeMs(in: 0..<5), age <= 1000 else { return "stale" }
        return "remote"
    }

    var plcControlSource: String { withRegisterAccess { controlSource } }

    private func neutralizeDirections(allGatewayDirections: Bool = false) -> [RegisterWriteEvent] {
        let writes = [14, 15].compactMap { address -> RegisterWriteEvent? in
            guard allGatewayDirections || headsetDirections.contains(address) else { return nil }
            headsetDirections.remove(address)
            guard registers.indices.contains(address), registers[address] != 0 else { return nil }
            registers[address] = 0
            return RegisterWriteEvent(address: address, value: 0)
        }
        return writes
    }

    // PLC I/O and remote admission share this queue. Disconnecting the token here fences
    // queued commands even before the main actor has processed its status notification.
    private func invalidateBinding(reason: String, clearUnbound: Bool = false, notify: Bool = true) -> [RegisterWriteEvent] {
        guard boundToken != nil || clearUnbound else { return [] }
        boundToken = nil
        invalidationReason = reason
        let writes = neutralizeDirections(allGatewayDirections: clearUnbound)
        updateWatchdog()
        if notify { onControlSourceEvent?(reason, writes) }
        return writes
    }

    private func resetReportSource(reason: String) {
        reportPeer = nil
        resetHandback()
        observedReportGap = false
        sourceStamp = nil
        localHeld = nil
        takeoverCount = nil
        counterFault = false
        statusStamps = Array(repeating: nil, count: statusStamps.count)
        _ = invalidateBinding(reason: reason, clearUnbound: true)
    }

    private var hasGatewayMotion: Bool {
        [14, 15].contains { registers.indices.contains($0) && registers[$0] != 0 }
    }

    private func updateWatchdog() {
        guard usesSystemClock else { return }
        guard boundToken != nil || hasGatewayMotion else {
            watchdog?.cancel()
            watchdog = nil
            return
        }
        guard watchdog == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.checkDeadlines() }
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        watchdog = timer
        timer.resume()
    }

    private func checkDeadlines() {
        let stamp = now()
        let expiredSource = sourceStamp.map { stamp - $0 > 1_000_000_000 } ?? false
        let expiredStatus = statusStamps.contains { $0.map { stamp - $0 > 1_000_000_000 } ?? false }
        if (expiredSource || expiredStatus) && !observedReportGap {
            observedReportGap = true
            resetHandback()
        }
        if let readAt = neutralReadAt, stamp - readAt > 1_000_000_000 { resetHandback() }
        guard boundToken != nil || (sourceStamp != nil && hasGatewayMotion) else { return }
        if controlSource != "remote" {
            _ = invalidateBinding(reason: "PLC 控制来源或状态反馈已失效", clearUnbound: true)
            return
        }
        guard boundToken != nil else { return }
        if stamp >= fieldDeadline { _ = invalidateBinding(reason: "30 秒试验准许已到期") }
        else if stamp > heartbeatDeadline { _ = invalidateBinding(reason: "Vision Pro 控制心跳超时") }
    }

    func grantFieldControl(authority: FieldLeaseAuthority, sessionID: String, scope: Set<PLCAction>,
                           trial30s: Bool = false) -> Bool {
        withRegisterAccess {
            refreshFieldLease(authority: authority)
            guard controlSource == "remote", authority.fieldPermission, !scope.isEmpty else { return false }
            _ = neutralizeDirections(allGatewayDirections: true)
            authority.grant(sessionID: sessionID, scope: scope, trial30s: trial30s)
            boundToken = authority.lease?.leaseId
            heartbeatDeadline = now() + authority.heartbeatRemainingNs
            fieldDeadline = trial30s ? now() + 30_000_000_000 : .max
            updateWatchdog()
            return true
        }
    }

    func refreshFieldLease(authority: FieldLeaseAuthority) {
        withRegisterAccess {
            checkDeadlines()
            authority.observeSource(controlSource)
            guard let lease = authority.lease, !lease.isRevoked else { return }
            let state = authority.status
            if state != "active" {
                let reason = state == "expired" ? "30 秒试验准许已到期" : "Vision Pro 控制心跳超时"
                _ = invalidateBinding(reason: reason)
                authority.noteLoss(reason)
            } else if boundToken != lease.leaseId {
                authority.revoke(reason: invalidationReason)
            } else {
                heartbeatDeadline = now() + authority.heartbeatRemainingNs
            }
        }
    }

    @discardableResult
    func revokeFieldControl(authority: FieldLeaseAuthority, reason: String) -> [RegisterWriteEvent] {
        withRegisterAccess {
            authority.revoke(reason: reason)
            return invalidateBinding(reason: reason, notify: false)
        }
    }

    func setHeadsetLocked(_ locked: Bool, message: ControlClientMessage, authority: FieldLeaseAuthority)
        -> (accepted: Bool, message: String, writes: [RegisterWriteEvent]) {
        withRegisterAccess {
            refreshFieldLease(authority: authority)
            guard let token = boundToken, token == message.controlLeaseID,
                  authority.setHeadsetLocked(locked, message: message) else {
                return (false, "现场准许或头显锁定状态已改变", [])
            }
            boundToken = authority.lease?.leaseId
            let writes = locked ? neutralizeDirections() : []
            return (true, locked ? "头显已锁定" : "头显已解锁", writes)
        }
    }

    func commitRemote(_ message: ControlClientMessage, authority: FieldLeaseAuthority, sessionAllowed: Bool) -> GateDecision {
        withRegisterAccess {
            refreshFieldLease(authority: authority)
            if boundToken != nil, authority.rotateFullRequestWindow(for: message) {
                // Retire every ID from the old window together with its bearer. A delayed
                // old stop might now be refused, so also release any headset-owned motion.
                boundToken = authority.lease?.leaseId
                let writes = neutralizeDirections()
                onControlSourceEvent?("已更新头显命令凭据，请重新操作", writes)
            }
            let tokenBound = boundToken != nil && boundToken == message.controlLeaseID
            let decision = authority.decide(message, sessionAllowed: sessionAllowed && tokenBound) { action, writes in
                guard self.registers.count > 104 else { return false }
                switch action {
                case .stopTravel, .stopRotation, .stopPump, .emergencyStop: return true
                default: break
                }
                if (action == .travelEnable || action == .cylinderEnable) && writes.first?.value == 0 { return true }
                guard let age = self.reportAgeMs(), age <= 1_000, self.registers[104] == 0 else { return false }
                switch action {
                case .moveForward, .moveBackward, .rotateClockwise, .rotateCounterclockwise:
                    return self.registers[101] == 1 && self.registers[12] == 1
                case .cylinderEnable: return self.registers[101] == 1
                default: return true
                }
            }
            if decision.accepted {
                for write in decision.writes {
                    registers[write.address] = write.value
                    if (14...15).contains(write.address) {
                        if write.value == 0 { headsetDirections.remove(write.address) }
                        else { headsetDirections.insert(write.address) }
                    }
                }
            } else if authority.lease?.isRevoked == true {
                _ = invalidateBinding(reason: authority.revokeReason ?? "现场准许已撤销")
            }
            return decision
        }
    }

    private func withRegisterAccess<T>(_ block: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return block()
        }

        return queue.sync(execute: block)
    }

    private func normalizeRegisterAddress(_ rawAddress: Int) -> Int {
        // Accept both Modbus PDU offsets (e.g. 100) and absolute 4x addresses (e.g. 40101).
        if (40001...49999).contains(rawAddress) {
            return rawAddress - 40001
        }
        return rawAddress
    }

    private func buildExceptionResponse(
        transactionID: [UInt8],
        protocolID: [UInt8],
        unitID: UInt8,
        functionCode: UInt8,
        exceptionCode: UInt8
    ) -> Data {
        Data([
            transactionID[0], transactionID[1],
            protocolID[0], protocolID[1],
            0x00, 0x03,
            unitID,
            functionCode | 0x80,
            exceptionCode
        ])
    }

    private func notifyRemoteRegisterWrites(_ writes: [(address: Int, value: UInt16)], functionCode: UInt8) {
        guard !writes.isEmpty else { return }
        let stamp = now()
        if let source = writes.first(where: { $0.address == 120 })?.value,
           let count = writes.first(where: { $0.address == 121 })?.value {
            let changed = takeoverCount.map { $0 != count } ?? false
            let wasHeld = localHeld
            if changed { counterFault = false }
            if source == 1 && wasHeld == false && !changed { counterFault = true }
            localHeld = source <= 1 ? source == 1 : nil
            if changed || wasHeld != localHeld || localHeld == nil { resetHandback() }
            sourceStamp = stamp
            takeoverCount = count
            if localHeld == nil || changed || (source == 1 && wasHeld != true) {
                let reason = source > 1 ? "PLC 控制来源无效" :
                    (counterFault ? "现场遥控接管时计数未更新" : "现场遥控器已接管")
                _ = invalidateBinding(reason: reason, clearUnbound: true)
            }
        }
        var containsStatus = false
        for write in writes where (100...104).contains(write.address) {
            statusStamps[write.address - 100] = stamp
            if neutralReadAt != nil { feedbackAfterNeutral.insert(write.address) }
            containsStatus = containsStatus || write.address <= 102
        }
        if let sourceStamp, stamp - sourceStamp <= 1_000_000_000,
           let age = reportAgeMs(in: 0..<5), age <= 1000 {
            observedReportGap = false
            if neutralReadAt != nil && feedbackAfterNeutral.count == 5 {
                handbackConfirmed = true
                neutralReadAt = nil
                feedbackAfterNeutral.removeAll(keepingCapacity: true)
            }
        }
        if containsStatus { reportSequence &+= 1 }
        let summary = writes.map { "\($0.address)=\($0.value)" }.joined(separator: ", ")
        emitDiagnosticLog("ModbusTCPServer remote write FC\(functionCode): \(summary)")
        onRegistersWritten?(writes)
    }

    private func emitDiagnosticLog(_ message: String) {
        print(message)
        onDiagnosticLog?(message)
    }

    private func processNextBufferedFrame(on connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        guard var frameBuffer = receiveBuffers[key] else { return }

        guard let frame = frameBuffer.popNextFrame() else {
            receiveBuffers[key] = frameBuffer

            receiveLoop(on: connection)
            return
        }

        receiveBuffers[key] = frameBuffer


        guard let responseData = processRequest(frame, peer: key) else {
            processNextBufferedFrame(on: connection)
            return
        }

        connection.send(content: responseData, completion: .contentProcessed({ [weak self] sendError in
            guard let self = self else { return }
            if let sendError = sendError {
                self.emitDiagnosticLog("Failed to send Modbus response: \(sendError)")
                self.removeConnection(key)
                connection.cancel()
                return
            }

            self.processNextBufferedFrame(on: connection)
        }))
    }
}
