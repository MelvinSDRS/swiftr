import Foundation
import Testing
@testable import HerdrKit

/// AskUserQuestion as Claude Code 2.1.339 draws it (200 columns, read with
/// `hc read` on 2026-12-08): a tab bar `Ask  Portée ✔   Forme Notes   Submit`
/// (`Ask · Lunch` for a lone question), no `Chat about this`, the row for
/// one's own words `Type something else`, a multi-select's `Next` (`Submit`
/// when alone) right under its boxes, and a review with no title.
@Suite struct AskQuestion339Tests {
    private let rule = String(repeating: "─", count: 200)

    private let scope = AskQuestion(
        header: "Portée",
        question: "Météo, Agenda et Notes ont le même squelette : gros chiffre, légende, barre pleine largeur, puis des lignes. Lesquelles je refais ? (Le commit de Notes attend ta réponse.)",
        options: [
            .init(label: "Notes + alléger Agenda (Recommended)"),
            .init(label: "Notes seules"),
            .init(label: "Les trois"),
        ])
    private let shape = AskQuestion(
        header: "Forme Notes",
        question: "Quelle forme pour la carte Notes ? (En dev : au plus 26 notes, 10 dossiers, 6 notes par dossier.)",
        options: [.init(label: "Une pastille par note (Recommended)"), .init(label: "Liste sans barres")])
    private let pets = AskQuestion(
        header: "Pets", question: "Which pets do you have?", multiSelect: true,
        options: [.init(label: "Cat"), .init(label: "Dog"), .init(label: "Fish")])

    private func scopeScreen(chosen: Bool) -> String {
        [
            "⏺ Je compte les notes et les dossiers de chaque compte.",
            "",
            rule,
            "  Ask  Portée ✔   Forme Notes   Submit",
            "",
            "  │ \(scope.question)",
            "  ❯ 1. Notes + alléger Agenda (Recommended)\(chosen ? " ✔" : "")",
            "       Notes change de forme. Agenda perd sa barre du haut et garde le total, la ligne « En retard » et les colonnes par mois. Météo reste la seule carte avec chiffre + barre.",
            "    2. Notes seules",
            "       Seule la carte non commitée change. Agenda et Météo restent comme tu les as approuvés.",
            "    3. Les trois",
            "       Chaque carte reçoit une forme propre, Météo comprise. Plus long, et ça rouvre deux designs déjà commités.",
            "    4. Type something else",
            "",
            "  ↑/↓ to navigate · ←/→ to switch · Enter to select · Esc to cancel",
        ].joined(separator: "\n")
    }

    @Test func questionTabWithItsBar() throws {
        let p = try #require(ScreenPrompt.parse(screen: scopeScreen(chosen: true)))
        #expect(p.tabs.map(\.title) == ["Portée", "Forme Notes", "Submit"])
        #expect(p.tabs.map(\.answered) == [true, false, false])
        #expect(p.tabs.map(\.isSubmit) == [false, false, true])
        #expect(p.questionText == scope.question)
        #expect(p.options.map(\.label) == ["Notes + alléger Agenda (Recommended) ✔", "Notes seules", "Les trois", "Type something else"])
        #expect(!p.isReview)
        #expect(!p.hasSubmitLine)
        #expect(p.asks(scope))
        #expect(!p.asks(shape))
        #expect(p.questionIndex(in: [scope, shape]) == 0)
        #expect(p.shownAnswer(for: scope) == AskAnswer(chosen: ["Notes + alléger Agenda (Recommended)"]))
    }

    /// `Type something else` is no answer of one's own.
    @Test func unansweredQuestionShowsNoAnswer() throws {
        let p = try #require(ScreenPrompt.parse(screen: scopeScreen(chosen: false)))
        #expect(p.shownAnswer(for: scope).isEmpty)
    }

    /// The screen behind the card's "doesn't show the question": both
    /// answered, Claude on its review, the input box's titled rule under
    /// it.
    @Test func reviewOfTwoAnswers() throws {
        let title = "Plan the Team Lunch"
        let screen = [
            "  Ran 1 shell command",
            "",
            rule,
            "  Ask  Portée ✔   Forme Notes ✔   Submit",
            "",
            "  Portée:       Notes + alléger Agenda (Recommended)",
            "  Forme Notes:  Une pastille par note (Recommended)",
            "",
            "  ❯ 1. Submit answers",
            "    2. Cancel",
            "",
            "  ↑/↓ to navigate · ←/→ to switch · Enter to select · Esc to cancel",
            "",
            "",
            "",
            String(repeating: "─", count: 200 - title.count - 3) + " \(title) ─",
        ].joined(separator: "\n")
        let p = try #require(ScreenPrompt.parse(screen: screen))
        #expect(p.isReview)
        #expect(p.questionIndex(in: [scope, shape]) == 2)
        #expect(!p.asks(scope))
        #expect(p.tabs.map(\.answered) == [true, true, false])
        #expect(p.tabs.last?.isSubmit == true)
        #expect(p.questionText == "Portée:       Notes + alléger Agenda (Recommended)\nForme Notes:  Une pastille par note (Recommended)")
        let submit = try #require(p.options.first)
        #expect(p.keys(for: submit) == ["1"])
        #expect(p.footer == "↑/↓ to navigate · ←/→ to switch · Enter to select · Esc to cancel")
    }

