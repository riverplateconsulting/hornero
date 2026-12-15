# Hornero

Hold a key, talk, let go: your words are typed wherever your cursor is. Hornero is a small dictation app for the Mac menu bar. Everything happens on your Mac. No audio or text leaves it, no account is needed, and no audio is saved.

The little bird is a hornero, the South American ovenbird that builds oven-shaped mud nests. It lands on the card when you start, sings along while you talk, carries mud while it writes, and stands by its finished oven with your word count when the text is in.

![Hornero listening](docs/listening.png)

![Hornero done](docs/done.png)

## What you need

- A Mac with Apple silicon (M1 or later) and macOS 26 or later.
- About 3 GB of free disk space while it builds (the finished app is about 560 MB).
- An internet connection for the setup only. After that Hornero works offline.

## Install

1. Download this repository: the green **Code** button, then **Download ZIP**, and double-click the ZIP to unpack it. (Or `git clone` it if you know how.)
2. Open **Terminal** (in Applications › Utilities), type `cd ` with a space after it, drag the unpacked folder onto the Terminal window, and press Return.
3. Type `./setup.sh` and press Return. If your Mac asks to install the **Command Line Tools**, click Install, wait for it to finish, and run `./setup.sh` again. Setup downloads the speech engine and the speech model (about 600 MB, checked against known checksums), builds Hornero and puts it in your Applications folder (the one inside your home folder). It takes a few minutes.
4. Open **Hornero** from that Applications folder. A bird appears in the menu bar.

Because you built it yourself on your own Mac, macOS opens it without the "unidentified developer" warning.

## The two permissions

The first time, a window asks for two things:

- **Microphone**: click **Allow Microphone**, then **OK**. Hornero only listens while you hold the key.
- **Accessibility**: click **Open Accessibility Settings** and switch **Hornero** on in the list. This lets it notice the key and paste the text where your cursor is.

When both have a green tick you're set. It doesn't need Input Monitoring.

## Talk

- **Hold Right Option ⌥, talk, let go.** About half a second later your words are pasted at the cursor.
- **Hands-free:** hold Right Option and tap Space, then let go. It keeps listening until you tap Right Option again.
- **Esc** cancels.
- Say **"new line"** or **"new paragraph"** for line breaks. It writes English or Spanish.
- It tidies capitals and punctuation and drops "um" and "uh". It never rewords anything.
- In **Settings** you can pick another key (Right Command, Right or Left Control, Fn, or the middle mouse button), another way to go hands-free (double-tap, or one press to start and one to stop), the language and the microphone, and switch on **Open at login**.
- **History** keeps your last 200 dictations as text, on your Mac only. You can switch it off.

## Your word list

Names and unusual words are where speech models slip. Menu bar bird › **Edit Word List…** opens a plain text file:

```
Kubernetes                       one name or word per line, spelled how you want it
cube or netties => Kubernetes    what it hears => what to write
```

Save it and Hornero uses it from the next dictation. **Fix a Word…** in the same menu does this for you: type what it heard and what it should be. If what it heard is an everyday word, it only adds the name, so it never starts changing that word everywhere.

## Everything stays on your Mac

The speech model ([Whisper](https://github.com/openai/whisper) large-v3-turbo) runs on your Mac's own chip through [whisper.cpp](https://github.com/ggml-org/whisper.cpp). Hornero never connects to the internet. Your word list and history are private files in your user folder.

## Remove it

1. In Settings, switch off **Open at login**. Then menu bar bird › **Quit Hornero**.
2. Move these to the Trash: **Hornero.app** (in the Applications folder in your home folder), the folder `~/Library/Application Support/Hornero` (word list and history), and `~/Library/Preferences/local.hornero.dictation.plist`.
3. In System Settings › Privacy & Security, remove Hornero from **Accessibility** and **Microphone** (select it, then click −).

## For developers

- Swift 6 with the Command Line Tools, no Xcode. `./setup.sh` fetches `vendor/whisper.xcframework` (whisper.cpp b5907, macOS slice) and `models/ggml-large-v3-turbo-q5_0.bin`, then runs `./build.sh`. `./build.sh --test` also runs the unit tests (`Tests/`).
- `Sources/HorneroCore` is the plain logic (clean-up, word list, Fix a Word, the key and hands-free rules, settings) and is unit-tested. `Sources/Hornero` is the app: menu bar, microphone, whisper.cpp, the card, the windows.
- The app is signed ad hoc with the fixed identifier `local.hornero.dictation`, so a rebuild keeps its permissions.
- Test modes, with no microphone, keyboard or permission prompts: `Hornero --transcribe file.wav [--lang en|es|auto] [--live]`, `Hornero --render dir/` (every card state as PNG), `Hornero --render-windows dir/`.
- The bird is pixel art in `Sources/Hornero/SpriteData.swift`, made by `tools/make_sprites.py`.
- `Resources/everyday-words.txt` is made by the build from the model's own vocabulary (`Hornero --everyday`). "Everyday word" in Fix a Word means "on this list".
- An optional second model, the name checker, is in the code but not in this repository: its switch only appears in Settings when it's set up on the Mac.

## Licence

Hornero is under the MIT licence: see [LICENSE](LICENSE). whisper.cpp, the Whisper model and the two fonts keep their own licences, listed in [LICENSES.md](LICENSES.md).
