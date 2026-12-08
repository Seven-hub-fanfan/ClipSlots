import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import ClipSlotsKit

@MainActor final class CanvasToolSession: ObservableObject {
    let canvas: CanvasStore
    let store: SlotStoreObservable
    let project: String
    let nodeID: String
    let createdAt: Date
    @Published var attachments: [SlotContent.SlotAttachment]
    @Published var busy = false
    @Published var message = ""
    @Published var player = AVPlayer()
    @Published var waveform: [Float] = []
    @Published var previewTime: Double = 0
    @Published private(set) var cloudRecovery: CanvasCloudRunRecord?
    private var cloudUnpersistedResult: CanvasCloudClient.Result?
    var hasCloudResult: Bool { cloudRecovery?.result != nil || cloudUnpersistedResult != nil }
    private let cloudClient: CanvasCloudClient
    private let cloudRuns: CanvasCloudRunStore
    private var operation: Task<Void, Never>?
    private var operationID: UUID?
    private var previewComposition: CanvasToolMedia.Composition?
    private var audioLease: CanvasMediaFileLease?
    private var previewConfiguration: CanvasToolConfiguration?
    private var sourceDurations: [String: Double] = [:]
    private let speech = CanvasSpeechExporter()
    weak var window: NSWindow?
    init(canvas: CanvasStore, store: SlotStoreObservable, node: CanvasNode,
         attachments: [SlotContent.SlotAttachment],
         cloudClient: CanvasCloudClient = .init(),
         cloudRuns: CanvasCloudRunStore = .init(root: ClipSlotsPaths.dataRoot)) {
        self.canvas = canvas; self.store = store; project = canvas.activeProjectId
        nodeID = node.id; createdAt = node.createdAt; self.attachments = attachments
        self.cloudClient = cloudClient; self.cloudRuns = cloudRuns
        Task { @MainActor [weak self] in
            guard let self, self.node?.kind == .audio else { return }
            do {
                let project = self.project, nodeID = self.nodeID, createdAt = self.createdAt
                let record = try await self.cloudRecordWork { runs in
                    try runs.latest(project: project, node: nodeID, createdAt: createdAt)
                }
                if self.cloudRecovery == nil { self.cloudRecovery = record }
            } catch { if self.message.isEmpty { self.message = error.localizedDescription } }
        }
    }
    var node: CanvasNode? {
        guard canvas.activeProjectId == project, let node = canvas.node(id: nodeID),
              node.createdAt == createdAt else { return nil }
        return node
    }
    var configuration: CanvasToolConfiguration { node?.tools ?? .init() }
    var mediaDuration: Double {
        if node?.kind == .timeline { return configuration.timeline.duration }
        guard node?.kind == .audio, let id = configuration.resourceAttachmentID else { return 0 }
        return sourceDurations[id] ?? 0
    }
    var urls: [String: URL] {
        Dictionary(uniqueKeysWithValues: attachments.compactMap { attachment in
            guard let path = [attachment.storagePath, attachment.path, attachment.originalPath]
                .compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
            return (attachment.id.uuidString, URL(fileURLWithPath: path))
        })
    }
    var resources: [String: (url: URL, name: String)] {
        Dictionary(uniqueKeysWithValues: attachments.compactMap {
            guard let url = urls[$0.id.uuidString] else { return nil }
            return ($0.id.uuidString, (url, $0.name))
        })
    }
    @discardableResult
    func save(_ config: CanvasToolConfiguration, detail: String) -> Bool {
        guard let node, node.kind.isEditableTool, !busy, canvas.prepareToolMutation() else { return false }
        if configuration == config { return true }
        if let error = config.validationError(for: node.kind) { message = error; return false }
        if node.kind == .timeline, config.timeline.clips.contains(where: {
            if let bound = sourceDurations[$0.attachmentID] { return $0.sourceEnd > bound + 0.001 }
            return false
        }) { message = "裁剪范围超过素材时长"; return false }
        canvas.editTool(id: nodeID, configuration: config, detail: detail)
        return configuration == config
    }
    /// Direct providers receive the same ordered text dependency as configured APIs.
    private func effectivePrompt(for edge: CanvasEdge) -> String? {
        guard edge.purpose == .generationInput,
              let source = canvas.node(id: edge.fromNodeId),
              source.kind == .text || source.kind == .slot || edge.role == .prompt,
              let text = store.canvasSlotText(groupId: source.groupId, slot: source.slot),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
    func effectivePrompt(from nodeID: String) -> String? {
        canvas.incomingEdges(of: self.nodeID).first { $0.fromNodeId == nodeID }.flatMap(effectivePrompt(for:))
    }
    func effectivePrompt(_ own: String) -> String {
        let upstream = canvas.incomingEdges(of: nodeID).compactMap(effectivePrompt(for:))
        return CanvasEdgeInputs.mergedPrompt(own: own, upstream: upstream)
    }
    func preparedCloud(_ configuration: CanvasCloudConfiguration) -> CanvasCloudConfiguration {
        var result = configuration
        result.prompt = effectivePrompt(result.prompt)
        return result
    }
    func generateLocalSpeech() {
        guard node?.kind == .audio else { return }
        let expected = configuration
        var audio = expected.audio
        audio.text = effectivePrompt(audio.text)
        guard !audio.text.isEmpty else { return }
        run {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("speech-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try await self.speech.export(audio, to: url)
            try await self.receiveExport(url, type: "wav", expected: expected)
        }
    }
    func cancel() {
        operation?.cancel(); speech.cancel(); player.pause()
    }
    func run(_ body: @escaping () async throws -> Void) {
        guard !busy, node?.kind.isEditableTool == true, !canvas.connectionPolicy.readOnly else { return }
        busy = true; message = ""
        let token = UUID(); operationID = token
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.operationID == token { self.busy = false; self.operation = nil; self.operationID = nil }
            }
            do { try await body() }
            catch is CancellationError { self.message = "操作已取消" }
            catch { self.message = error.localizedDescription }
        }
    }
    func chooseImport() {
        guard let node, node.kind.isEditableTool, let window else { return }
        if node.kind == .audio && !canvas.incomingEdges(of: node.id).isEmpty {
            message = "请先断开生成输入，再替换为上传音频"; return
        }
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = node.kind == .timeline
        panel.canChooseDirectories = false
        switch node.kind {
        case .audio: panel.allowedContentTypes = [.audio]; panel.message = "导入音乐、配音或音效"
        case .timeline: panel.allowedContentTypes = [.movie, .audio]; panel.message = "添加视频片段或音频轨道"
        default: return
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            self.run { for url in panel.urls { try await self.ingest(url) } }
        }
    }
    private func persistCloud(_ expected:CanvasToolConfiguration,task:CanvasCloudTask) throws -> CanvasToolConfiguration {
        guard node?.tools==expected,canvas.prepareToolMutation() else { throw CanvasToolError.invalid("节点已变更，云端任务未写回此节点") }
        var next=expected;next.cloudGeneration?.task=task
        canvas.editTool(id:nodeID,configuration:next,detail:"保存云端任务状态")
        guard configuration==next else { throw CanvasToolError.invalid("云端任务状态保存失败") };return next
    }
    private func cloudRecordWork<T>(_ body: @escaping (CanvasCloudRunStore) throws -> T) async throws -> T {
        let runs = cloudRuns
        // Receipt completion must survive cancellation of local waiting.
        return try await Task.detached { try body(runs) }.value
    }
    func generateCloud(resume:Bool=false) {
        guard node?.kind == .audio else { return }
        guard var config=configuration.cloudGeneration else { return }
        guard config.isAvailable else { message = "此云生成类型已停用"; return }
        if !resume { config = preparedCloud(config) }
        if !resume, let error=config.validationError { message=error;return }
        if !resume && config.task != nil { message="已有任务，请先查询或明确新建任务";return }
        let captured = config
        run {
            await ModelWorkspaceStore.shared.load()
            let profile = try ModelWorkspaceStore.shared.cloudProfile(captured, service: resume ? captured.task?.service : nil)
            guard let key = try await ModelCredentialVault.read(profile: profile) else { throw ModelWorkspaceError.credential }
            try await self.trackCloudUsage(profile: profile) { try await self.performCloud(key: key, resume: resume) }
        }
    }
    private func trackCloudUsage(profile: ModelProfile, work: () async throws -> Void) async throws {
        let started = Date()
        do {
            try await work()
            await recordCloudUsage(profile: profile, started: started, outcome: .succeeded)
        } catch {
            let state = cloudRecovery?.task.state
            await recordCloudUsage(profile: profile, started: started,
                outcome: state == .pending || state == .unknown || state == .submitting ? .unknown : .failed)
            throw error
        }
    }
    private func recordCloudUsage(profile: ModelProfile, started: Date, outcome: ModelUsageRecord.Outcome) async {
        // The durable receipt identifies a paid submission across every resume.
        guard let receipt = cloudRecovery else { return }
        await ModelUsageLedger.shared.recordSafely(.init(id: "cloud:" + receipt.id.uuidString,
            profile: profile, startedAt: started, outcome: outcome, mediaOutputs: outcome == .succeeded ? 1 : nil))
    }
    func performCloud(key: String, resume: Bool) async throws {
        guard node?.kind == .audio else { throw CanvasCloudError.invalid("此节点不支持云生成") }
        guard var config = configuration.cloudGeneration else { throw CanvasCloudError.invalid("没有云生成配置") }
        guard config.isAvailable else { throw CanvasCloudError.invalid("此云生成类型已停用") }
        if !resume { config = preparedCloud(config) }
        var expected = configuration
        var receipt: CanvasCloudRunRecord?
        var networkStarted = false
        let project = project, nodeID = nodeID, createdAt = createdAt
        do {
            try Task.checkCancellation()
            if resume {
                guard let task = config.task else { throw CanvasCloudError.invalid("没有可恢复的云端任务") }
                if let id = task.receiptID {
                    receipt = try await cloudRecordWork { try $0.record(project: project, node: nodeID, createdAt: createdAt, id: id) }
                    guard receipt?.task.id == task.id, receipt?.task.provider == task.provider,
                          receipt?.task.mode == task.mode, receipt?.task.model == task.model,
                          receipt?.task.service == task.service,
                          receipt?.task.rigCheck == task.rigCheck,
                          receipt?.task.submissionStarted == task.submissionStarted else { throw CanvasCloudError.invalid("节点任务与保存的回执不一致") }
                } else {
                    receipt = try await cloudRecordWork {
                        try $0.adopt(project: project, node: nodeID, createdAt: createdAt, configuration: config, task: task)
                    }
                }
            } else {
                if let error = config.validationError { throw CanvasCloudError.invalid(error) }
                guard config.task == nil else { throw CanvasCloudError.invalid("已有任务，请先取回结果") }
                try Task.checkCancellation()
                guard node?.tools == expected else { throw CanvasToolError.invalid("节点已变更，未提交云生成") }
                receipt = try await cloudRecordWork {
                    try $0.begin(project: project, node: nodeID, createdAt: createdAt, configuration: config)
                }
                cloudRecovery = receipt
                guard let reservation = receipt else { throw CanvasCloudError.remote }
                expected = try persistCloud(expected, task: reservation.task)
            }
            if !resume {
                guard let reservation = receipt else { throw CanvasCloudError.remote }
                try Task.checkCancellation()
                networkStarted = true
                let result = try await cloudClient.audio(config, key: key)
                cloudUnpersistedResult = result
                var received = reservation; received.task.id = result.metadata.taskID; received.task.state = .complete
                receipt = received; cloudRecovery = received
                receipt = try await cloudRecordWork { try $0.cache(reservation, result: result) }
                cloudUnpersistedResult = nil
            }
            guard let accepted = receipt else { throw CanvasCloudError.remote }
            cloudRecovery = accepted
            // Durable receipt precedes this fallible graph projection.
            expected = try persistCloud(expected, task: accepted.task)
            if let result = try await cloudRecordWork({ try $0.cachedResult(accepted) }) {
                try Task.checkCancellation()
                try await acceptCloud(result, expected: expected)
                cloudRecovery = try await cloudRecordWork { try $0.markProjected(accepted) }
                return
            }
            throw CanvasCloudError.unknownSubmission
        } catch {
            if let current = receipt {
                let rejected: Bool
                switch error {
                case CanvasCloudError.unauthorized, CanvasCloudError.balance, CanvasCloudError.rejected,
                     CanvasCloudError.notSubmitted: rejected = true
                default: rejected = !networkStarted && !resume
                }
                let saved = try await cloudRecordWork { try $0.finishWaiting(current, rejected: rejected) }
                cloudRecovery = saved.task.id == nil && (current.task.id != nil || cloudUnpersistedResult != nil) ? current : saved
                if node?.tools == expected { _ = try? persistCloud(expected, task: saved.task) }
                if saved.task.state == .unknown { throw CanvasCloudError.unknownSubmission }
                if error is CancellationError, saved.task.id != nil || saved.result != nil { throw CanvasCloudError.cancelled }
            }
            throw error
        }
    }
    func recoverCachedCloud() {
        guard hasCloudResult else { return }
        run { try await self.performRecoveredCloud(key: "") }
    }
    func recoverCloudTask() {
        recoverCachedCloud()
    }
    /// Audio recovery imports cached bytes only and never repeats a submission.
    func performRecoveredCloud(key: String) async throws {
        guard node?.kind == .audio else { throw CanvasCloudError.invalid("此节点不支持云生成") }
        guard let observed = cloudRecovery else { throw CanvasCloudError.invalid("没有可恢复的云端回执") }
        guard observed.configuration.isAvailable else { throw CanvasCloudError.invalid("此云生成类型已停用") }
        let expected = configuration
        var record = try await cloudRecordWork {
            try $0.record(project: observed.projectID, node: observed.nodeID, createdAt: observed.nodeCreatedAt, id: observed.id)
        }
        if let result = cloudUnpersistedResult {
            record = try await cloudRecordWork { try $0.cache(record, result: result) }
            cloudUnpersistedResult = nil
        } else if record.task.id == nil, observed.task.id != nil {
            record = try await cloudRecordWork { try $0.accept(record, task: observed.task) }
        }
        cloudRecovery = record
        if let result = try await cloudRecordWork({ try $0.cachedResult(record) }) {
            try Task.checkCancellation()
            try await acceptCloud(result, expected: expected)
            cloudRecovery = try await cloudRecordWork { try $0.markProjected(record) }
            return
        }
        throw CanvasCloudError.unknownSubmission
    }
    func generateConfiguredAudio(prompt: String) {
        let models = ModelWorkspaceStore.shared
        guard let source = node, source.kind == .audio, let profile = models.canvasProfile(for: source) else {
            message = "请在模型配置中心设置音频 API"; return
        }
        let expected = configuration
        run {
            guard await self.store.flushCanvasTextDocumentsAsync() else {
                throw ModelWorkspaceError.invalid("上游文本尚未保存，输入已保留。")
            }
            let id: String
            if let old = source.modelEvaluationCellID, let cell = models.evaluationCell(old),
               (cell.state != .succeeded || source.taskId != "api-" + old),
               cell.state != .failed && cell.state != .cancelled {
                id = old
            } else {
                let ids = Set(self.canvas.incomingEdges(of: source.id).map(\.fromNodeId) + [source.id])
                let question = try ModelCanvasInput.question(node: source,
                    facts: CanvasWorkflowCapture.facts(nodes: self.canvas.nodes.filter { ids.contains($0.id) }, store: self.store),
                    edges: self.canvas.edges, promptOverride: prompt)
                guard let created = await models.beginCanvas(question: question, profile: profile) else {
                    throw ModelWorkspaceError.invalid(models.message ?? "任务未保存")
                }
                id = created
                self.canvas.updateNode(id: self.nodeID) { $0.modelEvaluationCellID = id }
                self.canvas.flushSave()
            }
            await models.resumeCanvas(id)
            while self.node != nil {
                try Task.checkCancellation()
                guard let cell = models.evaluationCell(id) else { throw ModelWorkspaceError.unreadable }
                if cell.state == .succeeded {
                    guard self.configuration == expected else { throw CanvasToolError.invalid("节点已修改，结果保留在模型结果集中") }
                    let url: URL
                    if let path = cell.localMediaPaths.first { url = URL(fileURLWithPath: path) }
                    else {
                        guard let raw = cell.mediaURLs.first, let remote = URL(string: raw) else { throw ModelWorkspaceError.response }
                        let (file, response) = try await URLSession.shared.download(from: remote)
                        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw ModelWorkspaceError.response }
                        let root = ClipSlotsPaths.dataRoot.appendingPathComponent("models/media")
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        url = root.appendingPathComponent("api-\(id)." + (remote.pathExtension.isEmpty ? "mp3" : remote.pathExtension))
                        if !FileManager.default.fileExists(atPath: url.path) { try FileManager.default.moveItem(at: file, to: url) }
                    }
                    try await self.ingest(url, generated: true)
                    self.canvas.updateNode(id: self.nodeID) {
                        $0.taskId = "api-" + id
                        if let output = $0.tools?.resourceAttachmentID, !$0.outputAttachmentIds.contains(output) { $0.outputAttachmentIds.append(output) }
                    }
                    self.canvas.flushSave()
                    self.message = "音频生成完成"; return
                }
                if [.unknown, .failed, .cancelled].contains(cell.state) || !cell.detail.isEmpty {
                    throw ModelWorkspaceError.invalid(cell.detail.isEmpty ? cell.state.title : cell.detail)
                }
                self.message = cell.state.title
                try await Task.sleep(for: .milliseconds(300))
            }
        }
    }
    func acceptCloud(_ result:CanvasCloudClient.Result,expected:CanvasToolConfiguration) async throws {
        guard node?.kind == .audio, result.metadata.provider.isAvailable else {
            throw CanvasCloudError.invalid("此云生成类型已停用")
        }
        guard node?.tools==expected else { throw CanvasToolError.invalid("节点已变更，云端结果未覆盖新配置") }
        if result.metadata.receiptID != nil, let current = node, let id = current.tools?.resourceAttachmentID,
           current.tools?.cloudResources?[id] == result.metadata,
           let attachment = store.canvasSlotAttachments(groupId: current.groupId, slot: current.slot)
                .first(where: { $0.id.uuidString == id }),
           let path = attachment.storagePath {
            let matches = try await CanvasToolMedia.worker {
                let url = URL(fileURLWithPath: path)
                guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == result.data.count else { return false }
                return try Data(contentsOf: url) == result.data
            }
            guard node?.tools == expected else { throw CanvasToolError.invalid("节点已变更，云端结果未覆盖新配置") }
            if matches { message = "结果已导入，可从节点素材中查看"; return }
        }
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("云生成-\(UUID().uuidString).\(result.fileExtension)")
        defer { try? FileManager.default.removeItem(at:url) }
        try result.data.write(to:url,options:.atomic)
        try await ingest(url,cloudMetadata:result.metadata,generated:true)
        message="云端结果已导入，可继续引用与导出"
    }
    func ingest(_ url: URL, cloudMetadata:CanvasCloudResourceMetadata?=nil, generated:Bool=false,
                canvasVideoName: String? = nil) async throws {
        guard let original = node, original.kind.isEditableTool else { throw CanvasToolError.cancelled }
        if canvasVideoName != nil && original.kind != .timeline { throw CanvasToolError.cancelled }
        let beforeConfig = configuration, access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard size.isRegularFile == true, let count = size.fileSize, count > 0, count <= 512 * 1024 * 1024 else {
            throw CanvasToolError.invalid("素材为空或超过 512 MB")
        }
        let name = canvasVideoName ?? url.lastPathComponent
        let playbackURL = canvasVideoName.map { CanvasVideoAsset.shared.url(for: url, fileName: $0) } ?? url
        var duration: Double = 0, isVideo = false, sourceFrameRate: Double?
        if original.kind == .audio || original.kind == .timeline {
            let facts = try await CanvasToolMedia.inspect(playbackURL); duration = facts.duration; isVideo = facts.video
            if canvasVideoName != nil && !isVideo { throw CanvasToolError.invalid("素材没有视频轨道") }
            if original.kind == .audio && isVideo { throw CanvasToolError.invalid("音频节点请导入音频文件") }
            if isVideo, let track = try await AVURLAsset(url: playbackURL).loadTracks(withMediaType: .video).first {
                let fps = Double(try await track.load(.nominalFrameRate))
                if fps.isFinite && fps > 0 { sourceFrameRate = fps }
            }
        }
        await store.prepareCanvasToolWrite()
        try Task.checkCancellation()
        guard let current = node, current.tools == beforeConfig, canvas.prepareToolMutation() else {
            throw CanvasToolError.invalid("节点已变更，请重试")
        }
        attachments = store.canvasSlotAttachments(groupId: current.groupId, slot: current.slot)
        let before = attachments
        let attachment = SlotContent.SlotAttachment(name: name, type: .file, storagePath: url.path)
        guard let persisted = store.appendCanvasGeneratedAttachment(attachment, groupId: current.groupId, slot: current.slot) else {
            throw CanvasToolError.invalid("素材保存失败")
        }
        if duration > 0 { sourceDurations[persisted.id.uuidString] = duration }
        // The storage revision may synchronously refresh the mounted editor's
        // attachments. Build from the pre-import snapshot so it is added once.
        attachments = before + [persisted]
        var config = beforeConfig
        if let cloudMetadata {
            if config.cloudResources==nil { config.cloudResources=[:] }
            config.cloudResources?[persisted.id.uuidString]=cloudMetadata
            if let task = config.cloudGeneration?.task, task.provider == cloudMetadata.provider,
               task.id == cloudMetadata.taskID { config.cloudGeneration?.task?.state = .complete }
        }
        switch original.kind {
        case .audio:
            config.resourceAttachmentID = persisted.id.uuidString
            config.audioSource = !generated
        case .timeline:
            config.timeline.clips.append(.init(attachmentID: persisted.id.uuidString, name: name, duration: duration,
                isAudio: !isVideo, timelineStart: isVideo ? config.timeline.clips.filter { !$0.isAudio }.map(\.end).max() ?? 0 : previewTime))
            config.timeline.clips[config.timeline.clips.count - 1].sourceFrameRate = sourceFrameRate
            config.timeline.reflowVideo()
        default: break
        }
        if let error=config.validationError(for:original.kind) {
            store.writeCanvasSlotAttachments(groupId:current.groupId,slot:current.slot,attachments:before)
            attachments=before;throw CanvasToolError.invalid(error)
        }
        canvas.recordToolImport(id: nodeID, configuration: config, edit: .init(groupId: current.groupId,
            slot: current.slot, before: before, after: attachments, stashToken: UUID().uuidString))
        // The canvas card only needs the committed clips. The editor builds
        // its player when opened, rather than rebuilding it on every pick.
        if canvasVideoName == nil { try await refreshPreview() }
        message = "已导入 \(name)"
    }
    func refreshPreview() async throws {
        guard let node, node.kind.isEditableTool else { return }
        let config = configuration, urls = urls, resources = resources
        if let previous = previewConfiguration {
            switch node.kind {
            case .audio where previous.resourceAttachmentID == config.resourceAttachmentID && player.currentItem != nil: return
            case .timeline where previous.timeline == config.timeline && player.currentItem != nil: return
            default: break
            }
        }
        switch node.kind {
        case .audio:
            guard let id = config.resourceAttachmentID, let url = urls[id] else { player.replaceCurrentItem(with: nil); waveform = []; return }
            let lease = try CanvasMediaFileLease(source:url,name:resources[id]?.name ?? "")
            player.replaceCurrentItem(with: AVPlayerItem(url: lease.url)); audioLease = lease
            let result = try await CanvasToolMedia.worker { try CanvasToolAudioPlayback.readAudio(url) }
            try Task.checkCancellation()
            guard self.node?.tools == config else { return }
            sourceDurations[id] = result.duration
            waveform = result.waveform
        case .timeline:
            guard !config.timeline.clips.isEmpty else { player.replaceCurrentItem(with: nil); return }
            for clip in config.timeline.clips where sourceDurations[clip.attachmentID] == nil {
                guard let resource = resources[clip.attachmentID] else { throw CanvasToolError.missingMedia }
                let lease = try CanvasMediaFileLease(source: resource.url, name: resource.name)
                let facts = try await CanvasToolMedia.inspect(lease.url)
                try Task.checkCancellation()
                guard self.node?.tools == config else { return }
                sourceDurations[clip.attachmentID] = facts.duration
            }
            let composition = try await CanvasToolMedia.composition(config.timeline, urls: urls)
            guard self.node?.tools == config else { return }
            let item = AVPlayerItem(asset: composition.asset); item.videoComposition = composition.video; item.audioMix = composition.audio
            previewComposition = composition
            player.replaceCurrentItem(with: item)
        default: break
        }
        previewConfiguration = config
    }
    func renderExport(_ type: String, to url: URL, original: Bool = false) async throws {
        guard let node, node.kind.isEditableTool else { throw CanvasToolError.cancelled }
        let config = configuration, urls = urls
        if let error = config.validationError(for: node.kind) { throw CanvasToolError.invalid(error) }
        try Task.checkCancellation()
        switch node.kind {
        case .audio:
            if original {
                guard let id = config.resourceAttachmentID, let source = urls[id] else { throw CanvasToolError.missingMedia }
                try await CanvasToolMedia.worker { try FileManager.default.copyItem(at: source, to: url) }
            } else { _ = try await speech.export(config.audio, to: url) }
        case .timeline:
            let composition = try await CanvasToolMedia.composition(config.timeline, urls: urls)
            try await CanvasToolMedia.export(composition, to: url)
        default: throw CanvasToolError.invalid("此工具不支持该导出")
        }
        try Task.checkCancellation()
        guard self.node?.tools == config else { throw CanvasToolError.invalid("节点已变更，导出未写回画布") }
    }
    @discardableResult
    func receiveExport(_ url: URL, type: String, expected: CanvasToolConfiguration) async throws -> CanvasNode? {
        guard node?.kind.isEditableTool == true else { throw CanvasToolError.cancelled }
        await store.prepareCanvasToolWrite()
        try Task.checkCancellation()
        guard let source = node, source.tools == expected, canvas.prepareToolMutation() else {
            throw CanvasToolError.invalid("节点已变更，导出未写回画布")
        }
        // Speech is the audio node's selected source. Other exports become
        // independent media nodes without occupying a user's numbered slot.
        let downstream = source.kind != .audio
        let group = downstream ? canvas.privateGroupId : source.groupId
        if downstream, !store.ensureCanvasPrivateGroup(id: group, name: canvas.activeProject.privateGroupName) {
            throw CanvasToolError.invalid("存储繁忙，未能创建输出节点")
        }
        let slot: Int
        if downstream {
            guard let allocated = store.allocateCanvasPrivateSlot(groupId: group, occupied: canvas.occupiedSlots(inGroup: group)) else {
                throw CanvasToolError.invalid("项目暂存区已满，请先归档部分节点")
            }
            slot = allocated
        } else { slot = source.slot }
        let before = store.canvasSlotAttachments(groupId: group, slot: slot)
        let attachment = SlotContent.SlotAttachment(name: "\(source.kind.displayName)导出.\(type)",
            type: type == "png" ? .image : .file, storagePath: url.path)
        guard let persisted = store.appendCanvasGeneratedAttachment(attachment, groupId: group, slot: slot) else {
            throw CanvasToolError.invalid("导出素材保存失败")
        }
        let after = store.canvasSlotAttachments(groupId: group, slot: slot)
        let edit = CanvasHistoryEntry.SlotAttachmentEdit(groupId: group, slot: slot, before: before, after: after, stashToken: UUID().uuidString)
        if downstream {
            let kind: CanvasNodeKind = type == "png" ? .image : type == "mp4" ? .video : .audio
            let size = CanvasNodeSizing.initialSize(for: kind)
            let origin = CanvasSpawnGeometry.nonOverlappingOrigin(
                desired: CGPoint(x: source.x + source.width + 100, y: source.y),
                existing: canvas.nodes.map { CGPoint(x: $0.x, y: $0.y) })
            var output = CanvasNode(pageId: source.pageId, groupId: group, slot: slot, kind: kind,
                mediaRole: .source, x: origin.x, y: origin.y, width: size.width, height: size.height,
                state: .succeeded(assetPath: persisted.storagePath ?? url.path), parentNodeId: source.id,
                outputAttachmentIds: [persisted.id.uuidString])
            if kind == .audio {
                var config = CanvasToolConfiguration()
                config.resourceAttachmentID = persisted.id.uuidString; config.audioSource = true
                output.tools = config
            }
            guard canvas.recordToolOutput(sourceID: source.id, output: output, edit: edit) else {
                store.writeCanvasSlotAttachments(groupId: group, slot: slot, attachments: before)
                throw CanvasToolError.invalid("输出节点保存失败")
            }
            message = "已合并回画布，可继续引用输出节点"
            return output
        }
        attachments = after
        var next = expected; next.resourceAttachmentID = persisted.id.uuidString; next.audioSource = false
        canvas.recordToolImport(id: nodeID, configuration: next, edit: edit)
        try await refreshPreview(); message = "配音已生成到节点"
        return nil
    }
    func chooseExport(_ type: String, attach: Bool = false, original: Bool = false) {
        guard let node, node.kind.isEditableTool, !busy else { return }
        let config = configuration
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("clipslots-tool-\(UUID().uuidString).\(type)")
        if attach {
            run {
                defer { try? FileManager.default.removeItem(at: temporary) }
                guard self.node?.tools == config else { throw CanvasToolError.cancelled }
                try await self.renderExport(type, to: temporary, original: original)
                try await self.receiveExport(temporary, type: type, expected: config)
            }
            return
        }
        guard let window else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "\(node.kind.displayName).\(type)"
        panel.allowedContentTypes = [UTType(filenameExtension: type) ?? .data]
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            // Export to a temporary sibling, then atomically replace the chosen
            // file only after a complete encoder result.
            let staging = url.deletingLastPathComponent().appendingPathComponent(".clipslots-\(UUID().uuidString).\(type)")
            self.run {
                defer { try? FileManager.default.removeItem(at: staging) }
                guard self.node?.tools == config else { throw CanvasToolError.cancelled }
                try await self.renderExport(type, to: staging, original: original)
                try Task.checkCancellation()
                if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: staging) }
                else { try FileManager.default.moveItem(at: staging, to: url) }
                self.message = "已导出 \(url.lastPathComponent)"
            }
        }
    }
}

