import AppKit
import Testing
@testable import HorneroCore

// MARK: clean-up

@Suite struct CleanupTests {
    let none = Vocabulary()
    func clean(_ s: String, _ lang: String = "en") -> String {
        TextCleanup.process(s, vocabulary: none, options: .init(cleanup: true, language: lang))
    }

    @Test func removesFillers() {
        #expect(clean("Um, I think we should, uh, call him.") == "I think we should call him.")
        #expect(clean("So, um, I think") == "So I think")
        #expect(clean("So, um I think") == "So, I think")
        #expect(clean("it was good, uh.") == "It was good.")
        #expect(clean("hmm let me check") == "Let me check")
    }

    @Test func keepsWordsThatLookLikeFillers() {
        #expect(clean("The umbrella and the uhaul.") == "The umbrella and the uhaul.")
        #expect(clean("Uh-huh, that works.") == "Uh-huh, that works.")
        #expect(clean("Oh, ah, I see.") == "Oh, ah, I see.") // "ah" and "oh" carry meaning
    }

    @Test func removesStutterRepeats() {
        #expect(clean("I I think the the estimate is ready.") == "I think the estimate is ready.")
        #expect(clean("I, I think so.") == "I think so.")
        #expect(clean("I want I want the blue one.") == "I want the blue one.")
        #expect(clean("we we we did it") == "We did it")
    }

    @Test func keepsIntentionalRepeats() {
        #expect(clean("It was very very good.") == "It was very very good.")
        #expect(clean("He had had enough.") == "He had had enough.")
        #expect(clean("I know that that is true.") == "I know that that is true.")
        #expect(clean("No no no, not that one.") == "No no no, not that one.")
        #expect(clean("Call 5 5 5 1 2 1 2.") == "Call 5 5 5 1 2 1 2.")
    }

    @Test func spokenLineBreaks() {
        #expect(clean("Hi Sam. New paragraph. Thanks for the call.") == "Hi Sam.\n\nThanks for the call.")
        #expect(clean("first item new line second item") == "First item\nSecond item")
        #expect(clean("Hola, nuevo párrafo, gracias.", "es") == "Hola\n\nGracias.")
    }

    @Test func capitals() {
        #expect(clean("hello there. how are you? i'm fine") == "Hello there. How are you? I'm fine")
        #expect(clean("send it to example.com today") == "Send it to example.com today")
        #expect(clean("it costs 3.5 dollars") == "It costs 3.5 dollars")
        #expect(clean("¿vive en houston? sí.", "es") == "¿Vive en houston? Sí.")
    }

    @Test func spanishFillersOnlyInSpanish() {
        #expect(clean("Eh, no sé.", "es") == "No sé.")
        #expect(clean("Eh, what?", "en") == "Eh, what?")
    }

    @Test func tidiesSpacing() {
        #expect(clean("Hello , world .  Next") == "Hello, world. Next")
        #expect(clean(", and then we left") == "And then we left")
    }

    @Test func neverRewords() {
        let s = "Great, these motion graphics look fantastic. The first thing I'd like to do is I'd like to iterate."
        #expect(clean(s) == s)
    }

    @Test func cleanupOffKeepsText() {
        let raw = "um so i i think, new line"
        #expect(TextCleanup.process(raw, vocabulary: none, options: .init(cleanup: false)) == raw)
    }

    @Test func wordCount() {
        #expect(TextCleanup.wordCount("Hi Sam.\n\nThanks for the call, it's 3.5 hours.") == 10)
        #expect(TextCleanup.wordCount("") == 0)
    }
}

// MARK: word list

@Suite struct VocabularyTests {
    @Test func parsesTermsCorrectionsAndNotes() {
        let v = Vocabulary.parse("# note\nZaykin\n\ncloud kit => Clodo Kit\n  API  \nzaykin\n")
        #expect(v.terms == ["Zaykin", "API"])
        #expect(v.corrections == [.init(heard: "cloud kit", written: "Clodo Kit")])
        #expect(v.hintTerms == ["Zaykin", "API", "Clodo Kit"])
    }

