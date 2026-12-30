# GalliMeter

A Sortie run tracker for Windower 4. While you run, a window in the game's own style shows
your gallimaufry gain, a board of all eight sectors (boss fought or killed, coffers opened,
roaming NMs) and your tracked drops with their item icons. Kill times (splits) are a command
away. Every run is saved to history and as a readable report.

**Author:** Valdimar @ Phoenix  **Version:** 2.2  **Commands:** `//galli`, `//gallimeter`

If the window ever looks wrong, `//galli ui` says what nui is doing and `//galli ui text` switches
to the plain text box.

## Install

1. Download this repository (**Code > Download ZIP** on GitHub) and put its files in
   `Windower4/addons/GalliMeter/`, so that `GalliMeter.lua` is directly inside that folder. If you
   had an older GalliMeter, keep your old `data/` folder: it holds your settings and history.
2. In game: `//lua load GalliMeter`. To load it every time, add `lua load GalliMeter` to
   `Windower4/scripts/init.txt`.

The DLL that draws the window, `libs/_gallimeter.dll`, comes ready to use. Updating while the
addon is loaded: unload it first (`//lua unload GalliMeter`), because the game locks a loaded DLL.

## Update check

A few seconds after you log in, GalliMeter checks GitHub once and says in chat what it found:
up to date, **UPDATE AVAILABLE** (in a different colour), newer than GitHub (not released yet), or
couldn't check. It reads the version from `GalliMeter.lua` on this repository's `main` branch; the
game can pause for a moment while it waits (at most 3 seconds). That download is GalliMeter's only
web request. `//lua reload GalliMeter` checks again.

## Building the DLL yourself