    @Test func reviewWithAQuestionLeft() throws {
        let screen = [
            rule,
            "  Ask  Portée ✔   Forme Notes   Submit",
            "",
            "  Portée:       Notes + alléger Agenda (Recommended)",
            "  Forme Notes:  Not answered",
            "",
            "  ❯ 1. Submit answers",
            "    2. Cancel",
            "",
            "  ↑/↓ to navigate · ←/→ to switch · Enter to select · Esc to cancel",
        ].joined(separator: "\n")
        let p = try #require(ScreenPrompt.parse(screen: screen))
        #expect(p.isReview)
        #expect(p.tabs.map(\.answered) == [true, false, false])
    }

    private func petsScreen(onNext: Bool) -> String {
        [
            rule,
            "  Ask  Pets ✔   Color   Submit",
            "",
            "  Which pets do you have?",
            "    1. [✔] Cat",
            "           A small cat",
            "    2. [ ] Dog",
            "           A loyal dog",
            "    3. [✔] Fish",
            "           A quiet fish",
            onNext ? "    4. [✔] ham" : "  ❯ 4. [✔] ham",
            onNext ? "  ❯    Next" : "       Next",
            "",
            onNext ? "  ↑/↓ to navigate · Enter to confirm · Esc to cancel"
                : "  ↑/↓ to navigate · Enter to confirm · ctrl+g to edit in Vim · Esc to cancel",
        ].joined(separator: "\n")
    }

    @Test func multiSelectWithNextUnderItsBoxes() throws {
        let p = try #require(ScreenPrompt.parse(screen: petsScreen(onNext: false)))
        #expect(p.options.map(\.label) == ["Cat", "Dog", "Fish", "ham"])
        #expect(p.options.map(\.checked) == [true, false, true, true])
        #expect(p.options[3].detail == "")
        #expect(p.options[3].focused)
        #expect(p.hasSubmitLine)
        #expect(!p.submitFocused)
        #expect(p.downsToSubmit == 1)
        #expect(p.footer == "↑/↓ to navigate · Enter to confirm · ctrl+g to edit in Vim · Esc to cancel")
        #expect(p.asks(pets))
        #expect(p.shownAnswer(for: pets) == AskAnswer(chosen: ["Cat", "Fish"], other: "ham"))
        #expect(p.toggles(toMatch: ["Cat", "Fish"], in: pets) == [])
    }

    @Test func cursorOnNext() throws {
        let p = try #require(ScreenPrompt.parse(screen: petsScreen(onNext: true)))
        #expect(p.hasSubmitLine)
        #expect(p.submitFocused)
        #expect(p.downsToSubmit == 0)
        let onAnOption = p.options.contains { $0.focused }
        #expect(!onAnOption)
        #expect(p.footer == "↑/↓ to navigate · Enter to confirm · Esc to cancel")
    }

    @Test func loneQuestionWithWordsTyped() throws {
        let lunch = AskQuestion(header: "Lunch", question: "Which lunch should we order for the whole team on Friday when the new people join us at the office",
                                options: [.init(label: "Pizza"), .init(label: "Sushi")])
        let screen = [
            rule,
            "  Ask · Lunch",
            "",
            "  │ \(lunch.question)",
            "    1. Pizza",
            "       Quick and cheap",
            "    2. Sushi",
            "       Light",
            "  ❯ 3. tacos",
            "",
            "  ↑/↓ to navigate · Enter to submit · ctrl+g to edit in Vim · Esc to cancel",
        ].joined(separator: "\n")
        let p = try #require(ScreenPrompt.parse(screen: screen))
        #expect(p.tabs.map(\.title) == ["Lunch"])
        #expect(p.tabs.map(\.isSubmit) == [false])
        #expect(p.questionText == lunch.question)
        #expect(p.asks(lunch))
        #expect(p.shownAnswer(for: lunch) == AskAnswer(other: "tacos"))
    }

    @Test func loneMultiSelectEndsWithSubmit() throws {
        let toppings = AskQuestion(header: "Toppings", question: "Which toppings do you want?", multiSelect: true,
                                   options: [.init(label: "Cheese"), .init(label: "Olives")])
        let screen = [
            rule,
            "  Ask · Toppings",
            "",
            "  Which toppings do you want?",
            "  ❯ 1. [ ] Cheese",
            "           Melty",
            "    2. [ ] Olives",
            "           Salty",
            "    3. [ ] Type something else",
            "       Submit",
            "",
            "  ↑/↓ to navigate · Space to toggle · Esc to cancel",
        ].joined(separator: "\n")
        let p = try #require(ScreenPrompt.parse(screen: screen))
        #expect(p.tabs.map(\.title) == ["Toppings"])
        #expect(p.hasSubmitLine)
        #expect(p.downsToSubmit == 3)
        #expect(p.options.last?.detail == "")
        #expect(p.shownAnswer(for: toppings).isEmpty)
    }

    /// Only the line under the rule can be the bar, and only in its shape:
    /// a question may start with "Ask" too.
    @Test func askBarShape() throws {
        #expect(ScreenPrompt.askTabs(in: "  Ask  Color   Submit")?.map(\.title) == ["Color", "Submit"])
        #expect(ScreenPrompt.askTabs(in: "Ask  the team which lunch they want") == nil)
        #expect(ScreenPrompt.askTabs(in: "Ask  them   first") == nil)
        #expect(ScreenPrompt.askTabs(in: "Ask · ") == nil)
        let screen = [
            rule,
            "  Ask · Lunch",
            "",
            "  Ask  them first: which lunch?",
            "  ❯ 1. Pizza",
            "    2. Sushi",
            "    3. Type something else",
            "",
            "  ↑/↓ to navigate · Enter to select · Esc to cancel",
        ].joined(separator: "\n")
        let p = try #require(ScreenPrompt.parse(screen: screen))
        #expect(p.questionText == "Ask  them first: which lunch?")
    }
}