    @Test func appliesCorrectionsWholeWordsOnly() {
        let v = Vocabulary.parse("cloud kit => Clodo Kit\nup wren => Upwren")
        #expect(v.apply(to: "Open cloud kit and Cloud Kit.") == "Open Clodo Kit and Clodo Kit.")
        #expect(v.apply(to: "cloud codes stay") == "cloud codes stay")
        #expect(v.apply(to: "the up-wren funnel") == "the Upwren funnel")
    }

    @Test func fixesTermCapitals() {
        let v = Vocabulary.parse("API\nPaperTrail\nHomeBase Pro\nKings of Tea")
        #expect(v.apply(to: "the api quote in papertrail from homebase pro for kings of tea")
                == "the API quote in PaperTrail from HomeBase Pro for Kings of Tea")
        #expect(v.apply(to: "APIs") == "APIs") // not a whole word, untouched
    }

    @Test func correctionCanDeleteAWord() {
        let v = Vocabulary.parse("basically =>")
        #expect(v.apply(to: "it is basically done") == "it is done")
    }

    @Test func starterListIsOnlyExamplesInNotes() {
        let v = Vocabulary.parse(DefaultVocabulary.starter)
        #expect(v.terms.isEmpty && v.corrections.isEmpty)         // a new user starts with an empty list
        #expect(DefaultVocabulary.starter.contains("=>"))         // and sees how to write a fix
    }

    @Test func pipelineUsesListEvenWithCleanupOff() {
        let v = Vocabulary.parse("cloud kit => Clodo Kit")
        #expect(TextCleanup.process("open cloud kit", vocabulary: v, options: .init(cleanup: false)) == "open Clodo Kit")
        #expect(TextCleanup.process("open cloud kit. then api", vocabulary: Vocabulary.parse("cloud kit => Clodo Kit\nAPI"), options: .init()) == "Open Clodo Kit. Then API")
    }
}

// MARK: clipboard restore (private named pasteboards only, never the general one)

@Suite(.serialized) struct ClipboardTests {
    func scratch() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("hornero.test.\(UUID().uuidString)"))
    }

    @Test func restoresEveryItemAndType() {
        let pb = scratch()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let a = NSPasteboardItem()
        a.setString("plain", forType: .string)
        a.setData(Data("{\\rtf1 rich}".utf8), forType: .rtf)
        a.setData(Data([1, 2, 3, 255]), forType: NSPasteboard.PasteboardType("com.example.custom"))
        let b = NSPasteboardItem()
        b.setString("second item", forType: .string)
        b.setData(Data("https://example.com".utf8), forType: .URL)
        #expect(pb.writeObjects([a, b]))

        let swap = ClipboardSwap(pasteboard: pb)
        #expect(swap.put("dictated text"))
        #expect(pb.string(forType: .string) == "dictated text")
        #expect(pb.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) == true)
        #expect(swap.restore())

        let items = pb.pasteboardItems ?? []
        #expect(items.count == 2)
        #expect(items[0].string(forType: .string) == "plain")
        #expect(items[0].data(forType: .rtf) == Data("{\\rtf1 rich}".utf8))
        #expect(items[0].data(forType: NSPasteboard.PasteboardType("com.example.custom")) == Data([1, 2, 3, 255]))
        #expect(items[1].string(forType: .string) == "second item")
        #expect(items[1].data(forType: .URL) == Data("https://example.com".utf8))
        #expect(!(pb.types ?? []).contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")))
    }

    @Test func restoresAnEmptyClipboardAsEmpty() {
        let pb = scratch()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let swap = ClipboardSwap(pasteboard: pb)
        #expect(swap.put("x"))
        #expect(swap.restore())
        #expect((pb.pasteboardItems ?? []).isEmpty)
    }

    @Test func doesNotOverwriteANewCopy() {
        let pb = scratch()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("old", forType: .string)
        let swap = ClipboardSwap(pasteboard: pb)
        #expect(swap.put("dictated"))
        // you copy something in the half second before the restore
        pb.clearContents()
        pb.setString("his new copy", forType: .string)
        #expect(swap.restore() == false)
        #expect(pb.string(forType: .string) == "his new copy")
    }

    @Test func restoreRunsOnlyOnce() {
        let pb = scratch()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("old", forType: .string)
        let swap = ClipboardSwap(pasteboard: pb)
        _ = swap.put("new")
        #expect(swap.restore())
        #expect(swap.restore() == false)
        #expect(pb.string(forType: .string) == "old")
    }
}

