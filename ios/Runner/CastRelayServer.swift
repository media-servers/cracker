import AVFoundation
import Foundation
import Network
import UIKit
import Darwin

/// On-demand iOS HTTP media relay, Bonjour advertiser/browser, and SyncPlay bridge
/// using Apple's native `Network.framework` (`NWListener` / `NWBrowser`).
final class CastRelayServer {
    static let shared = CastRelayServer()

    private let queue = DispatchQueue(label: "com.cheesy.cracker.castrelay", qos: .userInitiated)
    private var listener: NWListener?
    private var boundPort: UInt16 = 0
    private var boundIp: String?
    private var resolvedMdnsName: String?
    private var preferredHostname: String = "cracker"
    private var customLogoPath: String?

    private var upstreamUrl: String?
    private var subtitleUpstreamUrl: String?
    private var mediaTitle: String = "Cracker Stream"
    private var contentType: String = "video/mp4"

    private var syncPlaying: Bool = false
    private var syncPositionSec: Double = 0
    private var syncUpdatedAt: Int64 = 0
    private var mediaVersion: Int = 1
    private var subtitleVersion: Int = 1
    private var subtitleEnabled: Bool = false
    private var totalDurationSec: Double = 0

    private var audioEngine: AVAudioEngine?
    private var silentSourceNode: AVAudioSourceNode?

    var onSyncAction: ((String) -> Void)?
    var onBrowserConnectedChanged: ((Bool) -> Void)?

    private init() {}

    var isRunning: Bool { listener != nil }

    private func sanitizeDnsLabel(_ raw: String?) -> String {
        let trimmed = (raw ?? "cracker").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let noSuffix = trimmed.hasSuffix(".local") ? String(trimmed.dropLast(6)) : trimmed
        let replaced = noSuffix
            .replacingOccurrences(of: "[^a-z0-9-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let capped = String(replaced.prefix(63)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return capped.isEmpty ? "cracker" : capped
    }

    func startOrUpdate(
        upstreamUrl: String,
        title: String?,
        subtitleUpstreamUrl: String?,
        preferredHostname: String? = nil,
        customLogoPath: String? = nil,
        totalDurationSec: Double = 0,
        completion: @escaping (Result<[String: Any?], Error>) -> Void
    ) {
        queue.async {
            let isBurnedSub = upstreamUrl.range(of: "SubtitleMethod=Encode", options: .caseInsensitive) != nil
            self.upstreamUrl = upstreamUrl
            if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                self.mediaTitle = t
            }
            if totalDurationSec.isFinite && totalDurationSec > 0 {
                self.totalDurationSec = totalDurationSec
            }
            self.subtitleUpstreamUrl = isBurnedSub ? nil : subtitleUpstreamUrl
            self.subtitleEnabled = !isBurnedSub && !(subtitleUpstreamUrl ?? "").isEmpty
            self.contentType = self.inferContentType(upstreamUrl)
            self.preferredHostname = self.sanitizeDnsLabel(preferredHostname)
            self.customLogoPath = customLogoPath
            let masked = upstreamUrl.replacingOccurrences(of: #"(?i)(api_key=)[^&]+"#, with: "$1***", options: .regularExpression)
            NSLog("[CastRelayServer] startOrUpdate upstream=%@", masked)

            if self.listener != nil && self.boundPort > 0, let ip = self.boundIp {
                completion(.success(self.buildResponseMap(ip: ip, port: self.boundPort)))
                return
            }

            guard let wifiIp = self.getWifiIpv4Address() else {
                completion(.failure(NSError(
                    domain: "CastRelayServer",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "No Wi-Fi (en0) IPv4 address found"]
                )))
                return
            }

            self.bindFirstFreePort(lanIp: wifiIp, startPort: 3500, endPort: 4499) { result in
                switch result {
                case .success(let port):
                    self.boundIp = wifiIp
                    self.boundPort = port
                    DispatchQueue.main.async {
                        UIApplication.shared.isIdleTimerDisabled = true
                        self.startSilentKeepAlive()
                    }
                    completion(.success(self.buildResponseMap(ip: wifiIp, port: port)))
                case .failure(let err):
                    completion(.failure(err))
                }
            }
        }
    }

