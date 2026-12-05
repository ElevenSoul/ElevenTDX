# Eleven

A HUD for Tower Defense X: your towers with live stats, auto-replace for towers that die, automatic abilities, and a small status card while the window is hidden.

## Load it

Run this in your executor while in TDX:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/ElevenSoul/ElevenTDX/main/Eleven.lua"))()
```

It always loads the newest version. Right after an update, GitHub can serve the old copy for a few minutes. Press **RightShift** to show or hide the window and **End** to unload Eleven. Your settings are saved in `Eleven.json` in your executor's workspace folder, so updates don't reset them.

## Changelog

Versions are `major.minor.patch`, with `-alpha` or `-beta` while Eleven isn't stable yet. The number shown in Settings → About and at the top of a Copy Report is the `VERSION` line near the top of `Eleven.lua`.

- **alpha**: every feature is written, but it hasn't been proven in real matches. Expect things to be detected wrong.
- **beta**: it has run in real matches and mostly works; only bug fixes left before 1.0.
- **1.0**: stable.

### 0.7.0-alpha
Auto-replace that places every tower it should, re-upgrades to exactly the old level, and costs far less to run. Checked in a live match on wave 80.

**Fixed**
- **Replacements refused as "spot blocked":** Eleven worked out where to place a tower from the bottom of the dead tower's model, which often sat 0.2–0.5 studs under the ground, so the game refused it. It now uses the game's own ground height, and the exact spot you clicked when it saw you place it. After the fix, 8 waiting towers were placed within a second.
- **Forgotten replacements:** a refused spot no longer drops the tower from the waiting list. Before anything is sent, Eleven runs the same placement check the game does. A spot that's taken (say, you put another tower there) waits as "spot taken - waiting for it to clear" without sending anything to the game. Only a live tower of yours on that exact spot ends the entry.
- **Death animation:** a replacement now waits until the dead tower's model has finished its death animation and is gone (up to 10s) before it's placed.
- **Re-upgrade overshooting:** Eleven copied your last upgrade call, including how many levels it bought. After a max-upgrade it bought 2 levels per step, so a 1 | 1 EDJ came back as 2 | 2. It now always buys exactly one level. Upgrades bought several at a time with max are also counted level by level.
- **Re-upgrade spending blind:** before each upgrade Eleven runs the game's own checks (rebuilding, reviving, ability in use, exact cost with discounts), and shows "waiting for cash ($X more)" instead of sending requests the game would refuse. It waits for the new level to show before it sends the next one.
- **Lost targets:** a replacement keeps its old tower's target level even after an upgrade swaps its model, so if it dies again mid-re-upgrade it still climbs all the way back.

**Faster**
- **Rebuild trigger:** the tower list was rebuilt about 4 times a second, because every model added anywhere in the match (about 170 a second: enemies, shots, effects) marked it as changed. It now refreshes twice a second.
- **Folder reading:** while the game's own tower list works, Eleven no longer also reads the tower folders, which only added copies and pieces of models (90 entries for 30 towers). Each rebuild went from 5.3 ms to 1.7 ms, so about 4 times less work overall.
- **Learned folders:** Eleven learns TDX's shared tower folder once, instead of one folder per tower, which also stops the "tower folder" spam in the Console.

### 0.6.2-alpha
Auto-replace watched in a live match for 8 minutes:
- An EDJ died 4 times; each time it was queued about 2.7s after the game removed it and placed again within half a second, with no doubles.
- Towers you sold weren't replaced.
- A Shield Tower that rebuilds itself was left alone.
- Upgrades were never mistaken for deaths.

Re-upgrading a replaced tower that had upgrades hasn't been watched yet.

**Fixed**
- **Slow re-upgrade start:** re-upgrade waited an extra second after every replacement, because the placement still counted as running when the re-upgrade began.

### 0.6.1-alpha
Fixes auto-replace losing the tower hash and trying to place towers that don't exist. Checked in a live match: all your towers get their hash and nothing phantom is queued. A real death and replacement hasn't been watched yet.

**Fixed**
- **Started too early:** Eleven now waits for the game and your player before it starts. When it ran from auto-execute or right after a teleport, your player didn't exist yet, so:
  - the search for the game's tower list crashed and never ran again, leaving every tower without a hash;
  - leftover parts of tower models (like "Stationary", "Ring", "AnimatedParts") counted as your towers, and auto-replace tried to place them over and over.
- **Stuck tower-list search:** a game module that never finishes loading can no longer freeze the search for the whole session. Each call gives up after a few seconds, TDX's own tower list is tried first, and a stuck search starts over after a minute.
- **Upgrades read as deaths:** an old model left over after an upgrade, or a dying tower fading out, is no longer tracked as a live tower without its hash. A tower's hash and name are never overwritten by a rougher read.
- **Phantom replacements:** if one of your towers already stands on the spot, auto-replace doesn't treat it as a death and drops any waiting entry for that spot. It also gives up on a spot the game refuses 5 times in a row while its own checks pass.
- **Rebuilt towers:** a tower written off as gone that the game lists alive again is tracked again.

### 0.6.0-alpha
Quality-of-life update. Not tested in a live match yet.

**New**
- **Status HUD you can use:**
  - Click the Auto-replace or Abilities row to turn that feature on or off without opening the window.
  - Drag the card anywhere; Eleven remembers where you put it.
  - The waiting list shows at most 4 lines ("+3 more"), so it can't cover your screen.
- **Change your keys:** Settings → Keyboard → click the show/hide or quit key, then press the new key. Esc keeps the old one.
- **Auto-replace page:** **Retry now** tries every waiting tower straight away. **Clear waiting list** forgets them.
- **Exact cash:** cash in the status bar, the Match page and the HUD now comes from the game's own numbers, not the text on your screen.
- **Copy Report** now includes auto-replace's state (what's waiting and why, totals, placement format), which makes problems much easier to track down.

**Fixed**
- **Re-upgrade skipping a step:** re-upgrading could skip a step of your upgrade path when your cash dropped for another reason at the same moment (for example a replacement being placed). When the tower's level can be read, only a real level change counts now.
- **Replacements before upgrades:** re-upgrades now wait while a tower is being placed or is waiting for cash, so a missing tower always comes first.
- **Placing after switch-off:** a replacement that was about to be sent is no longer placed after you unload Eleven or turn auto-replace off.
- **Ability count:** abilities the game uses without replying are now counted.
- **Switches in step:** switches stay in step everywhere. Turning a feature on from the HUD flips its switch in the window too.
- **Late game setup:** if Eleven loads before the match has finished setting up, it keeps looking for the game's cash and tower-limit data instead of giving up.

### 0.5.1-alpha
Auto-replace rebuilt so it doesn't lose towers. Not tested in a live match yet.
- **One at a time:** replacements go one at a time, oldest first. Before, every waiting tower was placed at once, so when two dead towers stood next to each other, the first new tower could be counted as both and the second was forgotten.
- **Neighbours don't count:** a fresh tower placed next to a dead one, such as another tower's replacement, is no longer mistaken for that tower being upgraded. Only the tower's own ID counts, and that never changes when it's upgraded.
- **The real reason it's waiting:** Eleven now runs the same checks the game runs before you place a tower, so it shows the real reason it's waiting, such as "needs $350 more cash", "you're at the game's tower limit" or "the game's air tower limit is reached". It only sends the placement once those pass, instead of guessing "needs cash" whenever the game said no.
- **No stuck queue:** a placement the game never answers can't freeze the queue any more. After 10 seconds Eleven moves on and tries again. If the game said yes but the tower is slow to appear, Eleven waits 20 seconds before trying again, so you never get two of the same tower.
- **Towers that keep dying:** each time, it's put back and upgraded to the *original* tower's level, not just the level it had reached since being replaced.
- **When everything dies at once:** if all your towers die at the same moment, they're replaced. Eleven only treats it as the match ending when your towers disappear *without* dying.
- The status HUD shows each waiting tower with the reason, for example "to place: Commander (needs $120 more cash)".

### 0.5.0-alpha
Not tested in a live match yet.
- **Players page** (new in the sidebar): everyone in your server, you first. Each player shows:
  - their display name and @username;
  - their loadout, read from the same slots the game uses for yours;
  - how many of each tower they have on the map right now (for example "Commander ×2"). Loadout towers they haven't placed are dimmed.
  If a player's loadout can't be read, the page shows the towers they've placed instead. The sidebar badge shows how many players are in the server.

### 0.4.1-alpha
Fixes auto-replace sometimes not noticing a tower had died at all. Not tested in a live match yet.
- When a tower dies, TDX takes it off its tower list straight away but leaves the model on the map while it plays its death animation or fades out. Eleven used to forget the tower at that moment and never count it as dead. Towers that fade out slowly were the ones being missed. Eleven now keeps watching the tower until the model is gone or the game marks the tower as destroyed, then replaces it as usual.
- Eleven also reads the game's own "alive" flag on each of your towers. A tower the game shows as dead is replaced even on executors that can't see sells. It isn't mistaken for a sold tower just because you sold something else at the same moment.
- Towers that are dead but rebuilding on their own (the game's rebuild) are left alone until the game gives up on them.
- Fixed a rare case where Eleven could lose track of a tower it was watching before deciding why it disappeared.

### 0.4.0-alpha
Not tested in a live match yet.
- **Status HUD**: a small card at the top-left that appears while the Eleven window is hidden (RightShift) or minimised. It shows:
  - **Match**: wave, cash and how many towers you have.
  - **Auto-replace**: what it's doing right now ("placing Oil Derrick (needs cash)", "upgrading Commander"), or totals when idle.
  - **Abilities**: how many it has used and when the next one is ready.
  Each row has a coloured dot: green when on and idle, yellow while working, grey when off. Turn it off in Settings → In the world → Status HUD.

### 0.3.1-alpha
Fixes auto-replace sometimes replacing one tower and forgetting the rest. Not tested in a live match yet.
- A neighbouring tower near a dead tower's spot no longer makes Eleven think the dead tower was upgraded, that its spot is taken, or that the replacement worked. Only a *new* tower of yours on that spot counts.
- A replacement only counts once the game accepts the placement and the new tower actually appears, and re-upgrade now always targets that new tower (never a neighbour).
- Selling one tower no longer marks other towers that died around the same time as "sold".
- Several towers dying at once are all replaced. It only treats it as the match ending if *all* your towers are gone.
- No more time limits: a replacement keeps retrying, and a re-upgrade keeps waiting for cash, as long as it takes. They stop only if you place your own tower on that spot, the tower is gone, or you switch the option off.
- Auto-replace page: new **Waiting** row listing towers still to be replaced or upgraded and why (for example "waiting for cash").

### 0.3.0-alpha
Not tested in a live match yet.
- **Tower stats**: the Towers list has a Stats column (damage dealt, cash earned for farms, healing for healers), and the tower inspector has a live Stats section with damage, cash, healing and each ability's cooldown. Read straight from TDX's own tower data.
- **Abilities page** (new in the sidebar): one switch, **Use abilities automatically** (off by default), then every ability on your towers with its own switch and a live "ready / ready in 12s" status. Only abilities that need no aiming are fired; ones you aim yourself are listed as "needs aiming". It only fires abilities you can afford, using the game's own ability code.

### 0.2.1-alpha
- Auto-replace remembers the placement format between loads (saved in `Eleven.json`). Place one tower by hand once, ever, and from then on the Auto-replace page says "Remembered from last time" as soon as Eleven loads. Tested live: saved, reloaded, restored.

### 0.2.0-alpha
A simpler window. Tested live in TDX.
- The tower list only shows your own towers. The All / Mine switch and the Owner column are gone, and tags and glow only go on your towers.
- New pages in the sidebar, so things aren't all crammed into Settings:
  - **Loadout**: your towers and their auto-replace switches.
  - **Auto-replace**: the replace, sold-tower and re-upgrade switches, plus this session's counts.
  - **Match**: wave, cash and base health right now, and the wave source picker.
  - **Settings**: tags, glow, keys, and troubleshooting buttons.
  - **About**: version, executor and **Copy Report**.
- Removed the Blacklist page and every Hide button. The blacklist is now only an internal list in the code. Towers you hid in older versions show again.
- Removed the Console page. Eleven still prints to Roblox's own console (F9), and Copy Report still includes the log.
- The button that appears when you hover a tower row is now **View**: it opens the tower and moves the camera to it.

### 0.1.2-alpha
- Loadout is read straight from the game's own loadout slots (`LoadoutSlot1`–`LoadoutSlot6` on your player) the moment Eleven loads, before you place anything, and updates instantly if the game changes them. Tested live in TDX.
- The "N placed" count next to each loadout tower now stays current.

### 0.1.1-alpha
- New switch in Settings → Auto-replace: **Replace towers I sell** (off by default). When on, a tower you sell is placed again too. It still isn't replaced if you put another tower on that spot, or if it's turned off in your Loadout list.

### 0.1.0-alpha
Eleven's first numbered release (formerly PRISM). Earlier builds briefly called themselves 1.0.0 and 1.0.1; they are this same code.
- Placements, sells and upgrade paths are learned from the moment Eleven loads, not only after Auto-replace is switched on.
- Version number shown in Settings → About, in the Console on load and in Copy Report.
- Wave is read from the counter on your screen, with Settings → Wave to pin a source.
- Settings → Loadout: your towers, each with its own auto-replace switch.
- Old `PrismHolo.json` settings are renamed to `Eleven.json` on first load.
