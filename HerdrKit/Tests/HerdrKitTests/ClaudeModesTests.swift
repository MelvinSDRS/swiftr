@testable import HerdrKit
import Testing

struct ClaudeModesTests {
    @Test func bypassInCycleFromTheFlags() {
        let claude = "/Users/me/.local/bin/claude"
        #expect(!ClaudeModes.bypassInCycle([claude, "--resume", "abc"]))
        #expect(!ClaudeModes.bypassInCycle([claude, "--settings", #"{"a":1}"#, "--resume", "abc"]))
        #expect(ClaudeModes.bypassInCycle([claude, "--dangerously-skip-permissions"]))
        #expect(ClaudeModes.bypassInCycle([claude, "--resume", "abc", "--allow-dangerously-skip-permissions"]))
        #expect(ClaudeModes.bypassInCycle([claude, "--permission-mode", "bypassPermissions"]))
        #expect(ClaudeModes.bypassInCycle([claude, "--permission-mode=bypassPermissions"]))
        #expect(!ClaudeModes.bypassInCycle([claude, "--permission-mode", "auto"]))
        // A prompt that only names the flag isn't one.
        #expect(!ClaudeModes.bypassInCycle([claude, "-p", "what does --dangerously-skip-permissions do"]))
        #expect(!ClaudeModes.bypassInCycle([]))
    }

    @Test func bypassingAddsTheFlagOnce() {
        let resume = "claude --resume 0b5e --model claude-sonnet-5-5 --effort high"
        #expect(ClaudeModes.bypassing(resume) == resume + " --dangerously-skip-permissions")
        #expect(ClaudeModes.bypassing(ClaudeModes.bypassing(resume)) == resume + " --dangerously-skip-permissions")
    }
}