    func setStreamUrl(upstreamUrl: String, title: String?, subtitleUpstreamUrl: String?) {
        queue.async {
            self.upstreamUrl = upstreamUrl
            if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                self.mediaTitle = t
            }
            self.subtitleUpstreamUrl = subtitleUpstreamUrl
            self.subtitleEnabled = !(subtitleUpstreamUrl ?? "").isEmpty
            self.contentType = self.inferContentType(upstreamUrl)
        }
    }

    func setRelayTracks(audioIndex: Int?, subtitleIndex: Int?, subtitleUrl: String?, upstreamUrl: String?) {
        queue.async {
            var changed = false
            if let u = upstreamUrl, !u.isEmpty, u != self.upstreamUrl {
                self.upstreamUrl = u
                self.mediaVersion += 1
                changed = true
            } else if let aIdx = audioIndex, var cur = self.upstreamUrl, !cur.isEmpty {
                if let range = cur.range(of: #"AudioStreamIndex=[^&]*"#, options: .regularExpression) {
                    cur.replaceSubrange(range, with: "AudioStreamIndex=\(aIdx)")
                } else {
                    cur += cur.contains("?") ? "&AudioStreamIndex=\(aIdx)" : "?AudioStreamIndex=\(aIdx)"
                }
                if cur != self.upstreamUrl {
                    self.upstreamUrl = cur
                    self.mediaVersion += 1
                    changed = true
                }
            }
            let nextSubEnabled = subtitleIndex != nil && !(subtitleUrl ?? "").isEmpty
            if subtitleUrl != self.subtitleUpstreamUrl || nextSubEnabled != self.subtitleEnabled {
                self.subtitleUpstreamUrl = subtitleUrl
                self.subtitleEnabled = nextSubEnabled
                self.subtitleVersion += 1
                changed = true
            }
            if changed {
                self.syncUpdatedAt = Int64(Date().timeIntervalSince1970 * 1000)
                let raw = self.upstreamUrl ?? ""
                let masked = raw.replacingOccurrences(of: #"(?i)(api_key=)[^&]+"#, with: "$1***", options: .regularExpression)
                NSLog("[CastRelayServer] Relay upstream URL: %@", masked)
            }
        }
    }

    func updateSyncState(playing: Bool, positionSec: Double) {
        queue.async {
            self.syncPlaying = playing
            self.syncPositionSec = positionSec.isFinite && positionSec >= 0 ? positionSec : 0
            self.syncUpdatedAt = Int64(Date().timeIntervalSince1970 * 1000)
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.boundPort = 0
            self.boundIp = nil
            self.resolvedMdnsName = nil
            self.upstreamUrl = nil
            self.subtitleUpstreamUrl = nil
            self.subtitleEnabled = false
            DispatchQueue.main.async {
                self.stopSilentKeepAlive()
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    private func startSilentKeepAlive() {
        if audioEngine?.isRunning == true { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)

            let engine = AVAudioEngine()
            let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
            let source = AVAudioSourceNode { _, _, frameCount, audioBufferList -> OSStatus in
                let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
                for buf in abl {
                    if let data = buf.mData {
                        memset(data, 0, Int(buf.mDataByteSize))
                    }
                }
                _ = frameCount
                return noErr
            }
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = 0.0
            try engine.start()
            self.silentSourceNode = source
            self.audioEngine = engine
        } catch {
            print("[CastRelayServer] Silent keep-alive error: \(error)")
        }
    }

    private func stopSilentKeepAlive() {
        audioEngine?.stop()
        audioEngine = nil
        silentSourceNode = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func getNetworkInfo() -> [String: Any?] {
        return [
            "wifiLanIp": getWifiIpv4Address(),
            "boundPort": boundPort > 0 ? Int(boundPort) : nil,
            "mdnsName": resolvedMdnsName,
        ]
    }

    // MARK: - Bonjour Discovery (Cast / AirPlay)

    func scanBonjour(
        serviceType: String,
        timeoutMs: Int,
        completion: @escaping ([[String: Any?]]) -> Void
    ) {
        let cleanType = serviceType.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let descriptor = NWBrowser.Descriptor.bonjour(type: cleanType, domain: "local.")
        let params = NWParameters()
        params.includePeerToPeer = false
        params.prohibitedInterfaceTypes = [.cellular, .other]
        let browser = NWBrowser(for: descriptor, using: params)
        var results: [String: [String: Any?]] = [:]
        let lock = NSLock()

        browser.browseResultsChangedHandler = { browseResults, _ in
            for item in browseResults {
                if case let .service(name, type, domain, _) = item.endpoint {
                    let tcpParams = NWParameters.tcp
                    tcpParams.prohibitedInterfaceTypes = [.cellular, .other]
                    let conn = NWConnection(to: item.endpoint, using: tcpParams)
                    conn.stateUpdateHandler = { state in
                        if case .ready = state {
                            if let path = conn.currentPath,
                               let remote = path.remoteEndpoint,
                               case let .hostPort(host, port) = remote {
                                let hostStr = "\(host)".components(separatedBy: "%").first ?? ""
                                if !hostStr.isEmpty && !self.isTailscaleIp(hostStr) {
                                    let entry: [String: Any?] = [
                                        "name": name,
                                        "host": hostStr,
                                        "port": Int(port.rawValue),
                                        "model": nil,
                                        "serviceType": "\(type).\(domain)",
                                    ]
                                    lock.lock()
                                    results["\(hostStr):\(port.rawValue)"] = entry
                                    lock.unlock()
                                }
                            }
                            conn.cancel()
                        } else if case .failed = state {
                            conn.cancel()
                        }
                    }
                    conn.start(queue: self.queue)
                }
            }
        }

        browser.start(queue: queue)
        let delay = Double(max(1000, min(timeoutMs, 8000))) / 1000.0
        queue.asyncAfter(deadline: .now() + delay) {
            browser.cancel()
            lock.lock()
            let list = Array(results.values)
            lock.unlock()
            completion(list)
        }
    }

    // MARK: - NWListener Port Binding & Bonjour Registration

    private func bindFirstFreePort(
        lanIp: String,
        startPort: UInt16,
        endPort: UInt16,
        completion: @escaping (Result<UInt16, Error>) -> Void
    ) {
        tryBindPort(port: startPort, endPort: endPort, completion: completion)
    }

    private func tryBindPort(
        port: UInt16,
        endPort: UInt16,
        completion: @escaping (Result<UInt16, Error>) -> Void
    ) {
        if port > endPort {
            completion(.failure(NSError(
                domain: "CastRelayServer",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "No free TCP port in 3500-4499"]
            )))
            return
        }

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            tryBindPort(port: port + 1, endPort: endPort, completion: completion)
            return
        }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.prohibitedInterfaceTypes = [.cellular, .other]
            let newListener = try NWListener(using: params, on: nwPort)
            let targetServiceName = self.preferredHostname
            newListener.service = NWListener.Service(name: targetServiceName, type: "_http._tcp")

            var completed = false
            newListener.serviceRegistrationUpdateHandler = { [weak self] change in
                if case let .add(endpoint) = change,
                   case let .service(name, _, _, _) = endpoint {
                    let slug = name
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                        .replacingOccurrences(of: "[^a-z0-9-]+", with: "-", options: .regularExpression)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                    self?.resolvedMdnsName = slug.isEmpty ? targetServiceName : slug
                }
            }

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    if !completed {
                        completed = true
                        self.listener = newListener
                        completion(.success(port))
                    }
                case .failed:
                    newListener.cancel()
                    if !completed {
                        completed = true
                        self.tryBindPort(port: port + 1, endPort: endPort, completion: completion)
                    }
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            newListener.start(queue: queue)
        } catch {
            tryBindPort(port: port + 1, endPort: endPort, completion: completion)
        }
    }

    private func buildResponseMap(ip: String, port: UInt16) -> [String: Any?] {
        let baseUrl = "http://\(ip):\(port)"
        let mdnsHost = resolvedMdnsName ?? preferredHostname
        let mdnsUrl = "http://\(mdnsHost).local:\(port)"
        return [
            "mediaUrl": "\(baseUrl)/stream",
            "vttUrl": subtitleUpstreamUrl != null ? "\(baseUrl)/sub.vtt" : nil,
            "srtUrl": subtitleUpstreamUrl != null ? "\(baseUrl)/sub.srt" : nil,
            "artUrl": nil,
            "browserUrl": baseUrl,
            "mdnsName": mdnsHost,
            "mdnsUrl": mdnsUrl,
            "browserCode": "",
            "contentType": contentType,
            "boundIp": ip,
            "boundPort": Int(port),
        ]
    }

    // MARK: - HTTP Connection & Request Handling

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        readHttpRequest(connection: connection, buffer: Data())
    }

    private func readHttpRequest(connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                connection.cancel()
                return
            }
            if let error = error {
                _ = error
                connection.cancel()
                return
            }
            var acc = buffer
            if let chunk = data {
                acc.append(chunk)
            }
            let separator = Data("\r\n\r\n".utf8)
            if let range = acc.range(of: separator) {
                let headerData = acc.subdata(in: 0..<range.lowerBound)
                let bodyStart = range.upperBound
                let headerText = String(data: headerData, encoding: .utf8) ?? ""
                let lines = headerText.components(separatedBy: "\r\n")
                guard let requestLine = lines.first else {
                    connection.cancel()
                    return
                }
                let parts = requestLine.split(separator: " ")
                guard parts.count >= 2 else {
                    connection.cancel()
                    return
                }
                let method = String(parts[0]).uppercased()
                let rawTarget = String(parts[1])
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    if let idx = line.firstIndex(of: ":") {
                        let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                        let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                        headers[k] = v
                    }
                }
                let contentLength = Int(headers["content-length"] ?? "0") ?? 0
                let alreadyBody = acc.subdata(in: bodyStart..<acc.count)
                if contentLength > 0 && alreadyBody.count < contentLength && !isComplete {
                    self.readRemainingBody(
                        connection: connection,
                        method: method,
                        rawTarget: rawTarget,
                        headers: headers,
                        body: alreadyBody,
                        expectedLength: contentLength
                    )
                } else {
                    self.routeRequest(
                        connection: connection,
                        method: method,
                        rawTarget: rawTarget,
                        headers: headers,
                        body: alreadyBody
                    )
                }
            } else if isComplete || acc.count > 65536 {
                connection.cancel()
            } else {
                self.readHttpRequest(connection: connection, buffer: acc)
            }
        }
    }

    private func readRemainingBody(
        connection: NWConnection,
        method: String,
        rawTarget: String,
        headers: [String: String],
        body: Data,
        expectedLength: Int
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, _ in
            guard let self = self else {
                connection.cancel()
                return
            }
            var acc = body
            if let chunk = data {
                acc.append(chunk)
            }
            if acc.count >= expectedLength || isComplete {
                self.routeRequest(connection: connection, method: method, rawTarget: rawTarget, headers: headers, body: acc)
            } else {
                self.readRemainingBody(connection: connection, method: method, rawTarget: rawTarget, headers: headers, body: acc, expectedLength: expectedLength)
            }
        }
    }

    private func routeRequest(
        connection: NWConnection,
        method: String,
        rawTarget: String,
        headers: [String: String],
        body: Data
    ) {
        let path = rawTarget.split(separator: "?").first.map(String.init) ?? "/"

        if method == "OPTIONS" {
            sendSimple(connection: connection, status: "204 No Content", contentType: "text/plain", body: Data())
            return
        }

        if path == "/ping" && (method == "GET" || method == "HEAD") {
            sendSimple(connection: connection, status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("pong".utf8), headOnly: method == "HEAD")
            return
        }

        if path == "/sync/state" && (method == "GET" || method == "HEAD") {
            let json = "{\"playing\":\(syncPlaying),\"positionSec\":\(syncPositionSec),\"updatedAt\":\(syncUpdatedAt),\"mediaVersion\":\(mediaVersion),\"subtitleVersion\":\(subtitleVersion),\"subtitleEnabled\":\(subtitleEnabled)}"
            sendSimple(connection: connection, status: "200 OK", contentType: "application/json; charset=utf-8", body: Data(json.utf8), headOnly: method == "HEAD")
            return
        }

        if path == "/sync/action" && method == "POST" {
            if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let type = obj["type"] as? String,
               ["play", "pause", "seek"].contains(type) {
                let pos = (obj["positionSec"] as? NSNumber)?.doubleValue ?? syncPositionSec
                let playing = type == "play" ? true : (type == "pause" ? false : syncPlaying)
                updateSyncState(playing: playing, positionSec: pos)
                let payload = "{\"type\":\"\(type)\",\"positionSec\":\(pos)}"
                DispatchQueue.main.async {
                    self.onSyncAction?(payload)
                }
            }
            sendSimple(connection: connection, status: "200 OK", contentType: "application/json; charset=utf-8", body: Data("{\"ok\":true}".utf8))
            return
        }

        if (path == "/favicon.png" || path == "/favicon.ico") && (method == "GET" || method == "HEAD") {
            if let logoPath = customLogoPath, let data = try? Data(contentsOf: URL(fileURLWithPath: logoPath)), !data.isEmpty {
                let lower = logoPath.lowercased()
                let mime = lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
                    ? "image/jpeg"
                    : (lower.hasSuffix(".webp") ? "image/webp" : "image/png")
                sendSimple(connection: connection, status: "200 OK", contentType: mime, body: data, headOnly: method == "HEAD")
            } else {
                sendSimple(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data(), headOnly: method == "HEAD")
            }
            return
        }

        if (path == "/" || path.hasPrefix("/r/")) && (method == "GET" || method == "HEAD") {
            let isBurnedSub = (upstreamUrl ?? "").range(of: "SubtitleMethod=Encode", options: .caseInsensitive) != nil
            let html = (upstreamUrl?.isEmpty == false)
                ? buildPlayerHtml(title: mediaTitle, hasSub: !isBurnedSub && (subtitleEnabled || subtitleUpstreamUrl != nil))
                : buildNoActiveCastHtml()
            sendSimple(connection: connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8), headOnly: method == "HEAD")
            return
        }

        if path == "/stream" && (method == "GET" || method == "HEAD") {
            proxyStream(connection: connection, method: method, rangeHeader: headers["range"])
            return
        }

        if (path == "/subtitles.vtt" || path == "/subtitle.vtt" || path == "/sub.vtt" || path == "/sub.srt") && (method == "GET" || method == "HEAD") {
            proxySubtitle(connection: connection, asVtt: path != "/sub.srt", headOnly: method == "HEAD")
            return
        }

        sendSimple(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
    }

    private func stripTokenAndBuildAuth(_ rawUrl: String) -> (url: String, token: String?) {
        guard var comp = URLComponents(string: rawUrl) else { return (rawUrl, nil) }
        var token: String?
        if let items = comp.queryItems {
            comp.queryItems = items.filter { item in
                let lower = item.name.lowercased()
                if lower == "api_key" || lower == "apikey" {
                    if token == nil { token = item.value }
                    return false
                }
                return true
            }
            if comp.queryItems?.isEmpty == true { comp.queryItems = nil }
        }
        return (comp.string ?? rawUrl, token)
    }

    private func proxyStream(connection: NWConnection, method: String, rangeHeader: String?) {
        guard let raw = upstreamUrl else {
            sendSimple(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("No active stream".utf8))
            return
        }
        let auth = stripTokenAndBuildAuth(raw)
        guard let url = URL(string: auth.url) else {
            sendSimple(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Invalid stream URL".utf8))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let tok = auth.token, !tok.isEmpty {
            req.setValue("MediaBrowser Token=\"\(tok)\"", forHTTPHeaderField: "Authorization")
        }
        if let r = rangeHeader {
            req.setValue(r, forHTTPHeaderField: "Range")
        }

        let task = URLSession.shared.dataTask(with: req) { data, response, error in
            guard let http = response as? HTTPURLResponse, error == nil else {
                self.sendSimple(connection: connection, status: "502 Bad Gateway", contentType: "text/plain", body: Data("Upstream error".utf8))
                return
            }
            let statusLine = http.statusCode == 206 ? "206 Partial Content" : "\(http.statusCode) OK"
            let mime = http.value(forHTTPHeaderField: "Content-Type") ?? self.contentType
            let payload = method == "HEAD" ? Data() : (data ?? Data())
            var extra: [String: String] = ["Accept-Ranges": "bytes"]
            if let cr = http.value(forHTTPHeaderField: "Content-Range") {
                extra["Content-Range"] = cr
            }
            if let cl = http.value(forHTTPHeaderField: "Content-Length"), method == "HEAD" {
                extra["Content-Length"] = cl
            }
            self.sendSimple(
                connection: connection,
                status: statusLine,
                contentType: mime,
                body: payload,
                headOnly: method == "HEAD",
                extraHeaders: extra
            )
        }
        task.resume()
    }

    private func proxySubtitle(connection: NWConnection, asVtt: Bool, headOnly: Bool) {
        guard let raw = subtitleUpstreamUrl else {
            sendSimple(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("No subtitle".utf8))
            return
        }
        let vttCandidate = raw.replacingOccurrences(of: #"(?i)/Stream\.srt(?=$|\?)"#, with: "/Stream.vtt", options: .regularExpression)
        fetchSubtitleCandidate(vttCandidate, fallbackRaw: vttCandidate != raw ? raw : nil, connection: connection, asVtt: asVtt, headOnly: headOnly)
    }

    private func fetchSubtitleCandidate(_ candidateRaw: String, fallbackRaw: String?, connection: NWConnection, asVtt: Bool, headOnly: Bool) {
        let auth = stripTokenAndBuildAuth(candidateRaw)
        guard let url = URL(string: auth.url) else {
            sendSimple(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Invalid subtitle URL".utf8))
            return
        }
        var req = URLRequest(url: url)
        if let tok = auth.token, !tok.isEmpty {
            req.setValue("MediaBrowser Token=\"\(tok)\"", forHTTPHeaderField: "Authorization")
        }
        URLSession.shared.dataTask(with: req) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (status == 404 || status == 400), let fb = fallbackRaw {
                self.fetchSubtitleCandidate(fb, fallbackRaw: nil, connection: connection, asVtt: asVtt, headOnly: headOnly)
                return
            }
            guard status >= 200, status < 300, let data = data, error == nil else {
                NSLog("[SUB-RELAY] idx=? upstream=%d bytes=0 convertedFromSrt=false preview=\"\"", status)
                self.sendSimple(connection: connection, status: "502 Bad Gateway", contentType: "text/plain", body: Data("Subtitle fetch failed".utf8))
                return
            }
            var text = (String(data: data, encoding: .utf8) ?? "").replacingOccurrences(of: "\u{FEFF}", with: "")
            let convertedFromSrt = asVtt && !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("WEBVTT")
            if convertedFromSrt {
                let converted = text
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: #"(\d{1,2}:\d{2}:\d{2}),(\d{3})"#, with: "$1.$2", options: .regularExpression)
                text = "WEBVTT\n\n\(converted)"
            }
            let outData = Data(text.utf8)
            let preview40 = String(text.replacingOccurrences(of: "\n", with: " ").prefix(40)).replacingOccurrences(of: "\"", with: "'")
            NSLog("[SUB-RELAY] idx=? upstream=%d bytes=%d convertedFromSrt=%@ preview=\"%@\"", status, outData.count, convertedFromSrt ? "true" : "false", preview40)
            let mime = asVtt ? "text/vtt; charset=utf-8" : "application/x-subrip; charset=utf-8"
            self.sendSimple(connection: connection, status: "200 OK", contentType: mime, body: outData, headOnly: headOnly)
        }.resume()
    }

    private func sendSimple(
        connection: NWConnection,
        status: String,
        contentType: String,
        body: Data,
        headOnly: Bool = false,
        extraHeaders: [String: String] = [:]
    ) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        if extraHeaders["Content-Length"] == nil {
            header += "Content-Length: \(body.count)\r\n"
        }
        header += "Access-Control-Allow-Origin: *\r\n"
        header += "Access-Control-Allow-Methods: GET, POST, HEAD, OPTIONS\r\n"
        header += "Access-Control-Allow-Headers: *, Range, Content-Type\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n"
        for (k, v) in extraHeaders {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"

        var packet = Data(header.utf8)
        if !headOnly && !body.isEmpty {
            packet.append(body)
        }
        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Helpers

    private func isVpnOrVirtualInterface(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix("tun") ||
            lower.hasPrefix("ppp") ||
            lower.hasPrefix("wg") ||
            lower.hasPrefix("utun") ||
            lower.contains("tailscale") ||
            lower.hasPrefix("ipsec") ||
            lower.hasPrefix("pdp_ip") ||
            lower.hasPrefix("lo")
    }

    private func isTailscaleIp(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".")
        guard parts.count == 4,
              let first = Int(parts[0]),
              let second = Int(parts[1]) else {
            return false
        }
        return first == 100 && (64...127).contains(second)
    }

    private func getWifiIpv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var en0Candidate: (iface: String, ip: String)?
        var fallbackCandidate: (iface: String, ip: String)?
        var skippedVpn: [String] = []

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            if let sa = current.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                if (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING),
                   (flags & IFF_LOOPBACK) == 0 {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        sa,
                        socklen_t(sa.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    let ip = String(cString: hostname)
                    if !ip.isEmpty && !ip.hasPrefix("169.254.") {
                        if isVpnOrVirtualInterface(name) || isTailscaleIp(ip) {
                            skippedVpn.append("skipped \(name) -> \(ip)")
                        } else if name == "en0" {
                            if en0Candidate == nil { en0Candidate = (name, ip) }
                        } else if name.hasPrefix("en") {
                            if fallbackCandidate == nil { fallbackCandidate = (name, ip) }
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }

        let chosen = en0Candidate ?? fallbackCandidate
        if let chosen = chosen {
            let skippedDesc = skippedVpn.isEmpty ? "no VPN interfaces active" : skippedVpn.joined(separator: ", ")
            NSLog("[CastRelayServer] mDNS/Relay bound to %@ -> %@ (%@)", chosen.iface, chosen.ip, skippedDesc)
            return chosen.ip
        }
        return nil
    }

    private func inferContentType(_ url: String) -> String {
        let lower = url.lowercased()
        if lower.contains(".m3u8") { return "application/vnd.apple.mpegurl" }
        if lower.contains(".mkv") { return "video/x-matroska" }
        if lower.contains(".webm") { return "video/webm" }
        if lower.contains(".mp3") { return "audio/mpeg" }
        if lower.contains(".flac") { return "audio/flac" }
        return "video/mp4"
    }

    private func buildNoActiveCastHtml() -> String {
        return """
        <!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Cracker Receiver</title><style>html,body{margin:0;height:100%;background:#000;color:#9ca3af;font-family:system-ui,sans-serif;display:flex;align-items:center;justify-content:center;text-align:center}h1{color:#fff;margin:0 0 8px;font-size:20px}p{margin:0;font-size:14px}</style>
        </head><body><div><h1>Cracker</h1><p>No active cast</p></div></body></html>
        """
    }

    private func buildPlayerHtml(title: String, hasSub: Bool) -> String {
        let safeTitle = title
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let safeHost = resolvedMdnsName ?? preferredHostname
        let initialSub = hasSub ? "true" : "false"
        return """
        <!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <link rel="icon" href="/favicon.png">
        <title>\(safeTitle) — \(safeHost).local</title>
        <style>*{box-sizing:border-box;margin:0;padding:0}html,body{background:#000;color:#fff;font-family:system-ui,-apple-system,sans-serif;height:100%;overflow:hidden}#wrap{display:flex;flex-direction:column;height:100%}#bar{display:flex;align-items:center;gap:12px;padding:10px 14px;background:#0b0b0b;border-bottom:1px solid #222;font-size:13px}#title{flex:1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-weight:600}button{background:#1f1f1f;color:#fff;border:1px solid #333;border-radius:6px;padding:5px 10px;font-size:12px;cursor:pointer}#stage{position:relative;flex:1;min-height:0;display:flex;background:#000}video{width:100%;height:100%;background:#000;outline:none;min-height:0}#unlock-overlay{position:absolute;inset:0;display:none;align-items:center;justify-content:center;background:rgba(0,0,0,0.78);z-index:20}#unlock-overlay.show{display:flex}#unlock{background:#f59e0b;color:#111;border:3px solid transparent;border-radius:14px;padding:16px 28px;font-size:18px;font-weight:700;cursor:pointer}#unlock:focus,#unlock:hover{outline:none;border-color:#fff;transform:scale(1.03)}</style>
        </head><body><div id="wrap"><div id="bar"><span id="title">\(safeTitle)</span><button id="fs" type="button">Fullscreen</button></div>
        <div id="stage"><video id="v" controls autoplay playsinline preload="metadata" crossorigin="anonymous" src="/stream?v=\(mediaVersion)"></video>
        <div id="subtitle-overlay" style="position: absolute; bottom: 8%; left: 50%; transform: translateX(-50%); max-width: 85%; text-align: center; pointer-events: none; z-index: 9999; font-size: clamp(16px, 2.2vw, 28px); line-height: 1.4; color: #fff; background: rgba(0, 0, 0, 0.72); padding: 4px 12px; border-radius: 6px; display: none; white-space: pre-line;"></div>
        <div id="unlock-overlay" role="dialog" aria-label="Unlock Playback"><button id="unlock" type="button" tabindex="0">Press OK to Start Playback</button></div></div></div>
        <script>(function(){const v=document.getElementById('v'),f=document.getElementById('fs'),uWrap=document.getElementById('unlock-overlay'),uBtn=document.getElementById('unlock'),subOverlay=document.getElementById('subtitle-overlay');v.muted=false;v.playsInline=true;let isApplyingRemoteSync=false,lastSyncAt=0,lastMediaVer=\(mediaVersion),lastSubVer=\(subtitleVersion),subEnabled=\(initialSub),vttCues=[],t=null;function parseVttTime(ts){const p=ts.trim().replace(',','.').split(':');if(p.length===3)return parseFloat(p[0])*3600+parseFloat(p[1])*60+parseFloat(p[2]);if(p.length===2)return parseFloat(p[0])*60+parseFloat(p[1]);return NaN;}function parseVtt(txt){const cues=[],blocks=String(txt||'').replace(/\uFEFF/g,'').replace(/\r\n/g,'\n').split(/\n{2,}/),re=/((?:\d{1,2}:)?\d{2}:\d{2}[.,]\d{3})\s*-->\s*((?:\d{1,2}:)?\d{2}:\d{2}[.,]\d{3})/;for(let i=0;i<blocks.length;i++){const lines=blocks[i].trim().split('\n');let ti=-1,m=null;for(let j=0;j<lines.length;j++){m=lines[j].match(re);if(m){ti=j;break;}}if(ti===-1||!m)continue;const s=parseVttTime(m[1]),e=parseVttTime(m[2]);if(!Number.isFinite(s)||!Number.isFinite(e))continue;const tx=lines.slice(ti+1).join('\n').replace(/\{\\an\d+\}/gi,'').replace(/<\/?[^>]+>/g,'').trim();if(tx)cues.push({start:s,end:e,text:tx});}return cues;}function renderSub(){if(!subOverlay)return;if(!subEnabled){subOverlay.innerText='';subOverlay.style.display='none';return;}const cur=Number.isFinite(v.currentTime)?v.currentTime:0,act=[];if(vttCues.length>0){for(let i=0;i<vttCues.length;i++){if(cur>=vttCues[i].start&&cur<=vttCues[i].end)act.push(vttCues[i].text);}}if(act.length>0){subOverlay.innerText=act.join('\n');subOverlay.style.display='block';}else{subOverlay.innerText='';subOverlay.style.display='none';}}function fetchSub(ver){if(!subEnabled){vttCues=[];renderSub();return;}fetch('/subtitles.vtt?v='+ver,{cache:'no-store'}).then(function(r){return r.text().then(function(b){const c=r.ok?parseVtt(b):[];vttCues=c;console.log('[SUB-UI] fetch status='+r.status+' cues='+c.length+' first='+(c[0]?c[0].start:'none')+'->'+(c[0]?c[0].end:'none'));renderSub();});}).catch(function(){vttCues=[];renderSub();});}v.addEventListener('timeupdate',renderSub);function showUnlock(){uWrap.classList.add('show');try{uBtn.focus();}catch(_){}}function hideUnlock(){uWrap.classList.remove('show');}function safePlay(){v.muted=false;const p=v.play();if(p&&typeof p.then==='function'){p.then(function(){hideUnlock();}).catch(function(err){if(err&&err.name==='NotAllowedError')showUnlock();});}}uBtn.addEventListener('click',function(){hideUnlock();v.muted=false;const p=v.play();if(p&&typeof p.then==='function'){p.then(function(){poll();}).catch(function(){});}else{poll();}});safePlay();fetchSub(lastSubVer);function apply(fn){isApplyingRemoteSync=true;clearTimeout(t);try{fn();}finally{t=setTimeout(function(){isApplyingRemoteSync=false;},350);}}function post(type){if(isApplyingRemoteSync)return;fetch('/sync/action',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({type:type,positionSec:Number.isFinite(v.currentTime)?v.currentTime:0})}).catch(function(){});}function setSub(en,ver){subEnabled=!!en;fetchSub(ver);}function poll(){fetch('/sync/state',{cache:'no-store'}).then(function(r){return r.ok?r.json():null;}).then(function(st){if(!st)return;if(typeof st.subtitleVersion==='number'&&st.subtitleVersion!==lastSubVer){lastSubVer=st.subtitleVersion;setSub(!!st.subtitleEnabled,st.subtitleVersion);}if(typeof st.mediaVersion==='number'&&st.mediaVersion!==lastMediaVer){lastMediaVer=st.mediaVersion;const pos=(typeof st.positionSec==='number'&&st.positionSec>0)?st.positionSec:(v.currentTime||0);const wp=!v.paused&&!v.ended;apply(function(){v.src='/stream?v='+st.mediaVersion;v.addEventListener('loadedmetadata',function m(){v.removeEventListener('loadedmetadata',m);if(pos>0)v.currentTime=pos;if(wp)safePlay();});v.load();});}if(!st.updatedAt||st.updatedAt<=lastSyncAt)return;lastSyncAt=st.updatedAt;apply(function(){const cur=!v.paused&&!v.ended;if(typeof st.playing==='boolean'&&st.playing!==cur){if(st.playing)safePlay();else v.pause();}if(typeof st.positionSec==='number'&&Number.isFinite(st.positionSec)&&Math.abs((v.currentTime||0)-st.positionSec)>1.5){v.currentTime=Math.max(0,st.positionSec);}});}).catch(function(){});}f.addEventListener('click',function(){if(!document.fullscreenElement){(document.documentElement.requestFullscreen||v.requestFullscreen||function(){}).call(v);}else{document.exitFullscreen();}});['play','pause','seeked'].forEach(function(e){v.addEventListener(e,function(){post(e==='seeked'?'seek':e);});});setInterval(poll,1000);})();</script>
        </body></html>
        """
    }
}
