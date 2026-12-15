import Foundation
import Testing
@testable import HorneroCore

// Name checker, Fix a Word, middle mouse button, new settings (15 Dec 2026).

let everyday: Set<String> = ["pets", "school", "call", "cloud", "code", "kit", "wren", "up", "air", "home", "nick", "the", "for",
                             "day", "kin", "dog", "soda", "today", "use", "this", "that", "units", "we", "pay", "per"]
func ordinary(_ w: String) -> Bool { WordList.isOrdinary(w, in: everyday) }

let listText = """
# notes
Zaykin
Penzo
Penso => Penzo
Clodo Kit
cloud kit => Clodo Kit
Varnel Air
Nick Ozarov
SnapGrow
Teodor
Upwren
up wren => Upwren
"""

@Suite struct MatcherTests {
    // reference values from Python's difflib.SequenceMatcher(None, a, b, autojunk=False)
    @Test func sameOpcodesAsDifflib() {
        func ops(_ a: String, _ b: String) -> [String] {
            Matcher(a.split(separator: " ").map(String.init), b.split(separator: " ").map(String.init)).opcodes()
                .map { "\($0.tag) \($0.a.lowerBound) \($0.a.upperBound) \($0.b.lowerBound) \($0.b.upperBound)" }
        }
        #expect(ops("i use claw code for this", "i use clodo code for that") ==
                ["equal 0 2 0 2", "replace 2 3 2 3", "equal 3 5 3 5", "replace 5 6 5 6"])
        #expect(ops("a b c d e f", "a x c d y f g") ==
                ["equal 0 1 0 1", "replace 1 2 1 2", "equal 2 4 2 4", "replace 4 5 4 5", "equal 5 6 5 6", "insert 6 6 6 7"])
        #expect(ops("a b x c d", "a b c d") == ["equal 0 2 0 2", "delete 2 3 2 2", "equal 3 5 2 4"])
    }

    @Test func sameRatioAsDifflib() {
        for (a, b, r) in [("zaykon", "zaykin", 0.8333), ("pets", "penzo", 0.4444), ("dog", "zaykin", 0.0),
                          ("snaphegrow", "snapgrow", 0.8889), ("claw", "clodo", 0.4444), ("soda", "penzo", 0.2222)] {
            #expect(abs(NameCheck.similarity(a, b) - r) < 0.0001)
        }
    }
}

@Suite struct NameCheckTests {
    let v = Vocabulary.parse(listText)
    var names: [String: String] { NameCheck.names(in: v, isOrdinary: ordinary) }
    // the context sentence these tests imagine
    static let sam = NameCheck.marks(for: "Sam is a nurse who writes about birds. Names and words she uses: {words}.")
    func merge(_ w: String, _ q: String, marks: [[String]] = sam) -> (text: String, swaps: [NameCheck.Swap]) {
        NameCheck.merge(whisper: w, qwen: q, names: names, marks: marks)
    }

