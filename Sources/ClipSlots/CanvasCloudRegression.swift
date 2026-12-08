#if DEBUG
import AppKit
import ClipSlotsKit

private final class CloudFixtureProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, [String: String], Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw CanvasCloudError.remote }
            let (status, headers, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

enum CanvasCloudRegression {
    @MainActor static func run(fixtures: URL, directory: URL, check: (Bool, String) -> Void) async {
        do {
            func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
            func body(_ request: URLRequest) -> Data? {
                if let data = request.httpBody { return data }
                guard let stream = request.httpBodyStream else { return nil }
                stream.open(); defer { stream.close() }
                var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }; data.append(contentsOf: buffer.prefix(count))
                }
                return data
            }
            let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [CloudFixtureProtocol.self]
            let client = CanvasCloudClient(http: .init(configuration: configuration))
            defer { CloudFixtureProtocol.handler = nil }
            var config = CanvasCloudConfiguration(); config.prompt = "Piano"; config.duration = 4
            CloudFixtureProtocol.handler = { request in
                guard request.url?.path == "/v1/music", request.value(forHTTPHeaderField: "xi-api-key") == "fixture-key",
                      let data = body(request), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      object["music_length_ms"] as? Int == 4000, object["force_instrumental"] as? Bool == true else {
                    throw CanvasCloudError.remote
                }
                return (200, ["Content-Type": "audio/mpeg", "song-id": "fixture-song"], Data(repeating: 42, count: 64))
            }
            let music = try await client.audio(config, key: "fixture-key")
            check(music.data.count == 64 && music.metadata.taskID == "fixture-song", "fixture ElevenLabs music body and raw response")
            CloudFixtureProtocol.handler = { _ in (401, [:], Data()) }
            do { _ = try await client.audio(config, key: "fixture-key"); check(false, "fixture auth failure") }
            catch { check(error is CanvasCloudError, "fixture auth failure") }
            config.provider = .miniMax; config.lyrics = "hello"; config.instrumental = false
            CloudFixtureProtocol.handler = { request in
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key" else { throw CanvasCloudError.remote }
                return (200, [:], try json(["base_resp": ["status_code": 0], "data": ["status": 2, "audio": String(repeating: "ab", count: 32)]]))
            }
            let minimax = try await client.audio(config, key: "fixture-key")
            check(minimax.data == Data(repeating: 0xab, count: 32), "fixture MiniMax bounded hex decode")
            var requests = 0
            CloudFixtureProtocol.handler = { _ in requests += 1; return (503, [:], Data()) }
            for (provider, mode) in [(CanvasCloudConfiguration.Provider.tripo, CanvasCloudConfiguration.Mode.text3D),
                                     (.tripo, .image3D), (.tripo, .rig), (.tripo, .animate), (.worldLabs, .world)] {
                var retired = CanvasCloudConfiguration(); retired.provider = provider; retired.mode = mode
                retired.prompt = "legacy"; retired.inputAttachmentID = "image"; retired.sourceTaskID = "source"
                do { _ = try await client.audio(retired, key: "fixture-key"); check(false, "retired \(mode) rejects") }
                catch { check(requests == 0, "retired \(mode) rejects before HTTP") }
                check(try JSONDecoder().decode(CanvasCloudConfiguration.self, from: JSONEncoder().encode(retired)) == retired,
                    "retired \(mode) configuration roundtrips")
            }
            check(!CanvasCloudClient.allowedDownloadURL(URL(string: "https://127.0.0.1/a")!)
                && !CanvasCloudClient.allowedDownloadURL(URL(string: "http://cdn.example.com/a")!)
                && !CanvasCloudClient.allowedDownloadURL(URL(string: "https://name:secret@cdn.example.com/a")!),
                "cloud transport rejects local cleartext and credential URLs")
            let request = URLRequest(url: URL(string: "https://cdn.example.com/bounded")!)
            CloudFixtureProtocol.handler = { _ in (200, [:], Data(repeating: 1, count: 500)) }
            do { _ = try await client.http.send(request, limit: 100); check(false, "fixture streamed byte bound") }
            catch { check(true, "fixture streamed byte bound") }
            let old = CanvasToolConfiguration()
            var oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
            oldJSON.removeValue(forKey: "cloudGeneration"); oldJSON.removeValue(forKey: "cloudResources")
            var oldStage = oldJSON["stage"] as! [String: Any]; oldStage.removeValue(forKey: "advanced"); oldJSON["stage"] = oldStage
            check(try JSONDecoder().decode(CanvasToolConfiguration.self, from: json(oldJSON)) == old,
                "legacy tool configuration remains decodable")
        } catch { check(false, "cloud regression exception: \(error.localizedDescription)") }
    }
}
#endif
