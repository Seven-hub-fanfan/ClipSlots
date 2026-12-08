import Foundation
import SwiftUI
import ClipSlotsKit

/// B-4 (v2.10.31): run a `Process` and drain BOTH stdout and stderr concurrently (via a
/// `DispatchGroup`) before `waitUntilExit()`, mirroring `CLIInstallManager.binaryVersion`'s
/// proven pattern. The old "read stderr to EOF → read stdout → waitUntilExit" ordering
/// deadlocks whenever the child writes more than the ~64KB pipe buffer to stdout: the child
/// blocks on its stdout write (nobody is draining it) while the parent blocks reading stderr.
/// Returns terminationStatus plus captured stdout/stderr. If `proc.run()` throws, returns
/// status -1 with the error text placed in the stderr buffer.
func runProcessDrainingBothPipes(_ proc: Process, outPipe: Pipe, errPipe: Pipe)
    -> (status: Int32, out: Data, err: Data) {
    let lock = NSLock()
    var outData = Data()
    var errData = Data()
    let group = DispatchGroup()
    do {
        try proc.run()
    } catch {
        return (-1, Data(), Data(error.localizedDescription.utf8))
    }
    group.enter()
    DispatchQueue.global().async {
        let d = outPipe.fileHandleForReading.readDataToEndOfFile()
        lock.lock(); outData = d; lock.unlock()
        group.leave()
    }
    group.enter()
    DispatchQueue.global().async {
        let d = errPipe.fileHandleForReading.readDataToEndOfFile()
        lock.lock(); errData = d; lock.unlock()
        group.leave()
    }
    proc.waitUntilExit()
    group.wait()
    lock.lock(); let o = outData; let e = errData; lock.unlock()
    return (proc.terminationStatus, o, e)
}

// v2.9.6: CLI install management from the Settings page.
//
// The `clipslots` CLI binary is bundled inside the app at
// `ClipSlots.app/Contents/MacOS/clipslots-cli`.
//
// ⚠️ Case-insensitive filesystem note: macOS APFS/HFS+ treats
// `clipslots` and `ClipSlots` as the SAME name, so we can NOT bundle the CLI
// as `Contents/MacOS/clipslots` (it would collide with / overwrite the GUI
// binary `Contents/MacOS/ClipSlots`). We therefore bundle it as
// `clipslots-cli` and expose it to the user as the command `clipslots` by
// symlinking `/usr/local/bin/clipslots` -> the bundled `clipslots-cli`.
@MainActor
final class CLIInstallManager: ObservableObject {

    /// User-facing command path (what agents / terminals invoke).
    static let targetPath = "/usr/local/bin/clipflow"
    static let legacyTargetPath = "/usr/local/bin/clipslots"
    static var uninstallScript: String { ClipFlowCommandLinks.uninstallScript() }

    enum InstallState: Equatable {
        case notInstalled
        case installed(version: String)      // installed & up to date
        case outdated(installed: String, bundled: String)
        // P2-12 (v2.10.9): 软链损坏——/usr/local/bin/clipslots 是符号链接但其目标已不存在
        // （例如旧 App 被删/移动）。FileManager.fileExists 会跟随符号链接把它误判为「未安装」，
        // 掩盖了「命令存在但指向失效」的真实故障，故单列此状态并在 UI 显式提示。
        case broken
    }

    @Published private(set) var state: InstallState = .notInstalled
    @Published private(set) var isBusy = false
    @Published var lastMessage: String?
    @Published var lastMessageIsError = false

    // B-6 (v2.10.31): monotonic token to discard stale async refreshState results. Each
    // refreshState() bumps this and captures the value; the version-probe completion only
    // applies its result if the token still matches. Without it, rapid clicks on "刷新" spawn
    // several concurrent binaryVersion subprocesses whose completions can return out of order,
    // making the CLI state flicker between versions (a late-returning old probe overwriting a
    // newer one). Read/written on the main actor only.
    private var refreshStateRequestID = 0

    // MARK: - Source resolution

    /// Absolute path of the CLI binary bundled inside the running app.
    private var bundledCLIPath: String? {
        let macos = (Bundle.main.bundlePath as NSString)
            .appendingPathComponent("Contents/MacOS")
        let candidate = (macos as NSString).appendingPathComponent("clipflow-cli")
        if FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return nil
    }

    // MARK: - Version helpers

