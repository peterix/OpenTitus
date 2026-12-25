<div align="center">

# OpenTitus

![Game title screen](/docs/title.jpg)

A modernized version of the game engine behind the DOS versions of Titus the Fox and Moktar.

The aim is to clean up the codebase, fix bugs, and make the game playable on modern systems. The difficulty or design decisions of the original are not sacred. If there's a way to make the game more playable or enjoyable, then let it be so.

For the authentic (brutal) experience, the game can be played in DOSBox.

[![Build & Test](https://github.com/peterix/OpenTitus/actions/workflows/test_on_push.yml/badge.svg?branch=master&event=push)](https://github.com/peterix/OpenTitus/actions/workflows/test_on_push.yml)

---

</div>

## License
OpenTitus is released under the Gnu GPL version 3 or (at your option) any later version of the license, and it is released "as is"; without any warranty.

## Building:
You need:
* [zig 0.16.0](https://ziglang.org/download/#release-0.16.0)

This should get things built and ready for testing/use:
```
zig build
```

## Running:
You need the original game files to make use of OpenTitus. OpenTitus parses the original files. It works with both Titus the Fox and Moktar.

* Build and install using `make release`. The files go into `zig-out`.
* Place the original game files in `zig-out/MOKTAR` and/or `zig-out/TITUS` folders.
* Optionally, for the Amiga music and sound effects, copy the files from the Amiga version of the game into an `AMIGA` subfolder, like `zig-out/TITUS/AMIGA`. The music needs the `.pat` files and the instrument samples (`kiki`, `cristelle`, ...), the sound effects need `ressort`, `ballon`, `tirperso`, `coup` and `fox` (Titus) or `lagaf` (Moktar).
* Run `opentitus` inside the `zig-out` folder. Started from elsewhere, it looks for the game files next to itself.
* On macOS, build with `make release_macos` (needs Xcode or its command line tools). The release builds aren't signed, so the first time, open `opentitus` with right click → Open, or remove the quarantine flag with `xattr -dr com.apple.quarantine OpenTitus`.

With both games installed, `opentitus --game titus` or `opentitus --game moktar` skips the game selection. You can also jump directly into a saved JSON state with `opentitus --state <file>` or `opentitus --state clipboard` without modifying your main progress file.

Exiting during gameplay saves the exact game state so `CONTINUE` on the main menu resumes right where you left off. When `Cheats` is enabled in Options (or `settings.json`), you can also use `F5`/`F9` to save and load slots (`F6`/`F7` to switch slots 1–9), `Ctrl+C`/`Ctrl+V` to copy and paste states via the clipboard, or the **Save States** submenu in the pause menu.

You can get the game files from:

* Your old floppy disks!
* Steam
    * https://store.steampowered.com/app/711230/Titus_the_Fox/
* GOG:
    * https://www.gog.com/en/game/titus_the_fox_to_marrakech_and_back
* Epic Games:
    * https://store.epicgames.com/sv/p/titus-the-fox-150ecc

Please do not upload the original game files to the git server, as they are proprietary!

## Checking changes to the game logic:
The game has no randomness, so the game logic can be checked with a deterministic replay. It plays every level with scripted input and prints fingerprints of the whole game state. If the fingerprints are the same before and after a change, the game behaves exactly the same.

```
zig build replay > before.txt
zig build replay > after.txt
diff before.txt after.txt
```

It needs the game files in `zig-out` (see above), runs without a window or audio, and doesn't touch your settings or saved progress. `zig build replay -- 500 --game moktar` replays Moktar with 500 frames per level instead of the default 3000. See `src/replay.zig` for details.

Enjoy!
