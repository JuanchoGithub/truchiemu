import Foundation
import Testing
@testable import TruchiEmu

struct TVModeSearchEngineTests {
    @Test
    func enabledLettersAfterMORContainOnlyTAndD() {
        let letters = TVModeSearchEngine.enabledLetters(
            titles: ["MORTAL", "MORDAGO"],
            query: "MOR"
        )

        #expect(letters == ["T", "D"])
    }

    @Test
    func trailingSpaceEnablesInitialsOfFollowingWords() {
        let titles = ["MORTAL KOMBAT", "The Adventures of MORIA Casan"]
        let letters = TVModeSearchEngine.enabledLetters(titles: titles, query: "MOR ")

        #expect(letters == ["K", "C"])
        #expect(TVModeSearchEngine.matches(title: "MORTAL KOMBAT", query: "MOR K"))
        #expect(TVModeSearchEngine.matches(title: "The Adventures of MORIA Casan", query: "MOR C"))
    }

    @Test
    func trailingSpaceRequiresAFollowingWord() {
        #expect(!TVModeSearchEngine.matches(title: "MORTAL", query: "MORTAL "))
        #expect(TVModeSearchEngine.canAppendSpace(titles: ["MORTAL"], query: "MORTAL") == false)
        #expect(TVModeSearchEngine.canAppendSpace(titles: ["MORTAL KOMBAT"], query: "MORTAL"))
    }

    @Test
    func queryMatchesOnlyWordPrefixes() {
        #expect(TVModeSearchEngine.matches(title: "MORTAL KOMBAT", query: "MOR"))
        #expect(!TVModeSearchEngine.matches(title: "MORTAL KOMBAT", query: "TAL"))
        #expect(!TVModeSearchEngine.matches(title: "MORTAL KOMBAT", query: "MORTAL X"))
    }

    @MainActor
    @Test
    func keyboardNavigationSkipsDisabledLetters() {
        let model = TVModeSearchModel(roms: [
            makeROM(displayName: "MORTAL"),
            makeROM(displayName: "MOP")
        ])

        model.append(character: "M")
        model.append(character: "O")

        #expect(model.enabledLetters == ["R", "P"])
        #expect(model.focusedKey == .letter("R"))

        model.moveFocus(.right)
        #expect(model.focusedKey == .letter("P"))

        model.moveFocus(.left)
        #expect(model.focusedKey == .letter("R"))
    }

    @MainActor
    @Test
    func xDeletesTheLastCharacter() {
        let model = TVModeSearchModel(roms: [makeROM(displayName: "MORTAL")])
        let context = TVModeSearchNavContext()
        context.bind(model: model, onOpenResult: { _ in }, onHideSearch: { })

        model.append(character: "M")
        context.handleAction(.toggleViewMode)

        #expect(model.query.isEmpty)
    }

    @MainActor
    @Test
    func cancelClearsTheQueryBeforeItClosesTheSearch() {
        let model = TVModeSearchModel(roms: [makeROM(displayName: "MORTAL")])
        var didHide = false
        let context = TVModeSearchNavContext()
        context.bind(model: model, onOpenResult: { _ in }, onHideSearch: { didHide = true })

        model.append(character: "M")
        context.handleAction(.cancel)

        #expect(model.query.isEmpty)
        #expect(didHide == false)

        context.handleAction(.cancel)

        #expect(didHide)
    }

    @MainActor
    @Test
    func yInsertsASpaceInsteadOfClosingTheSearch() {
        let model = TVModeSearchModel(roms: [makeROM(displayName: "MORTAL KOMBAT")])
        var didHide = false
        let context = TVModeSearchNavContext()
        context.bind(model: model, onOpenResult: { _ in }, onHideSearch: { didHide = true })

        model.append(character: "M")
        context.handleAction(.contextMenu)

        #expect(model.query == "M ")
        #expect(didHide == false)
    }

    @MainActor
    @Test
    func selectHidesTheSearch() {
        let model = TVModeSearchModel(roms: [makeROM(displayName: "MORTAL")])
        var didHide = false
        let context = TVModeSearchNavContext()
        context.bind(model: model, onOpenResult: { _ in }, onHideSearch: { didHide = true })

        context.handleAction(.openSettings)

        #expect(didHide)
    }

    @MainActor
    @Test
    func setRomsRestrictsSearchToTheNewCollection() {
        let model = TVModeSearchModel(roms: [makeROM(displayName: "MORTAL")])
        model.setRoms([makeROM(displayName: "SUPER METROID")])

        model.append(character: "M")

        #expect(model.results.map(\.displayName) == ["SUPER METROID"])
    }

    private func makeROM(displayName: String) -> ROM {
        ROM(
            name: displayName,
            path: URL(fileURLWithPath: "/tmp/\(displayName)"),
            displayName: displayName
        )
    }
}
