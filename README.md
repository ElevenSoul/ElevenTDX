# Eleven

A HUD for Tower Defense X: your towers with live stats, auto-replace for towers that die, automatic abilities, auto skip, an upgrade queue, a macro recorder that turns your matches into guides, and guides that walk you through a strat, all in one window, with an overlay on the game screen you can arrange yourself.

## Load it

Run this in your executor while in TDX:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/ElevenSoul/ElevenTDX/main/Eleven.lua"))()
```

Run it in the TDX lobby or in a match. Eleven only runs in Tower Defense X: in any other game it doesn't load and only shows a notification saying why. In the lobby it shows the window with your guides, macros, profiles and settings. It starts by itself when you join a match, and again in every match after that, even if your executor's auto-execute doesn't run after a teleport. If you'd rather it waits for a match, switch off **Run in the lobby** in Settings → General and it only shows a notice there. It always loads the newest version. Right after an update, GitHub can serve the old copy for a few minutes. Press **RightShift** to show or hide the window and **End** to quit Eleven. Both can be changed in Settings → General, where you can also give auto-replace, auto-ability, auto skip, the upgrade queue and the whole overlay a key of their own. Your settings are saved in `Eleven.json` in your executor's workspace folder, so updates don't reset them. Extra profiles are saved in `Eleven/profiles.json` and `Eleven/profiles/`.

## The window

A short loading screen shows what Eleven is doing while it starts (**Skip** goes straight to the window), then the window opens. Drag its top edge to move it, double-click there to make it bigger or smaller, and use the buttons on the right to hide it, make it bigger or quit. Press your name at the bottom left for your profiles.

**Ctrl+F** or the search box finds any page, setting or tower. Pick a result with **↑** **↓** and **Enter** or click it, and Eleven scrolls to that setting and lights it up.

Clearing the upgrade queue, a cash goal or the activity list shows a notification with **Undo** for a few seconds.

- **Home**: wave, cash, base health and your towers at a glance, a switch for each automation with what it's doing, recent activity, and shortcuts.
- **Towers**: your towers as cards with level, health and stats. Sort by hash, name, level or stats, and search by name or `#hash`. Click one to open it on the right: buy its next level on each path with the game's own price, use its abilities, queue the levels you want, switch auto-replace for that kind of tower, put the camera on it, copy its hash, and see its details. Right-click a card to put the camera on that tower, and again to go back. There's no sell button, on purpose.
- **Automation**
  - **Replace**: auto-replace, re-upgrading, replacing sold towers, this match's numbers, what's waiting and why, and your loadout with which towers it may place.
  - **Abilities**: auto-ability, chaining, and every ability your towers have. Abilities you aim (Goo Gunner, airstrikes) are taught once here, then aimed for you.
  - **Upgrades**: the upgrade queue. Eleven buys the levels you queued as soon as you can afford them.
  - **Skip**: votes to skip waves for you, on every wave or only the ones you list.
- **Strategy**
  - **Guides**: strats you play yourself. Each guide has the loadout it needs and its steps, and **Begin** shows the step to do now in a small card on your screen. Switch on **Buy a guide's upgrades for me** and Eleven buys the upgrades itself, each tower's as soon as you place it.
  - **Macro** (beta): record a match (every place, upgrade and sell, with its wave and cash), or switch on **Record every match**. **Stop** turns the recording into a guide. Eleven never plays a macro back for you. Share macros as a code. The map is found by itself, or you name it once.
- **Match**: cash goals, where wave and base health are read from, **Go to lobby**, and everyone in your server with their loadout.
- **Settings**: accent colour, sizes, animated background, **Reduce motion**, keys, what happens when Eleven starts, troubleshooting, the overlay, profiles (each keeps its own settings and notes), and what your executor supports with **Copy report**.

In the lobby there's only Strategy and Settings. **Esc** closes one thing at a time: a pick, then the camera, then an open tower, then the window. While you're typing it only leaves the text box.

## The overlay

These stay on your screen while you play, with the window open or closed:

- **Top bar**: wave, cash, base health and tower count, with a switch each for auto-replace, auto-ability and auto skip. The mark on the left opens the window, the gear opens **Edit layout**.
- **Tower rail**: your towers with their level and whether their ability is ready. Point at one to light it up on the map, right-click it to put the camera on it.
- **Next upgrade**: what the upgrade queue buys next.
- **Cash goal**: how close you are to the next one.
- **Guide**: the step to do now, and what comes after it, with the switch that buys its upgrades for you.
- **Notifications**, and a **floating button** that opens the window while it's hidden (drag it anywhere).

**Edit layout** (the gear, Home, or Settings → Overlay) puts a box around each one. Drag a box to move it, drag its corner dot to resize it, or hide it. Boxes line up with the screen edges and each other. **Undo** or **Ctrl+Z** takes back the last change. **Minimal**, **Standard** and **Everything** put them all back in place.

## Icons

The icons in the window and the overlay are Eleven's own, drawn as SVGs in [`icons/src`](icons/src) and packed into one picture, [`icons/sheet.png`](icons/sheet.png): 4 rows of 4 white icons of 64 px, recoloured in the game. The sheet travels inside `Eleven.lua` (as base64), so nothing is downloaded: Eleven writes it into `Eleven/ui/` in your executor's workspace and shows it from there. If your executor can't show pictures from its workspace, simpler icons drawn from shapes stand in, and **Copy report** says why on its `ICONS` line.

To change an icon, edit its SVG, render the sheet again in the same order (home, towers, replace, abilities, queue, guides, macro, match, profiles, settings, skip, close, check, alert, info, search), run `python icons/embed.py` to put it into `Eleven.lua`, and bump `App.ICON_FILE`.

## On your towers

Each of your towers gets a **name tag**: a round pill over the tower that points down at it. On its left is a disc in the tower's hash colour with its initials, and the ring around the disc is its health (green, amber, red). Next to it are the tower's name and level, with its hash under them. Tags keep their size next to the tower: zoom out and they get smaller with it. Each one also gets an **outline** in the same colour that traces the tower without filling it in. The tower you open or point at in the window gets a soft fill and a white edge, and its tag gets a ring in the tower's colour.

Both show while the window is open. Switch on **Tags always** and **Outlines always** in Settings → Overlay to keep them up all the time. Roblox draws 31 outlines at most, so with more towers than that the nearest ones get them.

## Changelog

Versions are `major.minor.patch`, with `-alpha` or `-beta` while Eleven isn't stable yet. The number shown in Settings and at the top of a Copy Report is the `VERSION` line near the top of `Eleven.lua`.

- **alpha**: every feature is written, but it hasn't been proven in real matches. Expect things to be detected wrong.
- **beta**: it has run in real matches and mostly works; only bug fixes left before 1.0.
- **1.0**: stable.

### 2.1.1
Guides upgrade each tower the moment you place it.

**Changed**
- With **Buy the upgrades for me** on, a step like `place 10 2-x farm` upgrades every farm as soon as it's down, instead of waiting until all ten are placed. The card shows both: "3 of 10 placed · waiting for cash ($150 more)".
- The order in your guide still counts: `place 10 farm` and then `upgrade 10 2-x farm` on its own line places all ten first. Write the level in the place step to upgrade as you go.
- On a place step, the towers you place for it get its level. Ones an earlier step already took care of are left alone.

