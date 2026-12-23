import Foundation

@testable import iMCP

extension PairedClient {
    /// A record saved before policies existed, which keeps every tool.
    init(fingerprint: String, label: String, addedAt: Date) {
        self.init(fingerprint: fingerprint, label: label, addedAt: addedAt, policy: nil)
    }
}

extension AuthFrameParse {
    var frame: Frame? {
        if case .complete(let frame, _) = self { return frame }
        return nil
    }
}