@MainActor final class CanvasToolWindows: NSObject, NSWindowDelegate {
    static let shared = CanvasToolWindows()
    private var sessions: [String: (NSWindow, CanvasToolSession)] = [:]
    private var inlineSessions: [String: CanvasToolSession] = [:]
    func session(node: CanvasNode, canvas: CanvasStore, store: SlotStoreObservable,
                 attachments: [SlotContent.SlotAttachment]) -> CanvasToolSession {
        let key = canvas.activeProjectId + "/" + node.id
        if let existing = sessions[key]?.1, existing.createdAt == node.createdAt { return existing }
        if let existing = inlineSessions[key], existing.createdAt == node.createdAt {
            if existing.attachments != attachments { existing.attachments = attachments }
            return existing
        }
        for (id, value) in inlineSessions where value.node == nil && !value.busy {
            value.cancel(); inlineSessions.removeValue(forKey: id)
        }
        let value = CanvasToolSession(canvas: canvas, store: store, node: node, attachments: attachments)
        inlineSessions[key] = value
        return value
    }
    func open(node: CanvasNode, canvas: CanvasStore, store: SlotStoreObservable,
              attachments: [SlotContent.SlotAttachment]) {
        guard node.kind.isEditableTool else { return }
        let key = canvas.activeProjectId + "/" + node.id
        if let existing = sessions[key] { existing.0.makeKeyAndOrderFront(nil); return }
        let session = session(node: node, canvas: canvas, store: store, attachments: attachments)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = node.kind.displayName; window.minSize = NSSize(width: 800, height: 580)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(CanvasSkin.chromeFill)
        window.isReleasedWhenClosed = false; window.delegate = self; session.window = window
        window.contentView = NSHostingView(rootView: CanvasToolEditor(session: session, canvas: canvas))
        sessions[key] = (window, session); window.center(); window.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let key = sessions.first(where: { $0.value.0 === window })?.key else { return }
        sessions.removeValue(forKey: key)?.1.cancel()
    }
}
