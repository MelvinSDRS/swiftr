import Testing
import HerdrKit

@Suite struct CodexResumeTests {
    @Test func readsTheResumePicker() throws {
        let screen = """
             Resume a previous session

             Filter:  Cwd  All    Status:  Active  Archived    Sort:  Updated  Created

             Type to search

                1s ago      Second candidate with a longer name to see what happen...
              › 3s ago      Resume fixture earlier conversation

            ───────────────────────────────────────────────────────────── 2 / 2 · 100% ─
             enter resume   ⌃a archive   esc exit   ⌃c exit   tab focus   ←/→ option
             ⌃o comfy   ⌃t preview   ⌃e exp   ↑/↓ browse
            """
        let menu = try #require(ScreenPrompt.codexResumeMenu(screen: screen)?.resumeMenu)
        #expect(menu.search.isEmpty)
        #expect(menu.entries.map(\.title) == ["Second candidate with a longer name to see what happen...", "Resume fixture earlier conversation"])
        #expect(menu.entries.first(where: \.focused)?.when == "3s ago")
        #expect(menu.moves(to: 0) == ["up"])
        #expect(menu.position == 2)
        #expect(menu.total == 2)
        #expect(!menu.moreAbove && !menu.moreBelow)
        #expect(!menu.canSwitchProjects)
    }

    @Test func readsAnEmptySearch() throws {
        let screen = """
             Resume a previous session

             Filter:  Cwd  All    Status:  Active  Archived    Sort:  Updated  Created

             Search: zzzz

              No results for your search

            ───────────────────────────────────────────────────────────── 0 / 0 · 100% ─
             enter resume   esc clear   ⌃c exit   tab focus   ←/→ option
             ⌃o comfy   ⌃t preview   ⌃e exp   ↑/↓ browse
            """
        let menu = try #require(ScreenPrompt.codexResumeMenu(screen: screen)?.resumeMenu)
        #expect(menu.search == "zzzz")
        #expect(menu.entries.isEmpty)
        #expect(menu.empty == "No results for your search")
        #expect(menu.total == 0)
    }

    @Test func identifiesOnlyTheActiveThreadOnTheStatusPanel() {
        let header = """
            › Earlier chat for resume test

              >_ Session status                   v0.174.0
               Overview   Configuration   Session
            """
        let line = "Session:             01a2575c-38e8-7810-8160-8cb4687065a0"
        let footer = "←/→ tabs · ↑/↓/j/k select · c copy all · esc close"
        let overview = "\(header)\n  Model: gpt-5.4\n  \(footer)"
        let session = "\(header)\n  Collaboration mode:  Default\n  \(line)\n  \(footer)"
        #expect(CodexScreen.isSessionStatus(overview))
        #expect(CodexScreen.statusThreadID(overview) == nil)
        #expect(CodexScreen.statusThreadID(session)?.uuidString.lowercased() == "01a2575c-38e8-7810-8160-8cb4687065a0")
        #expect(CodexScreen.statusThreadID("› \(line)\n  gpt-5.4 default · /tmp/project") == nil)
    }
}