**Fixed**
- A step that asks for a lower level than towers you already have, like `place 2 3-x farm` and later `place 2 1-x farm`, counted the old ones and moved on before the new ones had theirs.
- A step you skipped with Next no longer counts in the steps after it.

Tested against a stand-in for the game. Not tested in a live match yet.

### 2.1.0
Polish, less clicking around, guides that buy their own upgrades, and auto-replace that brings back every level.

**New**
- **Guides can buy their own upgrades.** Switch on **Buy the upgrades for me** on the guide card (or on Strategy → Guides) and Eleven buys steps like `upgrade 4 3-x oil derrick`, and the level in `place 4 2-x oil derrick` once all four stand. It's off until you switch it on.
  - You still place, sell, use abilities and press Next on notes yourself. Only the step you're on is bought, one level at a time, and never above the level it asks for.
  - It waits for the step's wave if the step has one, and for cash. Auto-replace and your own upgrade queue go first. The card says what it's waiting for.
  - If the game keeps refusing a tower's upgrade, it tries the next tower, then asks you to do that one yourself.
- **Search takes you to the setting itself.** It scrolls there and lights it up, instead of only opening the page. The best matches come first, your towers are in it too, and **Ctrl+F**, **↑** **↓** and **Enter** do it all from the keyboard.
- **Keys** for auto-replace, auto-ability, auto skip, the upgrade queue, and hiding the overlay, in Settings → General → Keyboard. They start out empty. Backspace takes a key off again, and a key that's already used is refused.
- **Undo** after you clear the upgrade queue or take a tower off it, remove a cash goal, clear the activity list, or take a tower out of a guide's loadout. **Edit layout** has Undo as well (or **Ctrl+Z**).
- **Point at a tower in the rail** to light it up on the map. **Right-click** a tower in the rail or on the Towers page to put the camera on it, and again to go back.
- **To top** in the upgrade queue, and a mark on the cards of towers that are in it.
- **Skip** on the loading screen, and double-click the window's top edge to make it bigger or smaller.
- **New in this version** on Home after an update, until you press **Got it**. It stays in Settings → About.

**Changed**
- Every card has its own icon instead of repeating its page's.
- The activity list on Home scrolls through everything it has kept, and pointing at a line that's cut off shows all of it.
- The same notification twice counts up (×2) instead of stacking, and pointing at one keeps it on screen.
- An upgrade you can't afford yet says how much you're short.
- Tooltips wrap long text and stay on the screen. The tower rail's title sits on its own plate, so it's readable on bright maps.
- **Clear** on auto-replace's waiting list asks for a second press. Lists with nothing in them no longer show Clear.
- A tower in the upgrade queue that dies keeps its place, and the queue carries on with its replacement. Before, it was taken off the queue.
- Copy report lists every tower auto-replace put back, with the level it has and the level it should have.

**Fixed**
- **Auto-replace missed upgrades:**
  - When two towers of the same kind died close together, or one died right after an upgrade, both re-upgrades could go to the same replacement and the other one stayed at its base level.
  - A tower that died within a few seconds of its last upgrade could be counted as dead twice, which placed an extra tower.
  - A re-upgrade gave up for good if the new tower was off the game's list for a moment, if the game refused a few times in a row, or if you switched auto-replace off and on. It now carries on, and looks again every so often until the tower is back at its level.
  - If the game refuses one path, the other path is bought first instead of nothing.
- **Wave:** pointing at a tower upgrade that says "more cash per wave: 800" could make Eleven think it was wave 800. Guides made from recordings with such a wave in them leave that number out.
- A guide with `upgrade 2 3-x farm` and later `upgrade 4 3-x farm` waited for six farms and never moved on.
- Buying one path said "Buying…" on both.
- Esc while typing could close the tower you had open. It now only leaves the text box.
- The search results let the page behind them show through.

Tested against a stand-in for the game (every page and button, and everything listed here). Not tested in a live match yet.

### 2.0.0
A new look for all of Eleven. The features underneath are the same ones as before.

**New**
- **A window** in place of the side panel: a sidebar with six pages (Home, Towers, Automation, Strategy, Match, Settings), tabs inside them, a search box, tooltips and an animated background (stars, snow, bubbles or off). Drag it anywhere, make it bigger, or pick a size.
- **The overlay is back**: top bar, tower rail, next upgrade, cash goal, guide and notifications on the game screen. **Edit layout** lets you move, resize and hide each one, with three presets.
- **A floating button** opens the window while it's hidden.
- **A loading screen** that shows each step of starting up and how long it really took.
- **Six accent colours**: Lavender, Neon, Cyan, Mint, Rose, and RGB, which cycles through every colour.
- **Reduce motion** in Settings → General: no sliding, spinning or shining, and no loading screen.
- **Open the window** in Settings → General: switch it off and only the overlay shows when Eleven starts.

**Changed**
- Replace, Abilities, Queue and auto skip are tabs on **Automation**. Guides and Macro are tabs on **Strategy**. Profiles are in **Settings**.
- Your settings, profiles, guides and macros carry over. The old Iris, Ocean and Sunset accents become Lavender, Cyan and Rose.

**Removed**
- The side panel with its notebook tabs and bookmark, and the settings for its side.

**Fixed**
- **Auto-replace**: a tower that died within a moment of an upgrade came back one level short.

Tested against a stand-in for the game (every page and button, auto-replace, abilities, the queue, skip, macros, guides, picking towers, Edit layout, the lobby, small and large screens, and executors with few features). Not tested in a live match yet.

### 1.19.1
**Fixed**
- **The icons didn't show**: on some executors the download came back damaged, so the icon sheet was never saved (`Eleven/ui` stayed empty). The sheet is now inside the script, so there's nothing to download. The drawn icons are only swapped out once Roblox has really opened the picture.
- **Tower pictures** download with your executor's `request` function when it has one, which keeps pictures intact. `HttpGet` is only used when it doesn't.

**Changed**
- **Copy report**'s `ICONS` line says why the drawn icons are used when the sheet doesn't load.

### 1.19.0
Eleven's own icons. Not tested in a live match yet.

**New**
- **Custom icons** for the tabs, the sheet's header, the automation switches, notifications, the close button and the tower search: drawn as SVGs (in `icons/src`) and packed into `icons/sheet.png`, which Eleven downloads once. A castle turret for Towers, a lightning bolt for Abilities, a flag for Match, a gear for Settings, and more.
- Notifications show a check, a warning sign, a cross or an i, by what they're about.
- **Copy report** says whether the icons loaded.

**Changed**
- If your executor can't show downloaded pictures, the simpler icons from before stand in.

### 1.18.0
A new design: Eleven is a notebook on the edge of the screen. Not tested in a live match yet.

**New**
- **Notebook tabs.** Each section is a tab on the screen edge with its own colour. The sheet slides out with the tab you pick, and the open tab joins it like a divider.
- **The sheet fits what's in it**, instead of running the full height of the screen. Its header has the section's colour, its icon and name, and in a match the wave, cash and base health with your automation switches.
- **The bookmark tucks everything away**, tabs and sheet included, leaving only the bookmark at the screen edge. It also shows the wave and your base health.
- **Name tags keep their size next to the tower**: zoom out and they shrink with it, instead of staying the same size on screen.