    @Test func namesComeFromTheWordList() {
        let n = names
        for k in ["zaykin", "penzo", "snapgrow", "teodor", "upwren", "varnel", "ozarov"] { #expect(n[k] != nil, "\(k)") }
        for k in ["air", "nick", "code", "cloud", "penso", "wren"] { #expect(n[k] == nil, "\(k)") }
        #expect(n["zaykin"] == "Zaykin")
        #expect(n["clodo"] == "Clodo")      // "Clodo" is not an everyday word
    }

    @Test func writtenInFileOrderOnce() {
        #expect(v.writtenInOrder == ["Zaykin", "Penzo", "Clodo Kit", "Varnel Air", "Nick Ozarov", "SnapGrow", "Teodor", "Upwren"])
        #expect(NameCheck.context(v, template: NameCheck.defaultTemplate) == "Names and words the speaker uses: Zaykin, Penzo, Clodo Kit, Varnel Air, Nick Ozarov, SnapGrow, Teodor, Upwren.")
        #expect(NameCheck.context(v, template: "Sam writes about birds. Names and words she uses: {words}.")
                .hasPrefix("Sam writes about birds. Names and words she uses: Zaykin, Penzo,"))
    }

    @Test func swapsASoundAlikeName() {
        let r = merge("We pay 20 dollars per day for pets, right?", "We pay twenty dollars per day for Penzo right")
        #expect(r.text == "We pay 20 dollars per day for Penzo, right?")
        #expect(r.swaps == [NameCheck.Swap(heard: "pets", name: "Penzo")])
        #expect(merge("Open up the zaykon page.", "open up the Zaykin page").text == "Open up the Zaykin page.")
    }

    @Test func keepsEverythingElseCharacterForCharacter() {
        let w = "Hi Sam.\n\nOpen up the zaykon page — then call me, okay?"
        let r = merge(w, "hi sam open up the zaykin page then call me okay")
        #expect(r.text == w.replacingOccurrences(of: "zaykon", with: "Zaykin"))
    }

    @Test func capitalAtTheStartStays() {
        #expect(merge("Zaykon units are in.", "Zaykin units are in").text == "Zaykin units are in.")
        #expect(merge("Zaykon's units are in.", "Zaykin's units are in").text == "Zaykin's units are in.")
    }

    @Test func upToThreeWordsBecomeOneName() {
        #expect(merge("We use snap he grow for SMS.", "we use SnapGrow for SMS").text == "We use SnapGrow for SMS.")
        #expect(merge("We use snap he go grow for SMS.", "we use SnapGrow for SMS").swaps.isEmpty)   // four words: too long
    }

    @Test func noSwapWithoutASoundAlike() {
        #expect(merge("I walked the dog today.", "I walked the Zaykin today").swaps.isEmpty)
    }

    @Test func noSwapWhenWhisperAlreadyHasAName() {
        #expect(merge("Tell Teodor about it.", "Tell Penzo about it").swaps.isEmpty)
    }

    @Test func onlyNamesFromTheListGetThrough() {
        // Qwen's stretch has a word that isn't on the list: nothing is taken from it
        #expect(merge("Pay for pets today and that's it.", "pay for penzo soda and that's it").swaps.isEmpty)
        #expect(merge("Call me on the cell.", "call me on the phone").swaps.isEmpty)
    }

    @Test func neverTakesPunctuationAway() {
        #expect(merge("It was a day, kin to the last.", "it was a zaykin to the last").swaps.isEmpty)
    }

    @Test func contextTypedBackIsCutOff() {
        let w = "Okay thanks for the pets."
        // context first: nothing after it is used
        #expect(merge(w, "Sam is a nurse who writes about birds. Okay thanks for the Penzo.").text == w)
        #expect(merge(w, "Okay thanks for the Penzo, Zaykin, Teodor, SnapGrow, Upwren").text == w)
        // context after the speech (15 Dec, clip 391): the speech part still counts
        #expect(merge(w, "Okay, thanks for the Penzo. Sam is a nurse who writes about birds. Names and words she uses: Zaykin, Penzo, Teodor.").text
                == "Okay thanks for the Penzo.")
        #expect(merge(w, "Okay, thanks for the Penzo. Names and words the speaker uses: Zaykin, Teodor.", marks: NameCheck.marks(for: NameCheck.defaultTemplate)).text
                == "Okay thanks for the Penzo.")
        // the context's own words are never swapped in
        #expect(merge("We help nurses.", "Sam is a nurse who writes").swaps.isEmpty)
    }

    @Test func silenceAndDisagreement() {
        #expect(merge("", "Zaykin").text == "")
        #expect(merge("Sounds good.", "").text == "Sounds good.")
        #expect(merge("I will call you tomorrow about the quote for pets.", "Penzo Zaykin Teodor").text
                == "I will call you tomorrow about the quote for pets.")
    }

    @Test func spanishToo() {
        let n = NameCheck.names(in: Vocabulary.parse("Teodor\nZaykin"), isOrdinary: { _ in false })
        #expect(NameCheck.merge(whisper: "Hablé con Teo ayer, ¿viste?", qwen: "Hablé con Teodor ayer viste", names: n).text
                == "Hablé con Teodor ayer, ¿viste?")
    }

    @Test func nothingWithoutAWordList() {
        #expect(NameCheck.merge(whisper: "for pets", qwen: "for Penzo", names: [:]).swaps.isEmpty)
    }
}

@Suite struct WordFixTests {
    func plan(_ h: String, _ w: String, _ list: String = listText) -> WordFix.Plan {
        WordFix.plan(heard: h, written: w, existing: list, isOrdinary: ordinary)
    }

    @Test func everydayWordGetsOnlyTheName() {
        let p = plan("school", "Skule")
        #expect(p.lines == ["Skule"])
        #expect(p.ok)
        #expect(p.message.contains("everyday word"))
        #expect(plan("call", "CallNest").lines == ["CallNest"])
        #expect(plan("the pets", "Penzo").lines == [])           // Penzo is there; "the pets" isn't safe
        #expect(!plan("the pets", "Penzo").ok)
    }

