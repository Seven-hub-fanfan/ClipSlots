import Foundation
import ClipSlotsKit

/// A reset removes a decision; it never grants a permission. Used by explicit
/// repair and the one-shot AX repair after a verified identity migration.
enum PermissionRepairCoordinator {
    static let bundleIdentifier = "com.clipslots.app"

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func arguments(for permission: AppPermission, bundleID: String) throws -> [String] {
        guard bundleID == bundleIdentifier else {
            throw Failure(message: "此副本不是正式安装的 ClipFlow，未清除任何授权。")
        }
        return ["reset", permission == .accessibility ? "Accessibility" : "ScreenCapture", bundleID]
    }

    static func reset(_ permission: AppPermission) async throws {
        let bundle = Bundle.main
        let arguments = try arguments(for: permission, bundleID: bundle.bundleIdentifier ?? "")
        guard let path = PermissionApplicationFile.currentURL?.resolvingSymlinksInPath().path,
              ["/Applications/ClipFlow.app", "/Applications/ClipSlots.app"].contains(path) else {
            throw Failure(message: "请先将 ClipFlow 安装到「应用程序」，再修复此项授权。")
        }
        do {
            let output = try await ToolProcess.run("/usr/bin/tccutil", arguments,
                                                   timeout: 12, outputLimit: 16_384)
            guard output.status == 0, !output.stopped else {
                let detail = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw Failure(message: "未能清除\(permission.title)记录（退出码 \(output.status)）。"
                    + (detail.isEmpty ? "请在系统设置中检查此项权限。" : String(detail.prefix(220))))
            }
            NSLog("[PermissionRepair] scoped reset completed service=%@ bundle=%@ status=%d",
                  arguments[1], bundleIdentifier, output.status)
        } catch ToolProcess.Failure.timeout {
            throw Failure(message: "清除\(permission.title)记录超时。请检查系统设置后手动重试。")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure(message: error.localizedDescription)
        }
    }
}
