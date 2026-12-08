import Foundation

/// New and legacy names resolve to the same executables and data layer.
public enum ClipFlowCommandLinks {
    public static let names = ["clipflow", "clipslots", "clipflow-mcp", "clipslots-mcp"]

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func installScript(bundle: URL, directory: String = "/usr/local/bin") -> String {
        let executables = ["clipflow-cli", "clipflow-cli", "clipflow-mcp", "clipflow-mcp"]
        let targets = names.map { (directory as NSString).appendingPathComponent($0) }
        // Preflight every destination before changing any link. Preserve foreign tools.
        let preflight = targets.map { path in
            "if [ -e \(quote(path)) ] || [ -L \(quote(path)) ]; then "
            + "[ -L \(quote(path)) ] || { echo 'Existing command is not an App link' >&2; exit 1; }; "
            + "case \"$(readlink \(quote(path)))\" in "
            + "*/Contents/MacOS/clipslots-cli|*/Contents/MacOS/clipflow-cli|*/Contents/MacOS/clipslots-mcp|*/Contents/MacOS/clipflow-mcp) ;; "
            + "*) echo 'Existing command belongs to another tool' >&2; exit 1 ;; esac; fi"
        }
        let links = zip(targets, executables).map { path, executable in
            "ln -sfn \(quote(bundle.appendingPathComponent("Contents/MacOS/" + executable).path)) \(quote(path))"
        }
        return (["set -e", "mkdir -p \(quote(directory))"] + preflight + links).joined(separator: " && ")
    }

    public static func uninstallScript(directory: String = "/usr/local/bin") -> String {
        names.map { name in
            let path = quote((directory as NSString).appendingPathComponent(name))
            return "if [ -L \(path) ]; then case \"$(readlink \(path))\" in "
                + "*/Contents/MacOS/clipslots-cli|*/Contents/MacOS/clipflow-cli|*/Contents/MacOS/clipslots-mcp|*/Contents/MacOS/clipflow-mcp) rm -f \(path) ;; esac; fi"
        }.joined(separator: "; ")
    }
}