    @Test func unusualHeardWordGetsTheSwap() {
        let p = plan("Valdorff", "Valdorf")
        #expect(p.lines == ["Valdorf", "Valdorff => Valdorf"])
        #expect(plan("Klod", "Clodo").lines == ["Clodo", "Klod => Clodo"])
        #expect(plan("up wrens", "Upwren").lines == ["up wrens => Upwren"])     // two everyday words together are unusual
        #expect(plan("cloud cot", "Clodo Kit").lines == ["cloud cot => Clodo Kit"])
    }

    @Test func nameAlreadyThereAddsOnlyTheSwap() {
        #expect(plan("Penns", "Penzo").lines == ["Penns => Penzo"])
        #expect(plan("penzo", "Penzo").lines == [])               // same word, the list already fixes capitals
        #expect(plan("", "Zebbo").lines == ["Zebbo"])
    }

    @Test func leavesHisOwnLinesAlone() {
        #expect(plan("Penso", "Penzo").lines == [])                // already there
        #expect(!plan("Penso", "Penns").ok || plan("Penso", "Penns").lines == ["Penns"])
        #expect(!plan("Penso", "Penns").lines.contains { $0.contains("=>") })   // never a second, clashing swap
        #expect(plan("Teodor", "Teo").lines == ["Teo"])           // "Teodor" is one of his names: not swapped away
    }

    @Test func refusesEmptyOrOddInput() {
        #expect(!plan("pets", "  ").ok)
        #expect(!plan("a => b", "c").ok)
        #expect(!plan("x", "# y").ok)
    }

    @Test func appendsWithoutTouchingTheFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hornero-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("vocabulary.txt")
        let original = "# mine\nZaykin\nPenso => Penzo"            // no newline at the end on purpose
        try original.write(to: f, atomically: true, encoding: .utf8)
        try WordFix.append(["Valdorf", "Valdorff => Valdorf"], to: f)
        try WordFix.append(["Zebbo"], to: f)
        let now = try String(contentsOf: f, encoding: .utf8)
        #expect(now.hasPrefix(original))
        #expect(now == original + "\n\n# Added with Fix a Word\nValdorf\nValdorff => Valdorf\nZebbo\n")
        let v = Vocabulary.load(from: f)
        #expect(v.terms == ["Zaykin", "Valdorf", "Zebbo"])
        #expect(v.apply(to: "ask valdorff") == "ask Valdorf")
    }

    @Test func everydayListReading() {
        let s = WordList.parse("# note\npets\n school \n")
        #expect(s == ["pets", "school"])
        #expect(WordList.isOrdinary("Pets", in: s))
        #expect(WordList.isOrdinary("school's", in: s))
        #expect(!WordList.isOrdinary("Skule", in: s))
    }
}

@Suite struct MiddleButtonTests {
    @Test func quickClickIsHandedBack() {
        #expect(ClickPassThrough.onRelease(.cancelQuiet, gesture: .keyPlusSpace, wasBusy: false) == .replayNow)
        #expect(ClickPassThrough.onRelease(.cancelQuiet, gesture: .doubleTap, wasBusy: false) == .replayAfter(TriggerLogic.doubleTapGap))
        #expect(ClickPassThrough.onRelease(.none, gesture: .keyPlusSpace, wasBusy: true) == .replayNow)
    }

    @Test func dictationClicksStayHornerosOwn() {
        for a in [TriggerLogic.Action.finish, .lock, .none] {
            #expect(ClickPassThrough.onRelease(a, gesture: .keyPlusSpace, wasBusy: false) == .keep)
            #expect(ClickPassThrough.onRelease(a, gesture: .doubleTap, wasBusy: false) == .keep)
        }
    }

    @Test func doubleClickStillLocksHandsFree() {
        var t = TriggerLogic(gesture: .doubleTap)
        #expect(t.down(at: 0) == .startRecording)
        let first = t.up(at: 0.08)
        #expect(ClickPassThrough.onRelease(first, gesture: .doubleTap, wasBusy: false) == .replayAfter(TriggerLogic.doubleTapGap))
        #expect(t.down(at: 0.25) == .startRecording)                // within the gap: the replay is called off
        #expect(t.up(at: 0.33) == .lock)
        #expect(t.down(at: 3) == .none)
        #expect(t.up(at: 3.1) == .finish)
    }