    /// Run `<binary> version` and parse the JSON `{"ok":true,"version":"x"}`.
    /// `nonisolated static` so it can run off the main actor — `waitUntilExit()`
    /// must never block the main thread (v2.10.3 P1 fix: CLI startup can be slow
    /// under `flock` contention, which previously froze the Settings UI).
    nonisolated private static func binaryVersion(at path: String) -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        // Bundled versions are metadata. Merely opening Settings must never
        // initialize the live CLI store (which may prune expired trash).
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let bundle = resolved.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if ["clipslots-cli", "clipflow-cli"].contains(resolved.lastPathComponent),
           let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
           let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let identifier = info["CFBundleIdentifier"] as? String, identifier.hasPrefix("com.clipslots."),
           let version = info["CFBundleShortVersionString"] as? String {
            return version
        }
        // Legacy standalone binaries still need a probe, always with an empty,
        // temporary data/config directory rather than the user's working store.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("clipslots-cli-version-\(UUID())")
        do { try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true) }
        catch { return nil }
        defer { try? FileManager.default.removeItem(at: scratch) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["version"]
        var environment = ProcessInfo.processInfo.environment
        environment["CLIPSLOTS_DATA_DIR"] = scratch.appendingPathComponent("data").path
        environment["CLIPSLOTS_CONFIG_PATH"] = scratch.appendingPathComponent("config.toml").path
        process.environment = environment
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        // P1-1 (v2.10.9): 并发抽干 stdout/stderr，修复子进程输出 >64KB 撑满 pipe 缓冲区后
        // 阻塞、而旧代码在 waitUntilExit() 之后才 readDataToEndOfFile（且 stderr 从不读取）
        // 导致的死锁。两个 pipe 各自在后台队列读取，用 DispatchGroup 同步；共享 Data 用 NSLock 保护。
        let dataLock = NSLock()
        var outData = Data()
        let drainGroup = DispatchGroup()

        do {
            try process.run()
        } catch {
            return nil
        }

        drainGroup.enter()
        DispatchQueue.global().async {
            let d = outPipe.fileHandleForReading.readDataToEndOfFile()
            dataLock.lock(); outData = d; dataLock.unlock()
            drainGroup.leave()
        }
        drainGroup.enter()
        DispatchQueue.global().async {
            _ = errPipe.fileHandleForReading.readDataToEndOfFile()
            drainGroup.leave()
        }

        process.waitUntilExit()
        drainGroup.wait()

        dataLock.lock(); let data = outData; dataLock.unlock()
        guard
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let version = obj["version"] as? String
        else { return nil }
        return version
    }

    // MARK: - State refresh

    func refreshState() {
        let target = Self.targetPath
        let fm = FileManager.default
        // P2-12 (v2.10.9): 用 attributesOfItem（等价 lstat，不跟随符号链接）判断链接本身，
        // 区分「未安装」与「软链损坏（是符号链接但目标已不存在）」。旧代码直接用
        // FileManager.fileExists（跟随符号链接），会把 dangling symlink 误判为 .notInstalled。
        let linkAttrs = try? fm.attributesOfItem(atPath: target)
        let isSymlink = (linkAttrs?[.type] as? FileAttributeType) == .typeSymbolicLink
        // fileExists 跟随符号链接：目标存在 → true；目标缺失（dangling）→ false。
        let targetResolves = fm.fileExists(atPath: target)

        if isSymlink && !targetResolves {
            state = .broken
            return
        }
        guard targetResolves else {
            state = fm.fileExists(atPath: Self.legacyTargetPath)
                ? .outdated(installed: AppVersion.current, bundled: AppVersion.current) : .notInstalled
            return
        }
        let expected = bundledCLIPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
        let macos = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS")
        let linksHealthy = ClipFlowCommandLinks.names.allSatisfy { name in
            let link = URL(fileURLWithPath: "/usr/local/bin/" + name)
            let destination = macos.appendingPathComponent(name.hasSuffix("-mcp") ? "clipflow-mcp" : "clipflow-cli")
            return fm.isExecutableFile(atPath: link.path)
                && link.resolvingSymlinksInPath() == destination.resolvingSymlinksInPath()
        }
        if expected != nil && !linksHealthy {
            state = .broken
            return
        }
        // Resolve the bundled path on the main actor, then probe versions off-main
        // (each probe spawns a subprocess + waitUntilExit) and hop back to update UI.
        let bundledPath = bundledCLIPath
        // B-6 (v2.10.31): capture a fresh token; only the latest refresh applies its result.
        refreshStateRequestID += 1
        let requestID = refreshStateRequestID
        DispatchQueue.global(qos: .userInitiated).async {
            let installed = Self.binaryVersion(at: target) ?? "未知"
            let bundled = bundledPath.flatMap { Self.binaryVersion(at: $0) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Discard a stale probe that finished after a newer refreshState was issued.
                guard requestID == self.refreshStateRequestID else { return }
                if let bundled, bundled != installed {
                    self.state = .outdated(installed: installed, bundled: bundled)
                } else {
                    self.state = .installed(version: installed)
                }
            }
        }
    }

    // MARK: - Actions

    func install() {
        guard bundledCLIPath != nil else {
            report("找不到内置 CLI 二进制（clipflow-cli），请重新安装 App。", isError: true)
            return
        }
        // mkdir -p /usr/local/bin then symlink the bundled CLI as `clipslots`.
        // P2-11 (v2.10.9): `ln -sf` 缺少 -n/-h：当 /usr/local/bin/clipslots 已是指向某个
        // 真实存在目录的符号链接时，ln 会把新链接创建到那个目录「内部」（生成
        // /usr/local/bin/clipslots/clipslots），而非替换该链接本身。加 -n（等价 -h，不跟随
        // 已存在的符号链接目标）确保始终原子替换链接本身。
        guard FileManager.default.isExecutableFile(atPath:
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/clipflow-mcp").path) else {
            report("找不到 ClipFlow MCP，请重新安装 App。", isError: true)
            return
        }
        let script = ClipFlowCommandLinks.installScript(bundle: Bundle.main.bundleURL)
        // v2.9.26: 安装成功后，若 /usr/local/bin 不在 PATH 中，追加提示。
        var successMessage = "CLI 安装成功。"
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        if !path.split(separator: ":").contains("/usr/local/bin") {
            successMessage += "\n提示：请确认 /usr/local/bin 在您的 PATH 中，否则在终端输入 clipflow 可能找不到命令。"
        }
        runPrivileged(script, successMessage: successMessage)
    }

    func uninstall() {
        let script = Self.uninstallScript
        runPrivileged(script, successMessage: "CLI 已卸载。")
    }

    // MARK: - Privileged execution (macOS auth dialog)

    private func runPrivileged(_ shellCommand: String, successMessage: String) {
        isBusy = true
        lastMessage = nil
        // Escape for embedding inside an AppleScript string literal.
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"\(escaped)\" with administrator privileges"

        // P0-2 (v2.10.30): 改用后台 Process 启动 /usr/bin/osascript 执行授权脚本，替代此前在主线程
        // 同步执行的 NSAppleScript。NSAppleScript 非线程安全且要求主线程执行——授权弹窗（密码 / 触控 ID）
        // 期间会把主 run loop 完全冻住，整个 App 模态假死（无法移动窗口 / 点菜单）。osascript 是独立进程，
        // 没有 NSAppleScript 的主线程限制：在后台队列 run + waitUntilExit，弹窗照常出现但主线程保持响应；
        // 结束后再 DispatchQueue.main.async 回主线程复位 isBusy、更新 @Published 状态并刷新。
        // （历史注释「NSAppleScript 必须在主线程执行」已随本次切换到 Process+osascript 失效，故移除。）
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var status: Int32 = -1
            var errText = ""
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            // B-4 (v2.10.31): drain both pipes concurrently before waitUntilExit (see helper).
            let result = runProcessDrainingBothPipes(proc, outPipe: outPipe, errPipe: errPipe)
            status = result.status
            errText = String(data: result.err, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusy = false
                if status == 0 {
                    self.report(successMessage, isError: false)
                } else if errText.contains("-128") || errText.contains("User canceled") {
                    // -128 = user cancelled the authorization dialog.
                    self.report("已取消操作。", isError: false)
                } else {
                    let msg = errText.isEmpty ? "未知错误（退出码 \(status)）" : errText
                    self.report("操作失败：\(msg)", isError: true)
                }
                self.refreshState()
            }
        }
    }

    // MARK: - Utilities

    private func report(_ message: String, isError: Bool) {
        lastMessage = message
        lastMessageIsError = isError
    }

    private func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
