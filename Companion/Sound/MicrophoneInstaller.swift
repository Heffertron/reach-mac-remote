import AppKit

/// Puts the microphone driver where macOS looks for it. macOS asks for the administrator password in its
/// own window, so Reach never sees it.
@MainActor
enum MicrophoneInstaller {
    static let destination = "/Library/Audio/Plug-Ins/HAL/ReachMicrophone.driver"

    static var bundled: URL? { Bundle.main.url(forResource: "ReachMicrophone", withExtension: "driver") }
    static var isOnDisk: Bool { FileManager.default.fileExists(atPath: destination) }

    static func install() -> String? {
        guard let source = bundled else { return "This copy of Reach Companion doesn’t include the microphone." }
        let path = source.path.replacingOccurrences(of: "'", with: "'\\''")
        return run("""
        /bin/mkdir -p /Library/Audio/Plug-Ins/HAL && /bin/rm -rf '\(destination)' && \
        /usr/bin/ditto '\(path)' '\(destination)' && /usr/sbin/chown -R root:wheel '\(destination)' && \
        /usr/bin/killall coreaudiod
        """, prompt: "Reach Companion wants to install Reach Microphone. Sound will stop for a moment.")
    }

    static func remove() -> String? {
        run("/bin/rm -rf '\(destination)' && /usr/bin/killall coreaudiod",
            prompt: "Reach Companion wants to remove Reach Microphone. Sound will stop for a moment.")
    }

    private static func run(_ command: String, prompt: String) -> String? {
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var error: NSDictionary?
        let script = NSAppleScript(source: "do shell script \(quoted(command)) with prompt \(quoted(prompt)) with administrator privileges")
        script?.executeAndReturnError(&error)
        guard let error else { return nil }
        if error[NSAppleScript.errorNumber] as? Int == -128 { return "" } // They pressed Cancel.
        return error[NSAppleScript.errorMessage] as? String ?? "The microphone couldn’t be installed."
    }
}