// MARK: key logic

@Suite struct TriggerTests {
    @Test func holdThenRelease() {
        var t = TriggerLogic()
        #expect(t.down(at: 0) == .startRecording)
        #expect(t.up(at: 2.0) == .finish)
        #expect(t.mode == .idle)
    }

    @Test func singleTapCancelsQuietly() {
        var t = TriggerLogic()
        #expect(t.down(at: 0) == .startRecording)
        #expect(t.up(at: 0.1) == .cancelQuiet)
    }

    @Test func doubleTapLocksAndNextTapFinishes() {
        var t = TriggerLogic(gesture: .doubleTap)
        _ = t.down(at: 0); #expect(t.up(at: 0.1) == .cancelQuiet)
        #expect(t.down(at: 0.3) == .startRecording)
        #expect(t.up(at: 0.4) == .lock)
        #expect(t.mode == .locked)
        #expect(t.down(at: 9.0) == .none)
        #expect(t.up(at: 9.1) == .finish)
    }

    @Test func slowSecondTapIsNotADoubleTap() {
        var t = TriggerLogic(gesture: .doubleTap)
        _ = t.down(at: 0); _ = t.up(at: 0.1)
        _ = t.down(at: 1.0)
        #expect(t.up(at: 1.1) == .cancelQuiet)
    }

    @Test func otherKeyWhileHoldingIsAShortcut() {
        var t = TriggerLogic()
        _ = t.down(at: 0)
        #expect(t.otherKey() == .cancelQuiet)
        #expect(t.up(at: 1) == .none)
    }

    @Test func doubleTapDoesNothingInSpaceMode() {
        var t = TriggerLogic(gesture: .keyPlusSpace)
        _ = t.down(at: 0); _ = t.up(at: 0.1)
        _ = t.down(at: 0.3)
        #expect(t.up(at: 0.4) == .cancelQuiet)
    }

    @Test func keyPlusSpaceLocksAndNextTapFinishes() {
        var t = TriggerLogic()
        #expect(t.gesture == .keyPlusSpace)
        #expect(t.down(at: 0) == .startRecording)
        #expect(t.space() == .lock)
        #expect(t.up(at: 0.8) == .none)      // letting go keeps listening
        #expect(t.mode == .locked)
        #expect(t.space() == .none)          // Space is his again once locked
        #expect(t.down(at: 20) == .none)
        #expect(t.up(at: 20.1) == .finish)
    }

    @Test func spaceWhenIdleIsIgnored() {
        var t = TriggerLogic()
        #expect(t.space() == .none)
        #expect(t.mode == .idle)
    }

    @Test func otherKeysDoNotStopHandsFree() {
        var t = TriggerLogic(gesture: .doubleTap)
        _ = t.down(at: 0); _ = t.up(at: 0.1); _ = t.down(at: 0.3); _ = t.up(at: 0.4)
        #expect(t.otherKey() == .none)
        #expect(t.mode == .locked)
    }
}

// MARK: live text, history, settings

@Suite struct MiscTests {
    @Test func liveTextSplit() {
        let (s, f) = LiveText.split(previous: "Can you send Penzo the", current: "Can you send Penzo the new Zaykin")
        #expect(s == "Can you send Penzo the")
        #expect(f == "new Zaykin")
        // no new words yet: the last word may still be growing, so it stays fresh
        let (s2, f2) = LiveText.split(previous: "send the estim", current: "send the estim")
        #expect(s2 == "send the")
        #expect(f2 == "estim")
    }