You don't need to: `libs/_gallimeter.dll` is included. To build it from source (after changing
`plugin/`, or to check it): the window is drawn with [nui](https://github.com/jintawk/nui), a C++
library compiled into this addon's own DLL: no installer, nothing shared with other addons. The
source is in `plugin/`: `GalliMeterModule.cpp` plus `plugin/nui/`, an unchanged copy of nui 1.3.1.

You need MinGW-w64 for **32-bit** Windows (the game is 32-bit).

**Windows (MSYS2):**

1. Install MSYS2 from [msys2.org](https://www.msys2.org/) (skip if you already have it).
2. Open **MSYS2 MINGW32** from the Start menu and run `pacman -S mingw-w64-i686-gcc` (once).
3. Unload the addon if it's loaded (`//lua unload GalliMeter`): the game locks a loaded DLL.
4. Double-click `plugin/build.bat`, or in the MSYS2 MINGW32 window run
   `sh /c/path/to/Windower4/addons/GalliMeter/plugin/build.sh`.
   (`build.bat` looks for MSYS2 in `C:\msys64`; set `MSYS2_ROOT` if it's elsewhere.)

**Linux or WSL:** `sudo apt install g++-mingw-w64-i686`, then `sh plugin/build.sh`.

It prints `built ../libs/_gallimeter.dll` (about 630 KB). The name matters: a DLL built for
another nui addon won't load here.

**Without the DLL** the addon still works: the run is shown in a plain text box with the same
information, and chat says the DLL is missing.

## The run window

From top to bottom:

- **Run time and current total**, then **this run's gain** in the game's serif.
- **INVENTORY FULL** in a red bar when your bags are full (also shown outside Sortie).
- **SECTORS:** one cell per sector, top floor (A-D) then basement (E-H). The boss name turns
  green when it's killed and amber while you're fighting it. Under it: coffers opened
  (`Box 3/8`, with a gauge) and roaming NM kills (`NM x2`). When both don't fit, the coffers
  shorten to `3/8`, and if it's still tight the NM count moves up beside the boss name, so the
  two never overlap. The window widens itself if needed so every boss name fits in full.
  The line above the board shows the #? mystery coffers on each floor.
- **Aminon** (2.2) has a slim row under the basement: green with the time into the run it was killed
  (`killed at 41m 20s`), amber while you're fighting it, `not fought` until then. Its kill is in
  `//galli splits` and the reports like any boss's.
- A boss's cell turns amber from the first time it acts or is acted on, and green at the kill
  (from the "defeats" / "falls to the ground" line, or `//galli kill`, below). Fight times are in
  `//galli splits` and the reports; the window has no separate fight block (removed in 1.0 for a
  cleaner overview). GalliMeter doesn't track damage (it did up to 0.7).
- **DROPS:** tracked drops (Ra'Kaznar Sapphire, Old Case, Old Case +1, Starstone and the prime
  ores) with their item icons and counts.
- **Footer:** your last run's gain and your 7-day average.

How it behaves:

- **Drag it** with the left mouse button anywhere on it. The spot is saved. Clicks on the
  window don't reach the game.
- The **-** / **+** button in the top-right corner lights up while the mouse is over it (1.8): a soft
  box behind it, and the symbol turns from gold to white.
- **Minimize** with the **-** in the top-right corner, or `//galli min`, for a small overview
  (1.6; per sector 1.7; vertical 1.9):

  ```
  +12,862
  A 6/8 | B 5/8
  C 3/8 | D 2/8
  -------------
  E 1/4 | F 1/4
  G -   | H -
  Aminon
  ```

  The run's gain, then the top floor (A-D) above the line and the basement (E-H) below it. A
  sector's letter is green once its boss is killed and grey until then; next to it, the coffers
  opened there out of those its status report counted, green once they're all open, or `-` until a
  report for that sector has come in. **Aminon** (2.2) is green once killed, amber while fought, grey
  until then. The INVENTORY FULL bar still shows when your bags are full. It
  keeps the same size for the whole run. **+** brings the full window back. (Game-style window only;
  the plain text box has no minimized view.)
- **Each view keeps its own spot** (1.9): drag the full window and the minimized one anywhere, and
  each opens where you last left it (`pos` and `min_pos` under `window` in `data/settings.xml`). The
  first time, the minimized one opens where the full window is.
- It opens when you enter Sortie and closes when you leave (`//galli autoshow` turns the
  automatic opening off; `//galli show` / `hide` by hand). It hides while you zone (until 3
  seconds after the next zone loads) and during cutscenes.
- It follows the window style you picked in the game's config menu, and is drawn above the
  game's own menus.
- **Size:** by default it's the same size as the game's own windows, so on a 4K screen with a
  1920-wide UI it's twice as big. `//galli scale` changes that, `//galli width` its width.
- **Test mode:** `//galli test` plays a made-up run in the window, so you can place, size and check it
  without doing Sortie. The run clock counts up, gallimaufry comes in, coffers open, boss fights
  start (amber) and end in kills (green), roaming NMs die (one twice), drops show up with
  their icons, and the INVENTORY FULL bar comes on for a few seconds (`//galli splits` lists its kills). It loops every
  5 minutes; `//galli test` again stops it, and it stops by itself after 10 minutes. It works in the
  plain text box too. Your real run, if you're in one, keeps being tracked underneath and comes back
  when the test stops.
- `//galli hudexample` shows a still example instead (it stops the test).
- Text is ASCII only (the game font has no other characters).
- Running another nui addon at the same time is fine: they share one hook and one copy of the
  game's art.

| Command | Does |
| --- | --- |
| `//galli ui` | How the window is drawn now (nui or text box), and nui's status line |
| `//galli ui text` | Use the plain text box from now on (reloads) |
| `//galli ui nui` | Back to the game-style window (reloads) |
| `//galli scale [ui\|one\|<n>]` | `ui` (default) like the game's own windows, `one` 1:1 screen pixels, or a number from 0.5 to 4 |
| `//galli width <280-800>` | Width of the window (default 400) |
| `//galli min` | Minimize or restore the window |
| `//galli test [on\|off]` | Play a made-up run in the window (loops every 5 minutes, stops after 10) |
| `//galli lock` / `unlock` | Stop the window being dragged / allow it again (saved) |

Window settings are in `data/settings.xml` under `window` (including `hide_in_cutscene`). The
plain text box keeps its own settings under `hud`, and `//galli move` only applies to it.

## Nexus

GalliMeter carries `nexus_client.lua`, so when **Nexus** (the manager for the nui addons) is loaded it reports in by
itself: Nexus decides which window is drawn on top where two overlap (the lower one, so its frame title isn't covered),
and its panel can show, hide, lock and unlock GalliMeter (`//galli show` / `hide` / `lock` / `unlock`). Nothing is sent
anywhere while Nexus isn't loaded, and the text-box mode isn't affected. See Nexus's README. **Keep the Nexus lines**
(marked 0.6 in `GalliMeter.lua`) and the file `nexus_client.lua` when changing GalliMeter.

## Reloading, logging out or disconnecting mid-run

Reloading GalliMeter in the middle of a Sortie run (`//lua r gallimeter`, after an update for
example) keeps it **one run**. So does logging out or disconnecting (2.2), and the game closing.
The run in progress is kept in `data/inprogress_<character>.lua` when the addon unloads or you log
out, and every 30 seconds during a run, so a game crash loses at most that much.

- **Loaded again in Sortie within 30 minutes:** the run continues, with its start time,
  coffers, kills, drops and gain, and chat says `picked up your run from before the reload` (or
  `before you logged out`, or `before the game closed`).
- **Logged out or disconnected (2.2):** the run is kept, not saved as finished. If you log back in
  outside Sortie, chat says the run is kept and for how long; go back into Sortie within 30
  minutes of logging out and it carries on as the same run. After that it's saved as a finished
  run (ended by `logout`). The same goes for a run kept by the 30-second save when the game closed
  without GalliMeter unloading (ended by `game closed`).
  Gallimaufry gained while it was unloaded is recovered from the running total on the next gain
  line. Coffers opened and kills while it was unloaded aren't seen (a sector's coffers come back
  with its next status report line).
- **A run already split by a reload** (by a version before 1.2, or loaded too late) is joined
  back together (1.4): when a run starts in Sortie less than 30 minutes after the last saved run
  ended because GalliMeter was unloaded, the two are combined into one, and chat says `joined this
  run with the part saved at ...`. Gain, drops and roaming NM kills are added, coffers and bosses
  combined, kill times put on one clock, and the earlier part's history entry and report file
  removed, so it's saved as one run with one report.
- **Never joined:** a kept run that was saved because you'd already left Sortie when GalliMeter
  loaded again (other than after a logout or the game closing, above), a run ended by zoning out,
  and anything more than 30 minutes apart. Those stay separate runs.
- The kept file is removed as soon as a run is saved or a new one starts.

## Marking a boss dead by hand

If GalliMeter missed a kill (its "defeats" / "falls to the ground" line never reached your chat,
or the addon wasn't loaded at the time), mark it yourself during the run:

- `//galli kill <sector or boss>`: `//galli kill A`, `//galli kill ghatjot`, or the start of a
  name, `//galli kill trib`. Aminon is `//galli kill aminon` (or `am`). The cell turns green and the kill is added to `//galli splits` and the
  run's report, marked `(marked by hand)` and timed to when you typed it.
- **Its gallimaufry is added to the run** (1.5): 2,000 for a ground-floor boss (A-D), 10,000 for a
  basement boss (E-H), from BG Wiki. Nothing is added for Aminon: no fixed reward for him is
  known. But only if chat didn't already count it: when the kill line
  was missed but the reward line came in, GalliMeter has that gain already, and chat says `its
  2,000 gallimaufry was already counted from chat` instead of adding it twice. (GalliMeter notes
  every gain of exactly 2,000 or 10,000 that no seen kill claimed, for this.)
- `//galli unkill <sector or boss>` undoes one marked by mistake (from chat or by hand). Its split
  goes; if its fight was seen starting, the cell goes back to amber. Gallimaufry that `//galli
  kill` added is taken back off; a reward that really came in from chat stays (it's real).
- `//galli kill` alone lists the bosses killed so far this run. Both only work in Sortie.

## Run history and reports

- `//galli report [count]` / `//galli report detail [count]`: the current run (in Sortie) or
  your saved runs in chat.
- `//galli runs [count|all]` lists the report files for this character; `//galli view [n]`
  prints one in chat. Every finished run is written to
  `data/runs/<character>/YYYY-MM-DD_HH-MM-SS_gain-<amount>.txt`, and these are never trimmed.
- `//galli splits [n]`: the kill times in chat (moved out of the window in 1.1). Each boss and
  roaming NM kill with the time since the run started, and for bosses how long the fight took:
  `1m 40s  A Ghatjot  (fight 1m 35s)`. No number: the run in progress (or the test run), else your
  last saved run; a number picks a saved run, as in `//galli report` (1 = newest).
- `//galli recalc` (in Sortie): checks the run's gallimaufry against the game's real total and
  corrects it. It asks the game for your total (the same request the Currencies 2 menu makes),
  then shows side by side:
  - **Real gain:** that total minus what you had when the run started.
  - **Tracked gain:** what GalliMeter counted, and the correction (`9,000 too many`, `1,000
    missed`).
  - **From events:** what the run's tracked events add up to: bosses (2,000 / 10,000), roaming
    NMs (their base reward) and boxes opened (at least 100 each). Only a floor: every enemy also
    gives gallimaufry, and the coffer report doesn't say which kind of box was opened.

  Then the run's gain is set to the real figure. The game is asked at most once a minute; a reading
  from the last minute (including one from opening Currencies 2 yourself) is used without asking
  again. If no total has come in yet this run, the run's starting total is worked out from the
  reading instead, and the gain follows the game's total from then on.
- **Checked against the game at the end (2.2):** when you leave Sortie, GalliMeter asks the game
  for your gallimaufry total once the next zone has loaded (the same request as `//galli recalc`),
  and if the saved run's gain is off it's corrected in the history and the report file (renamed to
  the new gain), and chat says by how much: `+3,300, not +2,300 (1,000 missed)`. Nothing is said
  when they match. A reward `//galli kill` added for a boss killed before GalliMeter saw any total
  is kept. If no total was known for the run, it's read from the game a few seconds after you
  enter Sortie, so this works with chat filters that show only `received 300 gallimaufry` too.
- **Lines counted twice (2.2):** a gain line with no total that shows up twice is taken back off
  when the next total comes in (the next full line, or the game's total at the end of the run).
- `//galli timeline [target]`: estimated days to your next Prime milestone (or a target).
- `//galli import [name|all]`: rebuild history from Windower chat logs.
- `//galli endrun`, `//galli reset`, `//galli clear_runs`.

## Credits

- Drawing: [nui](https://github.com/jintawk/nui) by jintawk (BSD 3-Clause, see
  `plugin/NUI-LICENSE`). The art it draws is read from your own game install; none of it ships
  with the addon.
- GalliMeter by Valdimar @ Phoenix.
