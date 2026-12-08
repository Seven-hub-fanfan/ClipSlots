public enum CanvasGenerationSourceLane: String, CaseIterable, Sendable {
    case crate, baWorkflow, baModel, customAPI
}

extension CanvasNode {
    public var generationSourceLane: CanvasGenerationSourceLane {
        if modelProfileID != nil { return .customAPI }
        guard generationProvider == .byteartist else { return .crate }
        return byteArtist.mode == .model ? .baModel : .baWorkflow
    }

    /// Changing the next request never changes the owner or ID of an existing task.
    public mutating func selectGenerationSource(_ source: CanvasGenerationSourceLane) {
        guard source != generationSourceLane else { return }
        if let modelProfileID { lastModelProfileID = modelProfileID }
        switch source {
        case .crate:
            modelProfileID = nil
            generationProvider = .crate
        case .baModel, .baWorkflow:
            modelProfileID = nil
            generationProvider = .byteartist
            byteArtist.switchMode(source == .baModel ? .model : .workflow)
        case .customAPI:
            modelProfileID = lastModelProfileID ?? "__default__"
            generationProvider = .crate
        }
    }
}