    @Test func historyKeepsLast200NewestFirst() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hornero-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let h = HistoryStore(url: url)
        for i in 0..<205 { h.add(HistoryEntry(text: "n\(i)", words: 1, app: nil, seconds: 1, language: "en")) }
        #expect(h.entries.count == 200)
        #expect(h.entries.first?.text == "n204")
        let again = HistoryStore(url: url)
        #expect(again.entries.count == 200)
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        again.clear()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func settingsRoundTrip() {
        let d = UserDefaults(suiteName: "hornero.test.\(UUID().uuidString)")!
        var s = HorneroSettings()
        #expect(s.key == .rightOption)
        #expect(s.handsFree == .keyPlusSpace)
        s.key = .rightCommand; s.handsFree = .doubleTap; s.language = .spanish; s.cleanup = false; s.history = false; s.sound = false; s.microphoneUID = "abc"
        s.save(d)
        #expect(HorneroSettings.load(d) == s)
    }
}

@Suite struct SpacingTests {
    @Test func secondDictationGetsASpace() {
        #expect(Spacing.needsSpace(before: ".", text: "Looks good"))
        #expect(Spacing.needsSpace(before: "?", text: "Also, this"))
        #expect(Spacing.needsSpace(before: "a", text: "word"))
    }
    @Test func noSpaceWhereItWouldBeWrong() {
        #expect(!Spacing.needsSpace(before: nil, text: "Start"))
        #expect(!Spacing.needsSpace(before: " ", text: "word"))
        #expect(!Spacing.needsSpace(before: "\n", text: "word"))
        #expect(!Spacing.needsSpace(before: "(", text: "word"))
        #expect(!Spacing.needsSpace(before: "a", text: ", and"))
        #expect(!Spacing.needsSpace(before: "a", text: "\n\nNext"))
    }
    @Test func readsTheCharacterLeftOfTheCursor() {
        #expect(Spacing.character(before: 0, in: "abc") == nil)
        #expect(Spacing.character(before: 2, in: "abc") == "b")
        #expect(Spacing.character(before: 3, in: "a😀") == "😀")
        #expect(Spacing.character(before: 9, in: "abc") == nil)
    }
}

@Suite struct LoopTests {
    let one = "No limit there. And then use the browser to make the submission."
    @Test func trimsAStuckPhrase() {
        let stuck = one + String(repeating: " And then use the browser to make the submission.", count: 8) + " Thanks, all good."
        #expect(Loops.isStuck(stuck))
        #expect(Loops.collapse(stuck) == one + " Thanks, all good.")
    }
    @Test func leavesNormalSpeechAlone() {
        for t in [one, "No no no no, that is not it.", "Do this, do this, and then do that one more time for me."] {
            #expect(!Loops.isStuck(t)); #expect(Loops.collapse(t) == t)
        }
    }
}

@Suite struct TwoReadingsTests {
    let quick = "Need a new bike for the summer? The shop on the corner lets you try one for free. Most people wait until the first sunny day."
    @Test func usesTheCarefulReadingWhenItAgrees() {
        #expect(Loops.prefer("Need a new bike for the summer? The shop on the corner lets you try one, for free. Most people wait until the first sunny day", over: quick))
    }
    @Test func keepsTheQuickReadingWhenTheCarefulOneLostWords() {
        #expect(!Loops.prefer("GA-1 GA-1 GA-1 GA-1 GA-1 GA-1 Yes.", over: quick))
        #expect(!Loops.prefer("Need a new bike for the summer?", over: quick))
        #expect(!Loops.prefer("", over: quick))
    }
    @Test func aFewRepeatsAreNotStuck() { #expect(!Loops.isStuck("No no no no, that's very very good.")) }
}