**Changed**
- Settings are rows in rounded cards again, each with a description and a sliding switch, split by hairlines. Titles over the cards are small and grey.
- Choices are segmented controls with a marker that slides to your pick. Buttons and text boxes are soft rounded rectangles; your accent colour is kept for the main button and switches that are on.
- Tower rows, stats, notifications and the guide card match the new look. The sheet and bookmark cast a soft shadow.
- Labels like NAME and MAP are no longer in capitals.

**Removed**
- The rail and the drawer from 1.16 and 1.17.

### 1.17.0
A full polish of the panel's look, new name tags, and a bookmark to tuck Eleven away. Not tested in a live match yet.

**New**
- **The bookmark**: a coloured tab on the panel's side. Press it to tuck the whole panel off the screen (only the bookmark stays at the edge) and again to bring it back with the drawer as you left it.
- **New name tags**: a round pill pointing down at the tower, with a disc in its hash colour showing its initials. The ring around the disc is the tower's health.
- Point at a setting and the strip at the bottom of the drawer says what it does.

**Changed**
- No more boxes around every group: sections are a title and what's under them, on a soft rounded panel.
- On / off settings are tiles in a grid; the whole tile is the switch and fills with your accent colour when on.
- The rail is rounded, with an icon per section (its name shows when you point at it), badges for counts, and round switches for your automation.
- Buttons, fields, choices and tags are rounded capsules; switches in lists are round. Tower rows, stats, notifications, the guide card and the teaching strip match.
- Settings: **Show tags / outlines with the panel closed** are now **Tags always** and **Outlines always**. Labels are no longer in capitals.

### 1.16.0
A new look: Eleven is now a panel docked to the side of the screen, and the window, the top bar and the overlay widgets are gone. Auto join is removed. Not tested in a live match yet.

**New**
- **The side panel.** A slim rail on the right edge of the screen (or the left) with a button per section, and a drawer that slides out with the section you pick. The middle of the screen stays the game's. The rail shows wave, cash and base health, and switches for auto-replace, auto-ability and auto skip.
- **New name tags**: a plate on a stem over each tower, with its hash colour as a stripe, its name and level, its hash and a health line.
- **New outlines**: your towers are traced in their hash colour instead of filled in. The tower you open or point at gets a soft fill and a white edge. With more than 31 towers, the nearest get outlines.
- **Show tags with the panel closed** and **Show outlines with the panel closed** (Settings → On your towers): keep them up all the time, even with the panel closed or hidden.
- Settings → Panel: **Side of the screen**, left or right.

**Changed**
- Every page is now a section of the panel. Overview is **Home**, Auto-replace and Loadout are **Replace**, Upgrades is **Queue**, Players is part of **Match**, and About is part of **Settings**. The tower card and the inspector are one view: open a tower in **Towers**.
- Notifications sit next to the panel at the top, and the guide card at the bottom.
- Teaching an aimed ability or picking a tower closes the drawer while you do it and opens it again afterwards. A strip next to the panel says what to do, with **Cancel**.
- Esc closes the drawer when nothing else is open.
- Switches are square check boxes, cards are flat with a coloured stripe by their title, and buttons that delete or reset ask you to press them twice.

**Removed**
- Auto join, in the lobby and in your settings. What you taught it is no longer used.
- The window (traffic lights, minimise and zoom), the top bar, the tower rail, the tower card, the next upgrade and cash goal widgets, and Edit layout with its presets and sizes. Your old layout settings are dropped quietly.

### 1.15.1
Fixes aimed abilities (Goo Gunner, airstrikes) that the game refused after you taught them. Not tested in a live match yet.

**Fixed**
- The tower's hash is sent the way the game sent it when you taught the ability. Eleven sent it as text (`"123"` instead of `123`), so the server didn't recognise the tower and refused every shot.
- Abilities aimed at the path or the ground now aim at the ground under the enemies, like a real click. Before, they aimed at the middle of an enemy's model, in the air.
- When the game doesn't say a tower's range, Eleven keeps to enemies a little further away than where you aimed when you taught it. Before, it could aim at enemies anywhere on the map. The middle of a group is never aimed outside the range.
- After a shot goes through, Eleven waits for the whole cooldown before the next one, even when the game doesn't show the cooldown. Before, a second shot could be sent while the ability was still cooling down, the game refused it, and Eleven stopped aiming.
- When the game answers yes to a shot, the shot counts as done, even if no cooldown shows up.
- When the game refuses a shot, the message says why if the game gave a reason. Copy report shows the game's last answer on the AIMED line.

Teach your aimed abilities again after updating, so Eleven also saves their cooldown and how far you aimed.

### 1.15.0
Recordings become guides, and automatic replay is gone. TDX looks for macros, so Eleven no longer plays your matches back for you. What you record becomes a guide you follow yourself. Tested in a test copy of TDX, not in a live match yet.

**New**
- **Stop turns a recording into a guide.** Press **Stop** on the Macro page and the recording is saved, and a guide with the same name shows up on the Guides page. Its loadout is the towers you used, and each step is a line like `W4 place 1 2-0 Farm`, so the guide window tells you the wave each step was done on.
- A recording you started yourself also becomes a guide when the match ends and sends you back to the lobby.
- Matches saved by **Record every match** don't fill your guides up by themselves. Press **Guide** on one to make its guide, or press **Stop** on it while it records.
- **Guide** on a saved macro opens the guide made from it. If you deleted that guide, it makes a new one.

**Changed**
- Lines in a guide made from a recording only join up within the same wave: placing 2 Farms on wave 1 is one line, and a Farm on wave 1 and another on wave 3 are two.
- Copy report: the MACRO line says how many saved macros have their guide (`as-guides=`) instead of the replay settings.

**Removed**
- Automatic replay: the **Play** button on saved macros, **Pause** and **Stop replay**, the **Replay** pill in the top bar, the **Follow the waves** switch and the replay line under the top bar. Eleven never places, upgrades or sells from a macro now. Recording, saved macros, sharing codes and importing all stay as they were.
- The **Follow the waves** setting is dropped from `Eleven.json` the next time it's saved.

### 1.14.1
Fixes for Edit layout and base health. Tested in a test copy of TDX, not in a live match yet.

**Fixed**
- Edit layout: outlines sat about 58 px above their widgets, and a widget jumped up by the same amount when you started dragging it. Roblox doesn't count its own top bar in the positions Eleven reads, and Eleven now takes that into account on any screen.
- Edit layout: Next upgrade and Cash goal showed an empty card over their sample text while there was nothing to show.
- Base health: TDX's "5095 HP" at the top of the screen is now read, along with "HP: 900" and "Base Health: 4,200". A number on your screen that says HP beats a guess from a name.

**Changed**
- The top bar now starts under TDX's own health and wave at the top of the screen, and the cash goal under it. If you already moved them, they stay where you put them.

### 1.14.0
The overlay, second part: your towers on the screen. Tested in a test copy of TDX, not in a live match yet.

