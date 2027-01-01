import Foundation

struct XMLTVChannel {
    let id: String
    var aliases: [String] = []
    var logo: String?
}

struct XMLTVStatistics: Sendable {
    var channels = 0
    var programmes = 0
    var matches = 0
    var builders = 0
    var retained = 0
    var invalid = 0
    var outside = 0
    var lateDeclarations = false
    var expanded = 0
}

/// 与 SAX 委托和 SQLite 写连接在同一个隔离域同步调用。回调只交付一项。
protocol XMLTVConsumer: AnyObject {
    func declare(_ channel: XMLTVChannel) throws
    func beginProgrammes() throws
    func identify(_ id: String) throws -> Int64?
    func boundary(channel: Int64, start: Int64) throws
    func append(channel: Int64, slot: ProgrammeSlot) throws
}

final class XMLTVReader: NSObject, XMLParserDelegate {
    private struct TextChoice {
        var rank = Int.max
        var text: String?
        mutating func offer(_ text: String, rank: Int) {
            if !text.isEmpty, rank < self.rank { self.text = text; self.rank = rank }
        }
    }

    private struct Builder {
        let channel: Int64
        let start: Int64
        let stop: Int64?
        var title = TextChoice()
        var subtitle = TextChoice()
        var brief = TextChoice()
        var icon: String?
        var part: Int?
    }

    private let consumer: any XMLTVConsumer
    private let window: GuideWindow
    private let language: String
    private let replay: Bool
    private var depth = 0
    private var rootClosed = false
    private var channel: XMLTVChannel?
    private var builder: Builder?
    private var field: String?
    private var text = ""
    private var rank = 0
    private var failure: Error?
    private var stats = XMLTVStatistics()

    init(window: GuideWindow, consumer: any XMLTVConsumer, language: String = Locale.preferredLanguages.first ?? "",
         replay: Bool = false) {
        self.window = window
        self.consumer = consumer
        self.language = language.lowercased()
        self.replay = replay
    }

    func read(_ file: URL, deadline: ContinuousClock.Instant = .now.advanced(by: .seconds(300))) throws -> XMLTVStatistics {
        guard let source = InputStream(url: file) else { throw GuideIssue.unavailable }
        let input = GzipInputStream(source: source, xml: true, deadline: deadline)
        defer { input.close() }
        let parser = XMLParser(stream: input)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        let success = parser.parse()
        try Task.checkCancellation()
        if let failure { throw failure }
        if let error = input.streamError { throw error }
        guard success, parser.parserError == nil, rootClosed, depth == 0 else { throw GuideIssue.malformedXML }
        try input.verifyEnd()
        if stats.programmes == 0 { try consumer.beginProgrammes() }
        stats.expanded = input.expanded
        return stats
    }

    private func abort(_ parser: XMLParser, _ error: Error = GuideIssue.malformedXML) {
        if failure == nil { failure = error }
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { abort(parser) }
    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String,
                publicID: String?, systemID: String?) { abort(parser) }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { nil }

    private func validID(_ id: String?) -> String? {
        guard let id, !id.isEmpty, id.utf8.count <= 512 else { return nil }
        return id
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes fields: [String: String]) {
        depth += 1
        guard depth <= 32, fields.count <= 32 else { abort(parser, GuideIssue.limit); return }
        guard !Task.isCancelled else { abort(parser, CancellationError()); return }
        if depth == 1 {
            if elementName != "tv" || rootClosed { abort(parser) }
            return
        }
        do {
            if depth == 2 {
                if elementName == "channel", !replay, let id = validID(fields["id"]) {
                    stats.channels += 1
                    if stats.programmes > 0 { stats.lateDeclarations = true }
                    channel = XMLTVChannel(id: id)
                } else if elementName == "programme" {
                    if stats.programmes == 0 { try consumer.beginProgrammes() }
                    stats.programmes += 1
                    if !stats.lateDeclarations { try start(fields) }
                }
            } else if depth == 3, channel != nil || builder != nil {
                if elementName == "icon", let src = fields["src"], src.utf8.count <= 4096,
                   let icon = PlaylistGuideCandidate.normalized(src) {
                    if builder?.icon == nil { builder?.icon = icon.absoluteString }
                    if channel?.logo == nil { channel?.logo = icon.absoluteString }
                } else if (channel != nil && elementName == "display-name") ||
                            (builder != nil && ["title", "sub-title", "desc"].contains(elementName)) {
                    field = elementName
                    text = ""
                    let lang = fields["lang"]?.lowercased() ?? ""
                    rank = lang.isEmpty ? 1 : (language == lang || language.hasPrefix(lang + "-") ? 0 : 2)
                }
            }
        } catch { abort(parser, error) }
    }

    private func start(_ fields: [String: String]) throws {
        // 先判断频道，未命中时不解析时间、不创建 builder，不拼接后续回调。
        guard let id = validID(fields["channel"]), let c = try consumer.identify(id) else { return }
        stats.matches += 1
        guard let raw = fields["start"], let start = XMLTVDateParser.parse(raw) else {
            stats.invalid += 1
            return
        }
        let stop = fields["stop"].flatMap(XMLTVDateParser.parse)
        if fields["stop"] != nil && (stop == nil || stop! <= start) {
            stats.invalid += 1
            return
        }
        if start >= window.upper {
            try consumer.boundary(channel: c, start: start)
            stats.outside += 1
            return
        }
        guard (stop ?? (start + ProgrammeIntervals.inferenceLimit)) > window.lower else {
            stats.outside += 1
            return
        }
        stats.builders += 1
        builder = Builder(channel: c, start: start, stop: stop)
        if let part = fields["clumpidx"]?.split(separator: "/").first.flatMap({ Int($0) }), part >= 0 {
            builder?.part = part
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let field else { return }
        let limit = field == "desc" ? 2048 : 512
        if text.utf8.count >= limit { return }
        if text.utf8.count + string.utf8.count <= limit { text += string; return }
        for char in string {
            guard text.utf8.count + char.utf8.count <= limit else { break }
            text.append(char)
        }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if field != nil { self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self)) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        defer { depth -= 1 }
        if depth == 1 { rootClosed = elementName == "tv" }
        if depth == 3, let field, elementName == field {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch field {
            case "display-name":
                if !value.isEmpty, let count = channel?.aliases.count, count < 64 { channel?.aliases.append(value) }
            case "title": builder?.title.offer(value, rank: rank)
            case "sub-title": builder?.subtitle.offer(value, rank: rank)
            case "desc": builder?.brief.offer(value, rank: rank)
            default: break
            }
            self.field = nil
        }
        guard depth == 2 else { return }
        do {
            if let channel {
                try consumer.declare(channel)
                self.channel = nil
            }
            if let b = builder {
                builder = nil
                guard let title = b.title.text else { stats.invalid += 1; return }
                try consumer.append(channel: b.channel, slot: ProgrammeSlot(
                    start: b.start, stop: b.stop, title: title, subtitle: b.subtitle.text, brief: b.brief.text,
                    icon: b.icon, languageRank: b.title.rank, part: b.part
                ))
                stats.retained += 1
            }
        } catch { abort(parser, error) }
    }
}
