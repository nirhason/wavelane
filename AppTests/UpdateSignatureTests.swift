import CryptoKit
import Foundation
import Network
import Sparkle
import Testing

/// The promise that updates rest on, tried with the real Sparkle: what was
/// not signed with our key is not installed. A made-up app in a temporary
/// folder is offered a newer version from this Mac; the keys live only as
/// long as the test.
@MainActor @Suite(.serialized) struct UpdateSignatureTests {
    @Test func theRealUpdateIsInstalled() async throws {
        // Without this, a test that refuses everything would pass as well.
        let outcome = try await offer { archive, key in (archive, try key.signature(for: archive)) }
        #expect(outcome == .installed)
    }

    @Test func oneChangedByteIsRefused() async throws {
        let outcome = try await offer { archive, key in
            var changed = archive
            changed[changed.count / 2] ^= 0xFF
            return (changed, try key.signature(for: archive))
        }
        #expect(outcome == .refused)
    }

    @Test func anotherKeyIsRefused() async throws {
        let outcome = try await offer { archive, _ in
            (archive, try Curve25519.Signing.PrivateKey().signature(for: archive))
        }
        #expect(outcome == .refused)
    }

    @Test func noSignatureIsRefused() async throws {
        let outcome = try await offer { archive, _ in (archive, nil) }
        #expect(outcome == .refused)
    }

    // MARK: -

    /// What became of an update of which `sign` gives the bytes served and
    /// the signature claimed for them.
    private func offer(
        test: String = #function, _ sign: (Data, Curve25519.Signing.PrivateKey) throws -> (Data, Data?)
    ) async throws -> Outcome {
        let folder = FileManager.default.temporaryDirectory.appending(path: "UpdateSignatureTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = Curve25519.Signing.PrivateKey()
        // One for each test, and the same in every run: macOS keeps a small
        // settings file for every name it has ever seen.
        let id = "dev.wavelane.updatetest.\(test.prefix { $0 != "(" })"
        defer {
            // What Sparkle keeps for every app it updates.
            UserDefaults.standard.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: .cachesDirectory.appending(path: id))
        }

        let server = try await LocalServer()
        defer { server.stop() }
        func app(build: String, in name: String) throws -> URL {
            let app = folder.appending(path: "\(name)/Probe.app")
            let programs = app.appending(path: "Contents/MacOS")
            try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
            let program = programs.appending(path: "Probe")
            try Data("#!/bin/sh\n".utf8).write(to: program)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
            let info: [String: Any] = [
                "CFBundleIdentifier": id, "CFBundleName": "Probe", "CFBundleExecutable": "Probe",
                "CFBundlePackageType": "APPL", "CFBundleVersion": build, "CFBundleShortVersionString": build,
                "SUPublicEDKey": key.publicKey.rawRepresentation.base64EncodedString(),
                "SUFeedURL": server.address("appcast.xml"),
                "SUEnableAutomaticChecks": false, "SUVerifyUpdateBeforeExtraction": true,
            ]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: app.appending(path: "Contents/Info.plist"))
            return app
        }
        let host = try app(build: "1", in: "installed")
        let zip = folder.appending(path: "Probe.zip")
        let new = try app(build: "2", in: "new")
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            let ditto = Process()
            ditto.executableURL = URL(filePath: "/usr/bin/ditto")
            ditto.arguments = ["-c", "-k", "--keepParent", new.path, zip.path]
            ditto.terminationHandler = { _ in done.resume() }
            do { try ditto.run() } catch { done.resume(throwing: error) }
        }
        let (served, signature) = try sign(try Data(contentsOf: zip), key)
        let claim = signature.map { "sparkle:edSignature=\"\($0.base64EncodedString())\" " } ?? ""
        server.serve("Probe.zip", served)
        server.serve("appcast.xml", Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
        <title>2</title><sparkle:version>2</sparkle:version>
        <enclosure url="\(server.address("Probe.zip"))" length="\(served.count)" type="application/octet-stream" \(claim)/>
        </item></channel></rss>
        """.utf8))

        let bundle = try #require(Bundle(url: host))
        let driver = YesDriver()
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: nil)
        try updater.start()
        updater.checkForUpdates()
        let outcome = await driver.outcome()
        // What counts is which version is in place, whatever was said.
        let info = NSDictionary(contentsOf: host.appending(path: "Contents/Info.plist"))
        #expect(info?["CFBundleVersion"] as? String == (outcome == .installed ? "2" : "1"))
        return outcome
    }
}

private enum Outcome: Equatable {
    case installed
    /// Turned down because of its signature.
    case refused
    /// Anything else: nothing was proved.
    case other(String)
}

/// A user who agrees to everything, so that a refusal is Sparkle's own.
@MainActor
private final class YesDriver: NSObject, SPUUserDriver {
    private var result: Outcome?
    private var waiting: CheckedContinuation<Outcome, Never>?

    func outcome() async -> Outcome {
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { self?.end(.other("nothing happened for a minute")) }
        }
        defer { timeout.cancel() }
        if let result { return result }
        return await withCheckedContinuation { waiting = $0 }
    }

    private func end(_ outcome: Outcome) {
        guard result == nil else { return }
        result = outcome
        waiting?.resume(returning: outcome)
        waiting = nil
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }
    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(.install)
    }
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(.install)
    }
    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        // The reason is inside: "could not be installed", because of its signature.
        var codes: [Int] = [], text = ""
        var next: NSError? = error as NSError
        while let error = next {
            codes.append(error.code)
            text += "\(error.code) \(error.localizedDescription) "
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        end(codes.contains(Int(SUError.validationError.rawValue)) ? .refused : .other(text))
    }
    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        end(.other("not offered: \(error.localizedDescription)"))
    }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        end(.installed)
    }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}
    func showDownloadInitiated(cancellation: @escaping () -> Void) {}
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showDownloadDidStartExtractingUpdate() {}
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {}
    func dismissUpdateInstallation() {}
}

/// A few files over HTTP, to this Mac only.
private final class LocalServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalServer")
    private var files: [String: Data] = [:]

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.answer($0) }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                guard case .ready = state else { return }
                listener.stateUpdateHandler = nil
                ready.resume()
            }
            listener.start(queue: queue)
        }
    }

    func address(_ file: String) -> String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/\(file)" }
    func serve(_ file: String, _ data: Data) { queue.sync { files[file] = data } }
    func stop() { listener.cancel() }

    private func answer(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] request, _, _, _ in
            // "GET /appcast.xml HTTP/1.1": the name is what is asked for.
            let line = String(decoding: request ?? Data(), as: UTF8.self).split(separator: " ")
            let name = line.count > 1 ? String(line[1].dropFirst().prefix { $0 != "?" }) : ""
            let file = self?.files[name]
            let head = "HTTP/1.1 \(file == nil ? "404 Not Found" : "200 OK")\r\nContent-Length: \(file?.count ?? 0)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + (file ?? Data()), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
