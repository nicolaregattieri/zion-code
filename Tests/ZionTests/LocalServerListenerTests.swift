import XCTest
@testable import Zion

/// Disconnect and idle unload must stop the process that LISTENS on the
/// local server port, never a client of it (Zion itself holds keep-alive
/// connections to the server).
final class LocalServerListenerTests: XCTestCase {

    func testLsofAsksOnlyForListeners() {
        XCTAssertEqual(LocalServerLauncher.lsofListenArguments(port: 8080), ["-nP", "-ti", "tcp:8080", "-sTCP:LISTEN"])
    }

    func testParseDropsOwnPID() {
        XCTAssertEqual(LocalServerLauncher.parseListenerPIDs("100\n200\n\n", excluding: 100), [200])
        XCTAssertEqual(LocalServerLauncher.parseListenerPIDs("", excluding: 1), [])
    }

    /// Real processes: a Python HTTP server listens, this test process opens a
    /// keep-alive connection to it. Before the fix, `lsof -ti :<port>` listed
    /// both and the lower PID (the client) was the one killed.
    func testListenerLookupIgnoresConnectedClient() throws {
        let port = Int.random(in: 20000...29999)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1"]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer { server.terminate() }

        // Wait for the listener and keep a client socket open from this process.
        var client: InputStream?
        var output: OutputStream?
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, LocalServerLauncher.listenerPIDs(port: port).isEmpty {
            Thread.sleep(forTimeInterval: 0.1)
        }
        Stream.getStreamsToHost(withName: "127.0.0.1", port: port, inputStream: &client, outputStream: &output)
        client?.open(); output?.open()
        defer { client?.close(); output?.close() }
        Thread.sleep(forTimeInterval: 0.3)

        XCTAssertEqual(LocalServerLauncher.listenerPIDs(port: port), [server.processIdentifier])
    }
}
