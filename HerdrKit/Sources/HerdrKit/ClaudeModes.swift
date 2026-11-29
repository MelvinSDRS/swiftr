import Foundation

/// How a Claude Code session reaches Bypass Permissions. Claude Code takes
/// that mode only from the flags it was started with: its mode key goes
/// through it then (after Plan), never in a session started without them.
public enum ClaudeModes {
    /// The flag that starts Claude Code in Bypass Permissions.
    public static let bypassFlag = "--dangerously-skip-permissions"

    /// Whether the mode key goes through Bypass Permissions in a session
    /// started with `argv`: `--dangerously-skip-permissions`,
    /// `--allow-dangerously-skip-permissions`, or
    /// `--permission-mode bypassPermissions`.
    public static func bypassInCycle(_ argv: [String]) -> Bool {
        if argv.contains(bypassFlag) || argv.contains("--allow-dangerously-skip-permissions") { return true }
        return ResumableAgent.value(of: ["--permission-mode"], in: argv) == "bypassPermissions"
    }

    /// A `claude --resume …` line that starts in Bypass Permissions.
    public static func bypassing(_ command: String) -> String {
        command.hasSuffix(" " + bypassFlag) ? command : command + " " + bypassFlag
    }
}