    @Test func holdAndSpaceForHandsFree() {
        var t = TriggerLogic(gesture: .keyPlusSpace)
        _ = t.down(at: 0)
        #expect(t.space() == .lock)
        #expect(t.up(at: 1) == .none)
        _ = t.down(at: 4)
        #expect(t.up(at: 4.1) == .finish)
    }

    @Test func keyAndSettings() {
        #expect(DictationKey.middleMouse.isMouse)
        #expect(!DictationKey.rightOption.isMouse)
        #expect(HorneroSettings().key == .rightOption)                  // the default doesn't change
        #expect(HorneroSettings().nameCheck)
        let d = UserDefaults(suiteName: "hornero.test.\(UUID().uuidString)")!
        var s = HorneroSettings()
        s.key = .middleMouse; s.nameCheck = false
        s.save(d)
        #expect(HorneroSettings.load(d) == s)
        // a settings file from before this version: name checker on, key as it was
        let old = UserDefaults(suiteName: "hornero.test.\(UUID().uuidString)")!
        old.set("rightOption", forKey: "key")
        #expect(HorneroSettings.load(old).nameCheck)
        #expect(HorneroSettings.load(old).key == .rightOption)
    }
}

@Suite struct OnePressTests {
    @Test func shortPressStartsHandsFreeAtOnce() {
        var t = TriggerLogic(gesture: .singlePress)
        #expect(t.down(at: 0) == .startRecording)
        #expect(t.up(at: 0.1) == .lock)                 // no wait for a second press
        #expect(t.mode == .locked)
        #expect(t.down(at: 5) == .none)
        #expect(t.up(at: 5.1) == .finish)               // the next press finishes
        #expect(t.mode == .idle)
    }

    @Test func holdingStillWorks() {
        var t = TriggerLogic(gesture: .singlePress)
        _ = t.down(at: 0)
        #expect(t.up(at: 0.25) == .finish)              // at the tap limit: hold to talk
        _ = t.down(at: 1)
        #expect(t.up(at: 4) == .finish)
    }

    @Test func anotherKeyStillMeansAShortcut() {
        var t = TriggerLogic(gesture: .singlePress)
        _ = t.down(at: 0)
        #expect(t.otherKey() == .cancelQuiet)            // ⌥E, Ctrl+C, Ctrl+click, Ctrl+scroll
        #expect(t.up(at: 0.1) == .none)                  // the release doesn't start anything
        #expect(t.mode == .idle)
        // and once hands-free is on, other keys are just typing
        _ = t.down(at: 2); _ = t.up(at: 2.1)
        #expect(t.otherKey() == .none)
        #expect(t.mode == .locked)
    }

    @Test func middleClicksAreNeverHandedOn() {
        for a in [TriggerLogic.Action.lock, .finish, .cancelQuiet, .none] {
            #expect(ClickPassThrough.onRelease(a, gesture: .singlePress, wasBusy: false) == .keep)
        }
        #expect(ClickPassThrough.onRelease(.none, gesture: .singlePress, wasBusy: true) == .keep)
        // the other gestures still hand back a quick click as before
        #expect(ClickPassThrough.onRelease(.cancelQuiet, gesture: .keyPlusSpace, wasBusy: false) == .replayNow)
    }

    @Test func leftControlIsItsOwnKey() {
        #expect(DictationKey.leftControl.keyCode == 59)
        #expect(DictationKey.leftControl.flagMask == 0x1)          // NX_DEVICELCTLKEYMASK
        #expect(DictationKey.rightControl.keyCode == 62)
        #expect(DictationKey.rightControl.flagMask == 0x2000)      // NX_DEVICERCTLKEYMASK
        #expect(DictationKey.leftControl.flagMask & DictationKey.rightControl.flagMask == 0)
        #expect(DictationKey.leftControl.isControl && DictationKey.rightControl.isControl)
        #expect(!DictationKey.rightOption.isControl && !DictationKey.middleMouse.isControl)
        let d = UserDefaults(suiteName: "hornero.test.\(UUID().uuidString)")!
        var s = HorneroSettings()
        s.key = .leftControl; s.handsFree = .singlePress
        s.save(d)
        #expect(HorneroSettings.load(d) == s)
        #expect(HorneroSettings().key == .rightOption)
    }
}