**New**
- **Tower rail** (left middle): your towers with picture, level and ability state, and the ones auto-replace is putting back. Long lists end in a row that opens the full list.
- **Tower card**: click a tower for Upgrade (one level per click, with the game's price and checks), Use for its abilities, an auto-replace switch for that kind of tower, Focus camera, and the inspector.
- **Next upgrade** (bottom left): the top of your upgrade queue and how much cash it still needs.
- **Cash goal** (under the top bar): your goals and how far you are from each.
- All four are widgets: move, resize or hide them in Edit layout. Minimal leaves them out; Standard and Everything show them.

**Changed**
- Edit layout's toolbar now says it covers every widget.

### 1.13.1
Fixes for the overlay and base health. Tested in a test copy of TDX, not in a live match yet.

**Fixed**
- Edit layout made widgets grow and jump around. The outlines were inside the widgets and made them bigger every frame; they now sit in their own layer over the widgets.
- Resizing: the widget stays pinned where it is and the corner dot follows your mouse. The dot sits on the side away from the pin, so notifications pinned to the right resize from their left corner.
- A drag now always ends when you let go of the mouse.
- Base health showed a dash. Eleven now looks in TDX's own match data, the game's values and attributes, and the health number on your screen, and picks the best one.

**New**
- **Base health source** on the Match page: see what Eleven found and choose one, like the wave source. Copy report lists them under BASE HEALTH SOURCES.

### 1.13.0
The overlay, first part: Eleven's widgets on the game screen, and a way to move them. Tested in a test copy of TDX, not in a live match yet.

**New**
- **Top bar**, top middle: wave, cash, base health and towers, and a pill each for auto-replace, abilities and auto skip that you click to switch. A Rec or Replay pill shows while a macro records or plays, and a line under the bar says what auto-replace or a replay is waiting for. The logo opens and closes the window. In the lobby it shows your profile and auto join. It shows with the window open too.
- **Edit layout**, from the sliders button on the top bar or Settings → Overlay: drag a widget to move it, drag its corner dot to resize it, **Hide** to hide it. They snap to the screen edges, the middle and each other, and stay pinned to the nearest corner or edge, so a different window size doesn't lose them. The screen dims so your clicks don't reach the game while you edit. Done or Esc to finish.
- **Presets**: Minimal, Standard (the default) and Everything, and **Reset to preset**. **Overlay size**: Auto (from your screen height), 90% to 125%.
- The layout is saved per profile, and the lobby and matches each have their own.
- The guide window can fold down to the step and Back / Next with **–**.

**Changed**
- The status card is gone: the top bar does its job, all the time.
- Notifications and the guide window are now widgets: move them in Edit layout. Notifications pinned to the bottom stack upwards. The guide window no longer drags by its top; its old spot carries over once.
- Minimising the window keeps the top bar instead of showing the pill. The pill still shows while Eleven teaches you something (aiming an ability, auto join), or if you switch the top bar off.
- Hiding the notifications widget hides them while the window is hidden. With the window open they still show, because that's how the window answers you.
- Settings has a new **Overlay** section: the top bar switch, Edit layout, preset, size, and notifications while hidden. **Centre the window** now only moves the window.

### 1.12.1
Shorter guide steps. Tested in a test copy of TDX, not in a live match yet.

**Changed**
- Guide steps are now written short: what to do, how many, the level, then the tower. For example `place 1 farm`, `place 4 2-x oil derrick`, `upgrade 4 3-x oil derrick`, `remove 1 farm`.
- The level is path 1, then path 2. `2-x` is path 1 at 2 or more, `x-2` is path 2 at 2 or more, and `2-1` (or `2--2` for 2-2) needs both. `2-x/2` (or `2-x/x-2`) means level 2 on either path. Leave the level out to just place the tower.
- `remove`, `sell` and `delete` all mean take that many of the tower out.
- Counts are for the whole guide so far. `place 2 farm` and then `place 2 farm` again means 4 farms. An upgrade step counts the towers at that level or higher, so after `place 4 oil derrick`, `upgrade 4 2-x oil derrick` moves on once all 4 are at 2-x.
- The guide window shows how far along a step is: "1 of 2 placed", then "0 of 2 at x-2" while you upgrade them.
- The **Guide** button on a saved macro writes the steps this way too.
- Waves, tips after a dash, `use Commander` and `note:` lines still work if you want them, but you don't need them.

### 1.12.0
Guides, and Strategy is now called Macro. Tested in a test copy of TDX, not in a live match yet.

**New: Guides**
- A **Guides** page, in the lobby and in matches. Each guide is a strat with a name, map, mode, the loadout it needs and its steps. You can have as many as you like.
- Write the steps one per line, like a strat on a forum: `W1 place Farm - near the start`, `W3 upgrade Farm to 2`, `W6 place 2 Snipers`, `sell Sniper`, `use Commander`, `note: save up for the boss`. `W5` or `Wave 5` is the wave, a tip goes after a dash, upgrades can be `to 2`, `2-0` or `path 2 to 3`, and `Loadout:`, `Map:` and `Mode:` lines fill those in. Short names work ("goo" is Goo Gunner).
- Under the text, **What Eleven read** shows each step as Eleven understood it, and marks lines it couldn't fully read.
- The loadout: type a tower and press Enter, or press **Use mine**. Click a tower to take it out. Towers you don't have equipped are shown in yellow.
- **Begin** opens the guide window. It shows the towers you're missing, the wave and your cash, the step to do now with the tower's picture, its tip and what it costs, and the next three steps.
- Place, upgrade and sell steps move on by themselves once your towers match them. Abilities and notes move on when you press **Next**. **Back** shows the step before.
- Begin in the lobby to check your loadout. The guide starts again at step 1 in your next match. A restart in the same match keeps your place.
- Drag the guide window by its top. It stays up when you hide Eleven's main window. The × closes it.
- **Share** copies a guide as a code, and **Import** adds a friend's.
- Saved macros have a **Guide** button that turns the macro into a guide, with its towers as the loadout.
- Guides are saved in `Eleven_guides.json`. Copy report has a **GUIDES** line.

**Changed**
- The Strategy page is now called **Macro**. Your saved macros, settings and share codes stay the same.
- The sidebar list is a little tighter so Guides fits.

### 1.11.0
Map names for recordings. Tested in a test copy of TDX, not in a live match yet.

**Fixed**
- Recordings said "unknown map". The map loads after the vote, and Eleven only looked once, when recording started, and in one place. Now it keeps looking until the map has loaded, and a recording that started during the vote gets the map then.
- Eleven looks in more places: a game value that holds the map's name, the folder the map's path is in, a model named after a map, and the map's name on your screen. It knows every TDX map on the wiki. When the vote boards show several maps at once, that doesn't count as an answer.
- XWM Turret showed letters instead of its picture. Names ending in "Turret" now find their picture, and so do shortened names like "Cryo Heli" when only one picture fits.

**New**
- **This map** on the Strategy page (now Macro) shows the map Eleven found. If it says it isn't found, or it's wrong, type the name and press Enter. A short name works too ("purg" is Purgatory). Eleven remembers it by the shape of the map's path, so the next match on that map is named straight away. Empty the box and press Enter to undo.
- Naming the map also fixes recordings saved earlier in the same match.
- Click the map on a saved strategy to set or fix it. Ones without a map say "unknown map (click to set)".
- Playing a strategy on a different map still asks you to press Play again. Map names no longer have to match in upper and lower case.
- Copy report has a **MAP** section: the name and where it came from, plus what Eleven sees that could say which map it is.

### 1.10.0
Record every match. Tested in a test copy of TDX, not in a live match yet.

**New**
- **Record every match** switch on the Strategy page. Eleven starts recording a few seconds into each match by itself and saves it when you leave, with the map, the date and every place, upgrade and sell. The towers you already have when it starts become the first steps, like a recording you start yourself.
- Saved as the match ends (when the game sends you back to the lobby), and every 10 seconds along the way, so a crash keeps most of it.
- A match where you did nothing isn't saved.
- Pressing **Stop** saves the recording and ends it for that match. Pressing **Play** on a strategy saves the recording so far and lets the replay take over.
- **Keep the last 10, 25 or 50** matches recorded this way (25 at first). Older ones are removed. Strategies you record yourself, import, or **Keep** always stay.
- Matches recorded by themselves say "recorded by itself" in the list and have a **Keep** button that makes them one of yours.
- One setting per profile, so you can record on one profile and not on another.

### 1.9.0
Aimed abilities. Tested in a test copy of TDX with a made-up Goo Gunner, not in a live match yet.

**New**
- **Auto-ability now uses abilities you have to aim**, like Goo Gunner's or an airstrike. Before, it skipped them. Abilities aimed at the path, at the ground, at an enemy or at a tower all work. Abilities that move, turn or directly control a tower stay manual.
- **Teach it once:** on the Abilities page an aimed ability shows **Teach**. Press it, then use the ability by hand once and aim it like normal. Eleven's window moves out of the way while you do, and its bar says what to do. Eleven keeps the call the game sends, with where the tower, the spot and the game's clock go in it. One teach per ability, shared by every profile.
- **Pick where it aims**, per ability, on its row:
  - **Biggest group**: the middle of the most enemies close together. This is the default.
  - **First enemy**: the enemy closest to the end of the path.
  - **Same spot**: always where you aimed when you taught it. Good for a chokepoint.
  - **Strongest**: for abilities aimed at an enemy, the one with the most health.
  Spots for path abilities are put on the path. Only enemies inside the tower's range count, when the game says what the range is. It only fires while there are enemies.
- **Enemies and the path:** Eleven now reads the enemies on the map (from the game's own enemy list or its enemy folder) and the map's path, to work out who's in front and where the groups are.
- **Several towers with the same aimed ability take turns**, like other chained abilities.
- **If the game turns it down twice in a row**, Eleven stops that ability, shows **stopped** on its row and asks you to teach it again.
- **Backup when the game's call can't be seen** (an executor without a remote hook): Eleven keeps the spot you clicked while teaching, and later presses the ability and clicks the spot on your screen for you. The spot has to be on screen and not behind Eleven's window.
- Copy report has an **AIMED** line: how many enemies Eleven sees and where from, the path it found, and each taught ability.

### 1.8.1
Fixes renaming profiles.

**Fixed**
- **Renaming a profile was buggy:** the Profiles page redrew itself twice a second, so the name box was thrown away while you typed, half-typed names got saved, and the second press of Delete was forgotten. The page now only redraws when something changed, and never while you're typing a name or notes.
- After a rename the card updates in place, so the click that took you out of the name box isn't lost.
- The name box now looks like a box while you edit it and selects the old name, so you can type straight over it. **Esc** puts the old name back, and an empty name isn't saved.
- A rename or new profile made in another Roblox window shows up within 2 seconds.

### 1.8.0
Profiles. Tested in a test copy of TDX, not in a live match yet.

**New**
- **Profiles:** keep several sets of settings and switch between them, for example one for farming and one for hard modes, or one for each account. Open them from the profile name under **Eleven** in the sidebar, from **Profiles** at the top of Settings, or from the sidebar in the lobby.
- **What each profile keeps:** auto-replace, auto-ability, upgrades, auto skip and its waves, auto join and its countdown, the accent colour, interface size, tower pictures, tags, glow, the status card and notifications.
- **What every profile shares:** what Eleven learned about the game (placing, selling, auto skip votes and the auto join you taught), your strategies, the keys, and where the window and status card sit. Making a profile never makes you teach auto join again.
- **Each profile card shows** its name, when it was made and last used, how many times it started and how many matches it played, what it has switched on (auto-replace, auto-ability, auto skip, auto join, accent), which accounts always open it, and your own notes.
- **Use** starts Eleven again with that profile straight away, on the same page, without the 5-second wait. If your executor can't restart it, Eleven keeps your pick and uses it the next time you run it.
- **New profile** starts from the defaults. **Copy** duplicates any profile. Click a name or **Rename** to rename it. **Delete** needs two presses, and the profile in use and Main can't be deleted.
- **Always open this profile on this account:** link a profile to the Roblox account you're on. That account always opens with it, while other accounts keep using the profile picked on them. Handy when you run alts. Each profile has its own file, so two accounts open at the same time don't overwrite each other's settings.
- Your current settings become the **Main** profile, which stays in `Eleven.json`, so nothing changes until you add a profile.
- Copy report has a **profile** line.

### 1.7.0
Tower pictures. Tested in a test copy of a TDX match, not in a live match yet.

**New**
- **Tower pictures instead of names:** the Players page shows everyone's loadout as tower pictures. Towers that aren't on the map are dimmed, the corner shows how many are placed, and the name appears when you hover. The Loadout and Abilities pages show the pictures in place of the letter tiles.
- 65 towers have a picture so far. A tower without one keeps its name or letters as before.
- The pictures live in the `towers` folder of this repo. Eleven downloads each one the first time it's needed and keeps it in `Eleven/towers1` in your executor's workspace, so it's only downloaded once. This needs an executor with `getcustomasset`. Without it, Eleven shows the names as before.
- **Tower pictures** switch in Settings → Appearance, to go back to names.
- Copy report has a PICTURES line: on or off, whether your executor can show them, and how many downloaded.

### 1.6.1
Play Group is taught step by step. Tested in a test copy of the TDX lobby, not in the live game yet.

**Changed**
- **Teaching Play Group now goes one step at a time:** press **Teach** next to the mode and Eleven shrinks to its small bar, out of the way of the game's menus. The bar tells you what to press next:
  1. PLAY GROUP
  2. the MATCHMAKING or PARTY tab
  3. Change mode
  4. the mode
  5. Start Game

  Eleven remembers each button you press and anything the game sends for it, and saves by itself after Start Game. The Auto join page shows each step as it's taught. **Skip step** skips one (if the tab is already picked, you can also just press it again), and **Cancel** keeps what you had before. Clicks on Eleven's own window or bar never count as a step.
- **Joining presses the same buttons** through the game's own click handlers, so menus that only change things on your screen (the tab, the mode) work too. If a press doesn't make the game send its call (or your executor can't press buttons), Eleven sends the call it learned instead.
- **One teach covers the other modes and tabs:** Eleven finds the PARTY tab next to MATCHMAKING, and the Elite or Tower Battles Part 2 row next to Easy, by their text. Those are marked "worked out". When the game's calls name the mode, they're changed to match. When they don't, a worked-out join only presses buttons, so it can never send the mode you taught by mistake.
- Joins taught with 1.6.0 still work. Press **Teach again** to redo them step by step.

### 1.6.0
Auto join through Play Group, sharing what you taught, and a Back to the lobby button. Tested in a test copy of the TDX lobby, not in the live game yet.

**New**
- **Play Group is now the main way to join.** The Auto join page has a **Play** choice: **Matchmaking**, **Party** or **Solo**. Matchmaking · Easy is picked by default. The list under it shows the Play Group modes (Easy, Intermediate, Elite, Expert, Tower Battles Part 2), and you can teach any other mode by typing its name as the game shows it, for example "Halloween 2026".
- **Teaching Play Group:** press **Teach** next to the mode, then do it in the game: Play Group, the Matchmaking or Party tab, Change mode, the mode, then Start Game. Press **Done** once you've pressed Start Game, or let the teleport finish it (you have two minutes).
  - The game can need a few calls in a row (make a group, set the mode, start), so Eleven keeps every call you made, in order, with the same pauses, and sends them again the same way.
  - Left out: things the game sends all the time, mouse and chat, double clicks, leaving, and anything that buys, gifts, trades or invites.
  - If the game hands back an id (a group id), Eleven uses the new one each time instead of the old one. Your own player, name and UserId are saved as "you", so a taught join works for anyone.
  - As with Solo, teaching one difficulty works out the other three when the game sends the mode by name, and Party from Matchmaking (or the other way round) when it sends that by name too. Anything you teach by hand always wins over one that was worked out.
  - **Cancel** while teaching keeps what you had before.
- **Matchmaking waits longer:** finding 3 other players takes a while, so Eleven waits 3 minutes for the teleport before trying again (30 seconds for Party and Solo). The status shows "looking for players (try 1 of 3, next in 2:41)".
- **Share what you taught:** **Copy code** copies everything you've taught as one code (it starts with `ELEVENJOIN1:`). Whoever pastes it in the box and presses **Import** can join without teaching. Every call in a code is checked first, and only game remote calls are allowed.
- **Joins built into Eleven:** codes added to Eleven itself show as "built into Eleven", so players can use auto join without teaching anything. Teaching your own replaces a built-in one, and Forget brings it back.
- **Back to the lobby** (Settings → This match): leaves the match and takes you to the TDX lobby, where Eleven starts again. Press it twice, so a stray click doesn't end your match.
- **Beta tag** on Auto join, in the sidebar and on the page title.

### 1.5.0
Lobby mode and auto join, the first part of full automation (map voting and the match loop come next). Tested in a test copy of the TDX lobby, not in the live game yet.

**New**
- **Eleven opens in the lobby** with a smaller window: Auto join, Strategy, Settings and About. Your match page is kept, so the next match still opens on the page you used last. Switch it off with **Open in the lobby** in Settings → Troubleshooting.
- **Auto join** (lobby only): Eleven starts a match for you.
  - **Teach it once:** press **Teach** next to what you want (for example "Survival · Easy"), then within a minute do it yourself in the game's menus: Play Solo → Survival → Easy. Eleven watches what the game sends and keeps the call that starts the match (it carries "Survival" and "Easy", or its remote is named like play, start or join). Mouse, camera, chat and other noise are ignored. It's saved in `Eleven.json`, so once is enough.
  - **The other difficulties are worked out for you:** when the call carries the difficulty as text, teaching Easy also gives you Intermediate, Elite and Expert, marked "worked out from Survival · Easy". If one of those doesn't work, press **Teach again** on it.
  - **Your own:** type a name under "Teach Eleven" (for example "Group · Hard") and press Teach to save any other way you start a match.
  - **Pick one and switch on Join automatically.** Eleven counts down (5, 10 or 30 seconds, your pick) and joins. **Cancel** stops the countdown and **Join now** skips it. If the game doesn't teleport within 30 seconds it tries again, and after 3 tries it stops and tells you, so it never spams the game.
  - **Forget** removes a taught one, and the difficulties worked out from it.
  - Teaching needs the remote hook (most executors have it). The page says so if yours doesn't.
- The status pill shows auto join in the lobby ("joining Survival · Easy in 7s", "teleporting...").

### 1.4.0
Auto skip and sharing strategies. Tested in a test copy of a TDX match, not in a live match yet.

**New**
- **Auto skip** (Match page, and a row on the status card): votes to skip waves for you. Pick one of three:
  - **Every wave.**
  - **Only these waves:** type a list like `1-10, 15, 30+` (`30+` means wave 30 and up) and press Save or Enter. Only those waves are skipped.
  - **Every wave except these:** the same kind of list, and those waves are never skipped. Handy for boss waves.
  - A wave is the number on your screen when the skip vote comes up. When the game shows a skip button, Eleven votes the moment it appears, once per wave. With no skip button found on screen, it votes 3 seconds into the wave, and twice more 10 seconds apart in case the vote wasn't open yet.
  - **How it votes:** press the game's skip button once yourself and Eleven learns the exact vote from it (saved in `Eleven.json`, so once is enough). Until then it tries the game's remote with "skip" in its name. "Skip vote" on the Match page says which one it uses. If you vote yourself on a wave, Eleven doesn't vote again on it.
  - "Right now" shows what it's doing ("voted to skip wave 12", "not skipping wave 15", "waiting for the skip vote") and how many votes it sent. Off by default.
- **Share strategies:** **Share** on a saved strategy copies a code (it starts with `ELEVEN1:`). Your friend pastes it in the box under Saved strategies and presses **Import**. Imported strategies are marked "imported", and importing one whose name you already have keeps both, numbered. Every step in a code is checked before anything is saved, so a damaged or edited code is refused with the reason ("the code is damaged (was all of it copied?)", "step 4 points at a tower that isn't there"). If your executor can't copy, the code goes in the box so you can select it and press Ctrl+C.
- **Beta tag** on the strategy recorder, in the sidebar and on the page title, until it's been through real matches.
- Copy report has an AUTO SKIP line: mode, waves, votes and which vote it uses.

### 1.3.1
Fixes Eleven not starting in a match after you join from the lobby. Tested in a test copy of a TDX match, not in a live match yet.

**Fixed**
- **Not starting after the teleport into a match:** many executors run auto-execute when you join the game but not again after a teleport, so Eleven ran in the lobby (and showed the lobby notice) but never in the match. Eleven now asks your executor to start it again after each teleport (`queue_on_teleport`). The lobby notice now says "It will start by itself when you join one." In a match it does the same, so going back to the lobby and into the next match works too. It always loads the newest version from GitHub. Executors without `queue_on_teleport` work as before. Turn it off in Settings → Troubleshooting → **Start again after a teleport**.
- **Two copies at once:** when auto-execute and the copy queued for the teleport both start Eleven in the same server, the second one now stops straight away ("already starting" in the console) instead of starting a second window. In the lobby you get one notice, not two. Running Eleven again by hand later still reloads it as before.

**New**
- **"Didn't start" notice:** if something goes wrong while Eleven is starting in a match, a notice appears after 30 seconds telling you to look in the F9 console, instead of nothing happening.
- The console now shows `[Eleven] 1.3.1 · starting` once the 5 second wait is over, so you can tell from F9 whether Eleven ran at all.

### 1.3.0
The strategy recorder: record a match, then play it back in another. Tested in a test copy of a TDX match, not in a live match yet.

**New: recording**
- **Strategy page** (new in the sidebar, under Automation): press **Record**, play the match as usual, and press **Stop** when you're done. You can type a name first; otherwise it's named after the map and the time.
  - **What's saved:** every tower you place (type, exact spot and rotation), every upgrade (which tower and which path, one step per level, so a max-upgrade of 3 levels is 3 steps) and every sell. Each step keeps the wave, your cash and the time when you did it.
  - **Towers are saved by step, not by hash.** An upgrade is saved as "upgrade the tower from step 12, path 1". Hashes change every match, steps don't, which is what lets replay work in a new match.
  - **Started mid-match?** The towers you already have become the first steps, with their current levels, so the recording is still complete.
  - **Left out:** auto-replace putting a dead tower back and re-upgrading it isn't your plan, so it isn't recorded. The tower it puts back keeps its step, so your later upgrades on it still count. Teammates' towers are ignored. Upgrades the upgrade queue buys are kept, since you queued them.
  - **Saved as it goes:** while recording, Eleven saves an "(auto-saved)" copy every 10 seconds when something changed, so a match that ends while recording isn't lost. Pressing Stop replaces that copy with the finished recording. Unloading Eleven (End) also stops and saves.
  - Recording needs the remote hook (shown as "Remote hook · armed" in the sidebar). Without it, Record says why and doesn't start.

**New: replay**
- **Play** on a saved strategy plays it back from its first step. Start it at the beginning of a match, on the map it was recorded on. If Eleven can tell the map is different, it warns you and Play needs a second click.
  - **In order, one step at a time.** Each step waits for your cash and the game's own checks (cost with discounts, tower limits, whether the spot is free), then is sent once and checked: a placement counts once its tower shows up, an upgrade once the level goes up, a sell once the tower is gone. Nothing is sent while you're short of cash.
  - **Follow the waves** (switch under Saved strategies, on by default): no step runs before the wave it was recorded in, so the replay keeps the recording's pace. Turn it off to do every step as soon as you can afford it. Towers you already had when the recording started go down right away either way.
  - **Towers that are already there are used.** If one of your towers of the right type already stands on a step's spot (you placed it, or you restarted the replay), Eleven takes it for that step instead of placing another. An upgrade step the tower already has (you bought it, or the upgrade queue did) is counted as done, so nothing is bought twice.
  - **When a step can't be done** it's skipped after a while, with a notification, and the later steps for the same tower are skipped too: a spot that stays blocked for 30 seconds, a tower limit that doesn't clear in 30 seconds, a placement the game refuses 3 times, a path the game won't take 4 times in a row (usually maxed), or a tower that died and isn't being replaced.
  - **Auto-replace goes first.** While a dead tower is being put back or re-upgraded, the replay waits. A tower auto-replace puts back keeps its step, so the replay carries on with the new one. Towers the replay places get their exact spot handed to auto-replace, and towers it sells are never put back.
  - **Pause**, **Resume** and **Stop replay** sit at the top of the page, with a progress bar and what it's waiting for ("waiting for wave 12", "needs $300 more cash"). The step list shows the last few steps done or skipped, the one it's on, and what's next.
  - The status card (while the window is hidden) shows "Replaying · step 12 of 40" and what it's waiting for. Click it to pause or resume. It shows "Recording" while you record. The sidebar dot on Strategy is red while recording, green while replaying and yellow when paused.
  - Replay places towers with the placement call Eleven learned from you (kept in `Eleven.json`), and falls back on TDX's own PlaceTower call if it hasn't seen one yet. Sells use the sell call it learned from your own sells, or the game's sell remote.
- **Saved strategies** are kept in `Eleven_strategies.json` in your executor's workspace folder, next to `Eleven.json`. Each shows its map, towers, upgrades and sells, and how far it went. **Delete** asks for a second click.
- **Copy report** has a STRATEGY section: recording and replay state, skipped steps and why, and which placement and sell calls are in use.

**Fixed**
- **Eleven's own remote calls and the hook:** whether the remote hook sees Eleven's own calls depends on the executor. Eleven now recognises its own call by its exact arguments and skips it in the hook, and records it where it sends it. Before, on executors where the hook doesn't see them, levels the upgrade queue bought were left out of the re-upgrade history. That only mattered when a dead tower's level couldn't be read.

### 1.2.0
Ability chaining and cash goals. Tested in a test copy of a TDX match, not in a live match yet.

**New**
- **Ability chaining:** when several of your towers have the same ability (say three Commanders with Call to Arms), auto-ability makes them take turns instead of firing them all at once. They're spread evenly over the cooldown, one every cooldown ÷ towers (3 Commanders on a 20s cooldown: one every ~7s), so the effect never drops. Eleven reads the full cooldown from the ability, or learns it from the countdown right after the first use. On by default. Turn it off in Abilities → **Chain the same ability**. Each chained ability shows "chained, one every Xs" on the Abilities page.
- **Base health** (top bar, Overview and Match page): Eleven looks for it in TDX's own match data, in the game's values and attributes, and in the health number on your screen (like `1,500 / 2,000` or `75%`), and uses the best one. Boss bars and health bars over enemies and towers don't count. If it shows a dash or the wrong number, press **Choose source** under Match → **Base health source** and pick the right one; **Automatic** goes back. Copy report lists everything it found.
- **Cash goals** (Match page): type an amount ("5000", "12.5k") or click a tower from your loadout, which shows its cost with the game's price changes. Eleven sends a notification the moment you have enough: "You can afford Railgunner ($2,400)". It works while the window is hidden too, unless you turned off Settings → In the world → **Notifications while hidden**. Each goal shows a progress bar and how much is left, and goes away once announced. Up to 6 at a time. To have Eleven buy an upgrade by itself, use the upgrade queue.

### 1.1.0
The upgrade queue. Tested in a test copy of a TDX match, not in a live match yet.

**New**
- **Upgrade queue:** line up upgrades like "Medic to 4 · 1, then Oil Derrick to 3 · 1", and Eleven buys each level the moment you can afford it.
  - **Adding a tower:** open one of your towers on the Towers page. Under **Upgrade queue**, pick the level you want on each path with − and +, then press **Add to queue**. Open it again to change the levels (**Update**) or **Remove** it.
  - **Upgrades page** (new in the sidebar, under Automation): the queue in order, with each tower's level now, its target and what it's waiting for. **Up** / **Down** reorder it, **Remove** takes one off and **Clear** empties it. The switch at the top pauses or resumes buying. The sidebar badge shows how many towers are queued.
  - **How it buys:** top of the list first, one level at a time, path 1 before path 2. Before each level it runs the game's own checks (cash with discounts, rebuilding, ability in use), so nothing is sent until the game would take it. While you're short of cash it shows "waiting for cash ($X more)". It waits for the new level to show before buying the next, so it never buys two by accident.
  - **Auto-replace goes first:** while a dead tower is being replaced or re-upgraded, the queue waits.
  - **When it stops:** a tower that reaches its target, is sold or dies leaves the queue with a notification. If the game refuses a level 4 times in a row while its checks pass (usually a maxed path), that tower is taken off the queue.
  - The queue lasts for the match, since towers get new hashes every match. It's listed in Copy Report.

**Fixed**
- **Doubled upgrade history:** with the remote hook, each re-upgrade was recorded twice. When a tower's level couldn't be read, re-upgrading a dead tower again could then buy too many levels.

### 1.0.5
Tower Defense X only. Not tested in a live match yet.

**New**
- **Only in TDX:** Eleven checks it's in Tower Defense X (Roblox universe 3541611379, which holds both the lobby and the match place) before it starts anything. In any other game it doesn't load. It just shows a notification that it only runs in Tower Defense X, the same way it does in the lobby. Any TDX place other than the lobby loads as before, so new modes still work. The IDs are the `PLACE` line near the top of `Eleven.lua`.
- The check happens before the 5 second wait, so in the lobby or another game the notification shows straight away.

### 1.0.4
Removes the stutter every few seconds. Measured in a test copy of a late-game match. Not tested in a live match yet.

**Fixed**
- **Stutter every 10 seconds:** to find the wave, cash and your loadout, Eleven read every object in ReplicatedStorage, your player and your screen in one go (over 30,000 in a late match): the wave every 10 seconds, cash every 30 and the loadout every 45. Each read froze a frame. These lookups now skip models and parts (tower models, maps and effects, where those numbers never are), skip Eleven's own windows, and run a slice per frame in the background. Once the wave is found on your screen, Eleven only looks again once a minute, and cash every 2 minutes. The loadout only reads the game's tower folders when your loadout slots don't answer. In the test match the slowest frame went from 266 ms to 16 ms, and Eleven's total work dropped by about 60%. That test runs much slower than Roblox, so real numbers are lower.
- **Tower list while you can't see it:** the Towers table is only filled while the Towers page is on screen, not twice a second in the background.
- **Searching for the tower list:** when the game's tower list can't be found, Eleven looks less and less often (15 seconds, 30 seconds, 1 minute, then every 2 minutes), since each look reads the whole of the game's memory. It still checks for TDX's tower module every 4 seconds until the game has loaded it.

**New**
- **Performance on the About page:** how much of each frame Eleven uses, its slowest moment and how many requests it sent the game in the last minute. Requests are only placements, upgrades and abilities. The same numbers are at the top of Copy Report.

### 1.0.3
Waits for you to load in. Not tested in a live match yet.

**New**
- **5 second start:** right after you join (from auto-execute, or the moment the match loads), Eleven waits 5 seconds before it starts, so your character and the game's own scripts load first. If you run it in the middle of a match, when you've been in the server more than 30 seconds, it starts straight away.

### 1.0.2
Lobby detection. Not tested in a live match yet.

**New**
- **Lobby:** Eleven only loads in a match. Run it in the lobby (place 9503261072) and it doesn't start anything, no remote hook, no tower scan, no window. It just shows a notification that you're in the lobby for 8 seconds. Every other place, including the match place 11739766412, loads as before. The place IDs are the `PLACE` line near the top of `Eleven.lua`.

### 1.0.1
Fixes the game not loading its data when Eleven runs from auto-execute or the moment you join. Not tested in a live match yet.

**Fixed**
- **Game data not loading:** in its first seconds Eleven required six of TDX's own modules (TowerClass, GameClass, PlayerClass, ResourceManager, Enums and PlacementHandler) to read the tower list and tower costs. When Eleven ran before the game had loaded them, those modules started up inside Eleven too early, and the game was then handed that half-set-up copy, so the match never picked up its data. Eleven now only uses modules the game has already loaded, and picks them up as soon as it has. On executors that can't tell which modules are loaded, it waits until the game has been running for 30 seconds. Until then the tower list comes from the game's memory or the tower folders, as on executors without the module.

### 1.0.0
A rebuilt window and a round of fixes from a full read of the code. The engine under it (tower list, auto-replace, abilities) is the same one that was checked in live matches up to 0.7.0. The new window ran without errors in a test copy of a TDX match, but it hasn't been run in a live match yet.

**New**
- **New look:** a wider window with grouped sidebar pages and icons, cards, a smoother page switch, and Builder Sans text. The sidebar shows how many towers and players there are, and a green dot when auto-replace or abilities are on.
- **Overview page** (opens first): wave, cash, base health and your towers, both automations with their switches, the last things that happened, and whether Eleven found what it needs.
- **Towers page:** sort by hash, name, level or stats. Each row shows the tower's level and a health bar. The inspector slides in beside the list, with live stats, info, and the attributes and path folded away until you need them.
- **Notifications:** pop-ups in the top-right corner for replacements, deaths, upgrades and abilities, up to 4 at a time. They also show while the window is hidden; turn that off in Settings → In the world → **Notifications while hidden**.
- **Recent activity:** what auto-replace and abilities did this match, on the Overview page and in Copy Report.
- **Accent colour:** Iris, Ocean, Mint, Sunset or Rose (Settings → Appearance).
- **Interface size:** 90%, 100%, 110% or 125%. The window always fits your screen.
- **Minimise and zoom:** the yellow dot shrinks Eleven to a small pill with wave, cash and towers; click it to open again. The green dot makes the window bigger, and Eleven remembers which size you used.
- **Players page:** each player now shows their avatar.
- **Status card:** cleaner, with wave, cash and towers as three numbers. The Auto-replace and Abilities rows have their own small switches.
- **Settings → Reset:** **Centre the window** brings the window and status card back. **Reset all settings** (click twice) resets everything except the learned placement format.
- **Log tower remotes** switch in Settings → Troubleshooting (it only existed in `Eleven.json` before).

**Fixed**
- **Broken settings file:** a hand-edited or damaged `Eleven.json` can't stop Eleven from loading any more. Values of the wrong type are skipped and the rest are kept.
- **Window off screen:** the window and status card are kept on screen when Eleven loads, after you drag them, and when the game window changes size. Before, a window saved on a bigger screen could load where you couldn't reach it.
- **Clicks through the status card:** clicking a row on the status card could also click the game behind it.
- **Endless re-upgrade:** when the game kept refusing an upgrade that passed every check, Eleven sent it again forever. It now stops after 6 refusals. While it waits for cash it checks less and less often (up to every 10 seconds) instead of every frame.
- **Stuck loadout scan:** an error while reading your loadout could stop it from ever updating again.
- **Stuck tower-list search:** an error during **Find tower list** could leave it "searching" for a minute.
- **Clear waiting list:** a tower being placed when you cleared the list still spent your cash re-upgrading afterwards.
- **Reading itself:** when the executor puts Eleven's window in PlayerGui, Eleven could read its own labels as the wave, cash or loadout.
- **Inspector jumping:** when the tower you were looking at died, the inspector could switch to the tower next to it in the list. It now closes.
- **Key change stuck:** clicking somewhere else while Eleven was waiting for a new key left it waiting. It now cancels.
- **Old wave on the status card:** the card kept showing the last wave after a match ended.
- **Placements through RemoteEvents** were judged refused too early.
- "1 towers" and similar wording.

**Faster**
- **Remote hook:** Eleven started a new thread for every remote call in the whole game (hundreds a second in late waves) just to see if it was a tower remote. It now checks against a short cached list inside the hook and only does more work for tower remotes.
- **Settings saves:** changing several settings at once writes `Eleven.json` once instead of once per change.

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
