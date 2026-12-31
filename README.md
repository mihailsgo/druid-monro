# MonroTracker

World of Warcraft addon: ability trackers, ability glow, absorb icon, trinket reminders and class helpers (Druid, Death Knight, Vengeance Demon Hunter, Brewmaster Monk). Copy the `MonroTracker` folder into `World of Warcraft\_retail_\Interface\AddOns\`.

It also has a runic power bar and a Bone Shield tracker for Death Knights, and Fury, Soul Fragments, Voidfall, Untethered Rage, Fiery Brand and Consume Magic displays for Vengeance Demon Hunters, and Stagger, Purifying Brew, Celestial Brew, Shuffle and energy displays with button highlights for Brewmaster Monks (see below). It works on other classes too: the Druid-only features (Bear Form text, Moonfire indicator, Rage panel, Enrage panel,
Heart of the Wild reminder and Apex proc) stay off and disappear from the settings window, while the class-independent ones keep
working - **Ability trackers**, **Ability glow**, the **External defensives** row, the **Combat potions** row, the **Potion countdown**, the **Absorb shield** icon, the **trinket** voice reminder and action-bar glow, the voice
selection and the minimap button. (The "Only while Frenzied Regeneration is active" absorb option is Druid-only too.)

Open the configuration with `/mtr` (or `/monrotracker`), or via **Game Menu > Options > AddOns > MonroTracker**.

## Settings window
The settings are one window with a sidebar listing every feature: **General**, **Bear Form text**,
**Moonfire indicator**, **Ability trackers**, **Ability glow**, **Rage panel**, **Enrage panel**, **Dispel** (Druid), **External defensives**, **Combat potions**, **Potion countdown**, **Absorb shield** and **Voice reminders**. Each feature page groups its options in a titled panel; the panel
title is the feature's **on/off checkbox**, and its options are dimmed while the feature is off. A dot next to each
sidebar entry shows at a glance whether that feature is on (green) or off (grey). **Unlock to move** and
**Reset all** stay at the bottom of the sidebar on every page. The game does not let addons open the window in combat; `/mtr` then
says so in chat.

### Each character has its own settings
Every setting and every position belongs to the character you are playing: which features are on, sizes, colours, where each
element sits, the tracker and glow lists, the chosen trinket and voice, and the minimap button. Changing or resetting them on one
character leaves the others alone.

Until 2026-12-30 all characters shared one set. That set is kept as it was, and each character starts from a copy of it the
first time it logs in with this version, so nothing moves at first. A new character starts from it too; **Reset all** gives it
the plain defaults instead. Without an old set, every character starts from the defaults.

In the saved file (`WTF\Account\<account>\SavedVariables\MonroTracker.lua`) a character's settings are in
`MonroTrackerDB.chars["Name - Realm"]`. The old shared set and the diagnostic records named below (`MonroTrackerDB.brewDiag`
and so on) are in `MonroTrackerDB` itself.

## Features

### 1. Not in Bear Form text
Shows a text on screen whenever you are a Druid and not in Bear Form.

- **Only show in combat** - on by default; turn it off to show the text all the time.
- **Only show in dungeons** - off by default; when on, the text shows only inside 5-player dungeons (not raids or the open world).
- **Text** - any string you like.
- **Font** - built-in fonts, plus every font registered with LibSharedMedia if an addon provides it.
- **Color** - color picker.
- **Font size** and **outline**.

### 2. Moonfire proc indicator
Shows a Moonfire icon while Moonfire is procced (Guardian's Galactic Guardian). Detected through the spell-activation
overlay for Moonfire, with the Galactic Guardian aura as a fallback.

- **Glow effect** - None, Pulse, Pixel border, or Blizzard proc (falls back to Pulse if the client lacks that art).
- **Size** - 24 to 200.
- **Location** - drag it.

### 3. Ability trackers
Has its own page, with the tracker list on the left and the selected tracker's settings on the right. Each tracker shows a text while its ability has no charge or is on
cooldown (e.g. "NO CHARGE", "NO KICK"). Create up to 10 independent trackers, each with its own:

- **Ability** - spell name (of a spell you know), part of one, or spell ID. The abilities that fit are listed under the box
  as you type: Enter takes the first, a click any of them (see **Ability glow** below).
- **Text**, **font**, **color**, **font size**, **outline**.
- **Location** - drag it. Trackers can be enabled/disabled or removed individually.

Trackers hide automatically if you do not know the spell (wrong spec/talent). Short cooldowns (the global cooldown)
are ignored.

Each character has its own tracker list. A character's first list is what its class had in the old shared settings, so a Demon
Hunter does not see a Druid's Wild Charge. Before 2026-12-11 there was one list for every class; it is kept as it was, and a
character takes over the trackers from it whose ability it knows (checked as your spells load, so a talent you take later still
brings its tracker over). Each old tracker is taken over once, so one you remove does not come back.
`/mtr trackerdebug` lists the old trackers this character has not taken over.

In combat the client hides cooldowns and charges from addons or reports them as ready, so a tracker does not rely on
reading them there: a successful cast (matched by ID or by name, so form-specific versions such as Wild Charge's count)
starts the addon's own timer - the longest cooldown seen, or the spell's base cooldown - and charge abilities count their
charges down and recharge them the same way. Out of combat the client's reading takes over again; in combat only a
reading that shows the ability still on cooldown is believed, never one that says "ready". Several casts of the same ability within a second (Charge reports two, with different spell
IDs) count as one use.

For a charge ability the client still says in combat whether a recharge is running. When that stops, every charge is
back, so the addon believes so at once; when it starts with no cast seen (the spell ID hidden, as in raid boss fights),
that counts as a use. And the time from its start to its stop, divided by the uses seen meanwhile (the recharges run
back to back), is the recharge length, measured: it replaces the remembered one and is kept between sessions. That is
what Fiery Brand needed: it was remembered at 60 s but recharged in about 44 s or less in the 2026-12-16 keys (haste),
so after a brand the addon thought the second charge was still recharging for up to 16 s after it was back, and Fiery
Brand did not glow. A one-charge ability counts one use per recharge (a free Metamorphosis during it adds none). Out of
combat the client's recharge length (sped up by its rate) is used until one has been measured. `/mtr trackerdebug` prints, per tracker, what the client reports, what the addon believes and
the last casts it saw.

Since 2026-12-24 the client's "on cooldown" flag counts for charge abilities too: it is on only with no charge left, so
while it is on the ability is not ready, whatever was counted. Before, the use of the last charge could be missed if its
spell ID was hidden (the recharge was already running, so nothing was seen to start), and Fiery Brand's bar button could
stay lit with no charge. When the flag goes off, one charge has just come back. A recharge said to have stopped while
the flag is still on is not believed. `/mtr glowdebug` shows the flag, how often it corrected the count, and how many of
your casts had a hidden spell ID.

### 4. Ability glow
Works on every class. The **Ability glow** page keeps a list of abilities for the character you are playing (its first list is
what its class had in the old shared settings) with no limit on its size. Type a spell name (of a spell you know), part
of one, or a spell ID: the abilities that fit are listed under the box as you type. Enter adds the first one, a click adds
any of them, so "invoke ni" and Enter adds Invoke Niuzao, the Black Ox. Capitals and punctuation do not matter; names
that start with what you typed come first, and your current spec's abilities before your other specs'. Leaving the box
without Enter adds only a full name or an ID, never a guess. Each row of the list has a checkbox to switch that ability
off without removing it, and a **Remove** button. The status column shows live whether the ability is **ready**, **ready - not enough to cast**, **on
cooldown** or **not known**.

While an ability can be used, every action-bar button that casts it glows with the same Blizzard proc glow as the trinket,
and the glow stops while it is on cooldown or out of charges (a charge ability glows while it has at least one charge).
Buttons are found whether the spell is placed directly or through a `/cast` macro, on the default Blizzard bars,
**ButtonForge**, and LibActionButton bars (**Bartender4**, **ElvUI**). Abilities you do not know (wrong spec or talent)
never glow. While the settings are open every enabled ability is previewed as glowing. The panel title is the on/off
switch for the whole page.

Cooldowns are followed exactly like the ability trackers do (the addon's own timer from your casts when the client hides
cooldowns in combat), and an ability can be in both lists. `/mtr glowdebug` lists, per ability, its state and which
buttons hold it.

**Only while you can pay its cost** (on by default, every class): an ability that costs something glows only while you
have enough for it, so Chaos Nova (25 Fury) waits for 25 Fury. The addon asks the client whether the spell is usable,
which it still answers in combat (ButtonForge and LibActionButton bars colour their buttons by it). If that answer ever
comes back hidden, the cost is compared with your power when both can be read; when neither can, the cost is not checked
and the ability glows as it did before. `/mtr glowdebug` shows each ability's cost and which of the two decided it.

**Death Knights** get one built-in rule on this page, **Heart Strike: glow while Death and Decay is on you**: Heart Strike's
buttons glow while you have the Death and Decay buff (spell 188290, "Heart Strike will hit up to 5 targets") and Heart Strike is
usable (rune or runic power available). If the client will not show the buff in combat, the addon falls back to a 10 second timer
started by your own Death and Decay cast, so it can stay lit for a moment after you step out of it. `/mtr glowdebug` shows
which of the two it is using.

**Demon Hunters** get **Fiery Brand: no glow while its buff is on you** (on by default). The Fiery Brand buff on you
(207771) is the defensive; Fiery Brand glows again only once it is gone, so a charge is not spent while it still runs: a
second brand on the same enemy restarts it and the time it had left is lost (combat logs, 2026-12-15). The buff restarts
at 12 s with every brand, including each Burning Alive spread to the next enemy (one a second), so in a pack it can stay up
far longer than one cast: 12-30 s after a single cast in the 2026-12-17 keys, over a minute with recasts.

The buff is hidden from addons in combat, so the client decides: an invisible engine aura slot on you holds the buff, and
Fiery Brand's glow sits in a frame that the slot's text closes while the buff is there. The glow can come back in the
buff's last second. If the buff is taken away early (you die, you leave the instance), the frame stays closed until the
combat ends; once you are out of combat and the buff is gone, it is opened again. Where the client cannot build that slot,
the glow is held off for a set time after each cast instead (the slider below the option, 12-30 s, default 12, the buff's
own length), which cannot follow the spreads. Out of combat the buff can be read and is believed directly.

In raid boss fights the spell ID of your own casts can come back hidden, so the timer also starts when Fiery Brand starts
recharging (a brand from full charges; the client says whether it is recharging even then). `/mtr glowdebug` shows whether
a brand is up and why, how many of your casts came with the spell ID hidden, and how the buff slot stands on each Fiery
Brand button (built, buff seen, its text width, any problem the client reported). The same lines are saved in
`MonroTrackerDB.glowGateDiag` two seconds after each combat and at logout / reload.

They also get **Metamorphosis: no glow while it is up** (on by default): a free Metamorphosis (Untethered Rage) does not
start the cooldown, so without this Metamorphosis counted as ready and glowed all through it. It leaves the glow while
the Metamorphosis buff can be read, and in combat, where it is hidden, for 10 s after each Metamorphosis cast (a free
one's length; casts add up like the buff). A paid one starts the cooldown, which keeps it off the glow anyway.
Since 2026-12-18 Metamorphosis is taken off the Demon Hunter list once (with its measured recharge, 11.6 s, which was
wrong: it lit the gold glow with 44 s of cooldown left). The Vengeance page's Metamorphosis and Untethered Rage glows
cover it; you can add it back, and its recharge is then measured again.

### 5. Rage panel
A rage bar shown while you are in Bear Form.

- **Width** (50 to 600) and **height** (8 to 100).
- **Color** - color picker for the bar.
- **Show rage number** and **Only show in combat**.
- **Glow when rage is full**: a pulsing golden border around the bar while rage is at maximum (always shown while previewing/unlocked).
- **Location** - drag it.

#### Energy bar (Feral druid)
Shown in the sidebar as **Energy bar**, under the combo point bar. An energy bar shown while a Feral druid is in Cat Form,
with a white **split line** at an energy value you choose (default 50). Energy past the line is drawn in its own color
(green by default), so you see at a glance when you have, say, enough for a full Ferocious Bite.

- **Split line at** (0 to 150 energy, 0 = no line). The value is energy, not a percentage: 50 puts the line at half of a
  100-energy bar, and further left if a talent raises your maximum. A value at or past your maximum hides the line.
- **Color** for the fill up to the line and **Color past the split line** for the fill beyond it.
- **Recolor the whole bar once energy reaches the line** - off by default; when on, the whole fill turns the past-the-line
  color from the line on, not only the part to the right of it.
- **Glow the side past the line once energy reaches it** - on by default. A pulsing border and halo in the past-the-line
  color appear around the part of the bar to the right of the line as soon as energy reaches it, and the fill there
  lights up, so you notice it without reading the bar. With **Recolor the whole bar** on, the glow goes around the whole bar.
- **Width**, **height**, **Show energy number** and **Only show in combat** work like the rage panel's.
- **Location** - drag it. While previewing outside Cat Form the bar shows energy halfway past the line, so both colors
  and the glow are visible.
- The client hides the energy number from addons in combat; the bar never compares it with the line (each side of the line
  is its own bar fed the raw value, and the glow is built the same way), so the colors and the glow stay right in combat.
  `/mtr energydebug` prints what the bar reads.

#### Runic power bar (Death Knight)
Death Knight only, shown in the sidebar as **Runic power bar**. The same kind of bar as the rage panel, for runic power, with a
white **split line** at 75% of the bar and a pulsing icy-blue **glow** while runic power is at or above that line. The glow is
a bright double border with an outer halo plus a wash over the bar itself, so it is hard to miss.

- **Split line and glow at** (1 to 100 percent of the bar, default 75) moves the line and the glow threshold together; the
  percentage is of your maximum runic power, so it stays right if a talent raises the maximum.
- **Width**, **height**, **color**, **Show runic power number**, **Only show in combat** and **Glow when at or above the split line**
  work like the rage panel's. Unlike the rage panel it is not tied to a form, so it is shown whenever you are a Death Knight.
- **Location** - drag it.

#### Bone Shield tracker (Blood Death Knight)
Blood Death Knight only, shown in the sidebar as **Bone Shield**. An icon with the **time left** on it and your Bone Shield
**stack count** under it. In combat the client hides Bone Shield from addons altogether (the buff is not even found, secrecy
level 2), so Lua cannot read or format it. Instead the tracker is drawn by the game itself: a hidden aura container (the 12.1
engine aura display, the same technique EllesmereUI uses) holds one slot filtered to Bone Shield, and the engine builds the icon,
the count and the countdown from the real buff, in and out of combat. Our code only styles those parts once, while the button
is being built; the button is closed to addon code afterwards.

- **Icon size**, **Stack font size** and **Time font size**.
- **Tenths of a second below** (default 5; 0 = whole seconds only). Whole seconds are rounded down, so "5" means five full
  seconds are left.
- **Low time below, seconds** (default 5; 0 = never) and **Low stacks below** (default 5; 0 = never) are the two "refresh it
  now" limits. Under the time limit the timer turns red (a colour curve the engine evaluates against the hidden remaining
  time).
- **"REFRESH" if low in combat** (on by default) - the preventive warning: while you are in combat and Bone Shield has less
  time left than the time limit **or** fewer stacks than the stack limit, a red **REFRESH** shows by the icon. Lua cannot
  see either number in combat, so this is a second engine slot on the same buff with two texts, one bound to the remaining
  time and one to the stack count. Each goes through a number formatter whose breakpoints print "REFRESH" below the limit and
  nothing from the limit on, so the engine makes the comparison. Our code only fades the slot out while you are out of
  combat.
- **REFRESH position**, **REFRESH font** and **REFRESH font size** (default: above the icon, Friz Quadrata, 22). The
  position is above, below, left or right of the icon, where the message moves with the icon, or **Own place**: a spot of
  its own anywhere on the screen. Dragging the message while unlocked picks Own place by itself; choosing a side again puts
  it back, and the own place is remembered. The engine's two texts are pinned to the middle of a frame of ours, so moving
  the message needs no rebuild; the font and its size are baked in like the tracker's fonts. The font list is the built-in
  fonts plus anything LibSharedMedia offers. Saved settings from before this existed keep the size the message was shown
  at (it used to scale with the icon).
- **Show stack count**, **Show time left**, **Cooldown swipe on the icon** and **Only show in combat**. Out of combat nothing
  is shown while Bone Shield is down (no faded icon).
- **Warn if missing in combat** (on by default) - while you are in combat without Bone Shield, the icon's place shows a red,
  pulsing Bone Shield icon with a yellow "!" on it. Nothing is read for this: the warning is our own icon lying *under* the
  engine's one, which is only shown while the buff is up and then covers it completely. Lua only supplies "in combat"
  (from the combat start and end events). It is off while unlocked or while the settings are open (the sample is shown).
- **Say "Refresh Bone Shield"** (on by default) - one recorded clip (`Sounds/BoneShield.ogg`, Zira voice) for three moments,
  all in combat only. **Test voice** plays it.
  - **Bone Shield drops off you.** Exact: `C_UnitAuras.AddAuraSound` with the **removed** trigger on Bone Shield, since Lua
    cannot see the buff in combat.
  - **It falls under 5 stacks.** Exact, but it needs the **Ossuary** talent: Ossuary keeps a buff of its own (219788) on you
    for as long as you have 5 or more stacks, so the same **removed** trigger on that buff marks the moment. The limit is
    the talent's 5, not the stack slider's; the slider at 0 switches it off.
  - **Under the time limit** (the *Low time* slider; 0 = off). Worked out, not observed: the engine plays no sound for
    "little time left", so the addon keeps a clock of its own. Bone Shield lasts 30 seconds from the last time it gained
    stacks, and that happens on your own casts, which the client does report: Marrowrend and Death's Caress always, and by
    default Dancing Rune Weapon, Reaper's Mark, Gorefiend's Grasp and Death Grip. Whenever the buff can be read (out of
    combat, unrestricted content) the clock is set from the real expiry instead, and each cast is checked against it: a
    listed spell seen three times not to move the buff is dropped, an unlisted one that does move it is learned. It
    speaks once per window, and right at the pull if the buff was already that short going in. If it speaks early, a
    spell that refreshes Bone Shield is missing from its list; `/mtr bonedebug` shows the clock and what it has learned.

  Engine sounds are registered like the Apex clip (not allowed in combat inside instanced PvE, retried when combat ends).
  Out of combat the clip is muted (`MuteSoundFile`), so the buff running out after a fight stays silent. Nothing is said
  at the start of a pull where you simply have no bones yet - the warning icon covers that. When Bone Shield runs out
  with 5 or more stacks, the drop and the Ossuary sound fire together.
- Fonts, the two limits and the first three checkboxes (stacks, time, swipe) are baked into the displays, so a change builds
  a fresh display half a second after you stop moving the slider; already-built displays are reused. Size and position
  apply at once.
- **Location** - drag it. Unlocking, or having the settings window open, shows a sample (8 stacks, 12.3s, and REFRESH when
  that is on) instead. While unlocked the REFRESH sample is a handle of its own: drag it to give the message its own place.
- The stack number itself is not coloured when low; the REFRESH message is the low-stacks signal.
- `/mtr bonedebug` shows whether the engine display was built, its last error, what Lua itself can read of the buff, whether
  the warning is on, the REFRESH slot (limits, built or not, any problem the client reported), its place and font, and
  for the voice: whether each engine sound is registered, whether Ossuary is talented, the state of the time clock and
  the casts it has learned.

#### Vengeance Demon Hunter: Fury, Soul Fragments, Voidfall, Untethered Rage, Fiery Brand
Demon Hunter only, shown in the sidebar as **Fury bar**, **Soul Fragments** and **Voidfall**, and drawn while you are in the
Vengeance spec (or always while unlocked or the settings are open). All three numbers are hidden from addons in combat, so
none of them is read by Lua:
- **Fury bar**: a status bar fed the (hidden) Fury value, with the number on it. An optional split line at a Fury value
  (`0` = none) with a pulsing border once Fury reaches it, done with gate status bars as on the runic power bar.
- **Soul Fragments**: one pip per fragment (3-6 pips, default 6), filled from Soul Cleave's cast count
  (`C_Spell.GetSpellCastCount(228477)`, the same source EllesmereUI uses), polled ten times a second. Optional recolor when
  all pips are full, a glow from a chosen count (default 4) and the count as a number to the right of the pips. EllesmereUI
  notes that on 12.2 status bars refuse this count; there only the number would still work.
  **Style**: the pip bar, or **Icon with stack count**, the Soul Fragments icon with the count in its lower right corner like
  a buff (optionally a dim icon at 0). **Hide when you have none** shows nothing at all at 0 fragments, in either style:
  everything is drawn inside a clipping frame that reaches only as far as the fill of an invisible 0..1 status bar fed the
  count, so the engine cuts it away at 0 without Lua comparing the hidden number. (Voidfall does the same with
  "Dim icon at 0 stacks" off.)
- **Voidfall** (Annihilator hero talent): an engine aura container, as for Bone Shield, draws the buff's icon and stack count
  in or out of combat. The stack number turns gold from **Ready at** stacks (default 3, meteors ready), a comparison the
  engine makes through a number formatter. A dim icon sits underneath while you have no Voidfall. Voidfall is three buffs
  (combat log, 12.1.7): 1256301 holds the stacks you build (1-2), 1256302 replaces it at 3 ("ready", spent by Spirit Bomb /
  Soul Cleave), and 1256322 counts the meteors falling for about five seconds after. The icon and the glows watch only the
  first two; the meteor buff would otherwise read as 1-3 stacks right after you spend them.
- **Fragment glows** (own sidebar entry): **Spirit Bomb** glows on your action bars from 5 Soul Fragments and **Soul
  Cleave** from 3 (each: on/off, count, Blizzard proc or pulsing border, colour). A separate **Voidfall** glow (own style
  and colour, purple proc by default) shows on top while Voidfall is at 3 stacks - on Spirit Bomb by default, optionally on
  Soul Cleave, and by default only together with the fragments. Works on the bars the Glow page supports (default bars,
  ButtonForge, Bartender4/ElvUI). In combat Lua never sees either number: the fragment glow sits in a clipping frame sized
  by the fill of an invisible status bar fed the count, and the Voidfall glow in a clipping frame sized by the width of an
  invisible engine aura text that is one narrow character below the ready stacks and a long run of letters from them on.
  When Voidfall drops the text keeps its last count,
  which is always 1 (the ready buff is spent 3 -> 2 -> 1 -> gone), so the glow goes away with it.
- **Metamorphosis glow**: Metamorphosis glows while you have no Voidfall or at most 1 stack (the stacks, from 1 to 5, the
  style and the colour are yours to choose). It is an inverse clip: open while the engine stack text is the narrow one,
  which is the case at low stacks, before any Voidfall has been seen, and after Voidfall drops (its last count is 1).
  It stays off while **Metamorphosis is on cooldown**. **Also glow while a free Metamorphosis is running** (on by default
  since 2026-12-24) decides what happens during a free one, which does not start the cooldown. On: every Metamorphosis
  gives 3 Voidfall, so the glow goes dark and comes back once those are spent, and you press the paid one then. That is
  how +23 and +24 keys are played (Warcraft Logs, 2026-12: 32 of 36 paid ones that came ready during a running
  Metamorphosis were pressed before it ended; at +20 to +22 it was 9 of 30). The paid one restarts Metamorphosis at 20 s,
  so what is left of the free one is lost (about 4 s in the combat logs). Off: the glow stays off for 10 s after each
  Metamorphosis cast (the length of a free one; casts add up like the buff). Metamorphosis is a one-charge spell, and
  its recharge and its plain cooldown do not always agree (2026-12-16 the cooldown stayed empty during the recharge; 2026-12-18 the recharge said stopped with
  44 s still on the button), so both are read and either one running keeps the glow off; the client says whether each
  runs even in combat. The Untethered Rage glow is not held back: a free Metamorphosis on
  top of a running one adds its 10 s (five casts in the logs, each Metamorphosis ending about 30 s after the paid one).
- The stack text is never empty (an empty text may leave the clip nothing to measure from; EllesmereUI's gates use a
  narrow character too), starts 48 px left of the glow area so the narrow text ends before it, and no clip is more than
  a few thousand pixels wide.
- Engine rules these glows follow (12.1): an aura container stamps a layout aspect on its content, so the clips that
  follow its stack text are created with Blizzard's `DisableUntrustedLayoutScriptsTemplate` (a plain frame's anchor was
  refused: "Anchoring disallowed as dependent object would inherit forbidden aspects: UntrustedLayoutScriptExecution");
  in combat the engine's button refuses addon calls (its shown state included), so nothing reads it, and the frames the
  engine content hangs from are placed and shown out of combat only (holders go by alpha in combat).
- **Untethered Rage** (own sidebar entry; any Demon Hunter spec): the buff (1270476, 12 s) that lets you cast
  Metamorphosis without its cooldown, removed when you cast it. It never stacks, and Metamorphosis itself is one charge
  (combat logs). With Metamorphosis ready too you have two: a press uses the free one first and keeps your normal one (in
  every clear case in the logs a paid Metamorphosis followed 12-25 s later), so the icon and its time show whenever you
  have the buff. **Only while Metamorphosis is on cooldown** (off by default since 2026-12-18; a saved "on" was moved
  back once) hides the icon and the bar glow while Metamorphosis is ready; each hangs from a frame of ours whose alpha is
  "on cooldown", fed ten times a second from the recharge and the cooldown the client reports in combat (either one running). An engine aura container draws its icon with a swipe and the time left
  (tenths under 3 s, red under 4 s), shown only while you have it (optionally a dim icon otherwise), and **Metamorphosis glows**
  on your action bars meanwhile (style and colour yours, green proc by default; drawn over the low-Voidfall glow).
  **Red countdown in the last 4 seconds** (on by default, in the bar glow panel): each Metamorphosis bar button also shows
  the time left, big and red, once less than 4 s of the buff remain. It is a duration text on the glow's engine button
  whose colour curve is transparent above 4 s, so the engine shows it only then, in combat too (the glow's animations
  play for the whole buff and cannot change with the time left). Why 4 s: in the 24 top Vengeance runs compared in
  2026-12 (Warcraft Logs, +22 to +24) half the free Metamorphosis were pressed within 2 s, 9 in 10 within 8 s, and 4 of
  1,027 ran out; your own runs lost about 1 in 5. Hold one for the next pack only while 4 s or more are left.
  `/mtr vengeancedebug` says whether the client took the countdown on each button. The glow
  is built inside the engine's own button for the buff, so the engine shows it exactly while the buff is up, and its
  animations are handed to that button (`AddAuraShownAnimation`), which plays them only then. That button refuses addon
  code once made, so a new look builds a new one, out of combat.
  The **icon glows too** while you have the buff (on by default): style, colour, its own size and brightness (the bar
  glows' size and brightness are on the Glow look page; the thick border width is shared). It is made inside the icon's
  engine button the same way, so it shows exactly with the icon. With the settings window open, a preview icon shows
  the look as you change it; the live icon takes a new look half a second after the last change, out of combat.
- **Fiery Brand** (own sidebar entry, Vengeance): a big icon (56 px by default, drag it with the frames unlocked) that answers
  three questions at a glance: can I press it, is there a spare charge, and how long does the brand I pressed still protect me.
  - **Charges**, bottom right: green with a spare one (both charges), yellow on your last, red with none. With no charge
    left the icon also gets a thin red border, drawn over every glow so it shows right after you spend your last charge,
    and the icon turns red, so no charge left is clear at a glance (**At 0 charges**: red icon, grey icon or as it is; the border has its own checkbox). In combat the client hides the count, but not whether a recharge
    runs or whether the spell is on cooldown, so it is worked out from those: no recharge = both in hand, on cooldown
    past the global cooldown = none, otherwise one (as EllesmereUI's Fire Blast bar does). The addon's own count of
    casts and recharges can also say "none", in case the client never shows the cooldown for a charge spell.
  - **Next charge**: a swipe (dark with none left, light with one in hand) and the seconds left, top left. Both come
    from the client's own recharge timer, which it evaluates itself in combat.
  - **The brand you pressed**: while the Fiery Brand buff (207771, your defensive) is on you, the icon shows the brand
    glow (an orange thick border by default, so it is clearly not the gold ready glow; style, colour, size, brightness
    yours) and the buff's time left in the middle, tenths and red
    under 3 s. An engine aura container draws both, as for Untethered Rage, so it works in combat and follows every
    change to the buff: each Burning Alive spread restarts it at 12 s. Optional swipe for the buff's time.
  - **Gold ready glow** (its own panel on the page, on by default): the icon glows while you can press Fiery Brand, the
    same way and with the same gold Blizzard proc as its bar button. So the glow changes when you press it: gold while
    you can, the brand glow while your brand is up. With **Not while its buff is on you** (on by default) it stays dark while a brand of yours
    is up: the glow goes through the same engine gate as the bar glow, which the client closes while the buff is on you,
    so spreads keep it dark too (it may come back in the buff's last second). **Only with both charges** makes it glow
    only with both in hand; otherwise one is enough. With the settings window open, the icon shows three states in turn:
    ready to press (both charges, the ready glow), a brand up (its time and glow, one charge, the next one coming), and
    none left (red 0, red border, red icon, the next one coming).
  - The next charge's time (top left) can be turned off, as can the swipe. Text sizes and "only in combat" are on its
    page too. `/mtr vengeancedebug` prints why the ready glow is on or off, and how
    the count was told (read, no recharge, on cooldown, by the addon's count), how often it went to 0 by each, and the
    buff's engine display; the same lines are saved in `MonroTrackerDB.vengeanceDiag` after each combat.
- **Consume Magic** (own sidebar entry; any Demon Hunter spec with the talent): a big Consume Magic icon (96 px) in the middle
  of the screen while an enemy in your pull has a buff you can remove and Consume Magic is ready. No target is needed: a
  small icon beside its nameplate shows which enemy to use it on. Enemy nameplates must be on.
  - **Show it in**: Kings' Rest, Temple of Sethraliss and Ruby Life Pools by default, where the top Vengeance players use it (60
    runs at +20 to +24, December 2026), or every dungeon.
  - **The game draws it, not the addon.** In dungeon combat an addon cannot read an enemy's buffs. Each enemy nameplate in the
    fight has engine aura containers whose buttons show while the enemy has a buff the game says you can remove
    (`RAID_PLAYER_DISPELLABLE`); one button lies in the middle of the screen, one beside the nameplate. The addon only hides
    them out of combat and while Consume Magic is on cooldown, which it can read, and switches off the containers that have
    no enemy to watch.
  - So the icon **cannot tell buffs apart**: it shows for every buff you can remove, not only the well-known ones. In Ruby Life
    Pools, removing Stormcloud Barrier makes the Primal Thundercloud explode on a random player, so not several at once.
  - **Show it for**: "Buffs I can remove", or "Any removable buff" (enrages too) in case the first shows nothing in game.
  - `/mtr vengeancedebug` prints whether it is watching and which nameplates; a record of each fight is saved in
    `MonroTrackerDB.consumeDiag`. First seen in game on 2026-12-25: the icon was on at the entrance of Kings' Rest with no
    enemy around. Fixed the same day, not yet tested in a fight.
- **Glow styles** (every Vengeance glow): Blizzard proc, pulsing border, thick border, proc + thick border, and
  flashing border (the soft and thick borders blinking hard, four times a second).
- **Felfire Fist** (own sidebar entry): with this talent Infernal Strike places a Sigil of Flame where you land, out of
  combat or within 5 s of entering combat, and **Infernal Strike glows** on your bars while the Felfire Fist buff is on
  you (orange proc by default), built the same way as the Untethered Rage glow. The talent shows as two buffs (combat
  log), both watched: 1265751, up the whole time you are out of combat, and 1265759, the 5 s window once combat starts,
  which an Infernal Strike uses up (the Sigil of Flame appears without being cast). So out of combat the button glows
  the whole time, and in combat for those 5 s.
- **Glow look**: one page for the size, brightness and thick-border width of every Vengeance glow; styles are Blizzard proc, pulsing border, thick border, or proc + thick border.
- A part that keeps failing now prints its error once in chat and stops, instead of flooding the game's "large number of errors" warning; `/mtr vengeancedebug` lists the errors.
- `/mtr vengeancedebug` shows the spec, what each display reads, whether the Voidfall engine display was built, and which of
  the three Voidfall IDs are on you right now (readable out of combat). For each glow it also gives where the stack text
  and the clip sit against the glow area's left edge.
- The same glow lines are saved in `MonroTrackerDB.vengeanceDiag` a second after each combat and at logout / `/reload`,
  so a misbehaving glow can be checked from the saved file.

Untested in game.

#### Brewmaster Monk: Stagger, brews, Shuffle and button highlights
Brewmaster only (the pages are there for every Monk, the displays only in the Brewmaster spec). Six pages in the sidebar. As for
the Demon Hunter, **the rotation itself never glows**; a glow means a special situation. The rotation, the situations and the
default limits come from twelve Mythic+ keys at +23 and +24 by twelve of the best Brewmasters on Warcraft Logs, in all eight
dungeons (read 2026-12-30, the first 6 to 10 minutes of each key; all Master of Harmony with Celestial Infusion).

**The rotation to know by heart.** One attack a second, usually in the circle Keg Smash, Breath of Fire, Blackout Kick, Tiger
Palm. When more than one is ready, the first of this list (counted in those keys: which one they pressed when both were ready):
1. **Tiger Palm if you just used Blackout Kick** (Blackout Combo doubles its damage): before Breath of Fire in 83% of cases,
   before Keg Smash in 88%.
2. **Breath of Fire**: before Keg Smash in 88%. Keg Smash makes it ready again, so it is one Breath per Keg Smash (1,237 of
   1,239 Breaths came after a new Keg Smash).
3. **Blackout Kick**: before Keg Smash in 77%. Between Breath and Blackout Kick there is no rule: 55% to 45%, and from 18% to
   97% by player.
4. **Keg Smash**: before a plain Tiger Palm in 92%. It also starts most pulls (19 of 24).
5. **Tiger Palm** without the bonus, only when none of the others is ready.
6. **Chi Burst** about every 38 s (30 s cooldown) and **Invoke Niuzao** about every 135 s (2 min), in place of an attack:
   nearly always with one or two of the attacks above ready, and 77% of the Chi Bursts with no Blackout Kick bonus waiting. The order
   stays the same during Niuzao. Expel Harm and Spinning Crane Kick only fill gaps, each about once in two minutes.

Brews cost no attack: Purifying Brew about 8 times a minute, Celestial Infusion about every 20 s. (When Keg Smash is ready is
not in the log; it is taken from each player's own shortest gaps.)

| Special situation | What they do | What glows |
| --- | --- | --- |
| **Empty Barrel** is on you (given by Celestial and Fortifying Brew every time, by the other brews about one time in five) | Keg Smash moves up, level with Breath of Fire and Blackout Kick: before them in about half of the cases instead of 12% and 23%. Tiger Palm after Blackout Kick still comes first (85%). 98% of the barrels were used, 82% within three attacks | **Keg Smash** |
| **Stagger is very high** | 86% of Purifying Brews come at Heavy Stagger (60%), but it is that high most of the time at these keys. A glow from 60% / 30% with both charges would be lit for 60% of the fight, from 150% / 100% for 21% | **Purifying Brew** from 150%, or from 100% with both charges |
| **Every Celestial charge in hand** (two with these talents), so the next goes to waste | Both charges in hand for only 14% of the time, about 4 s at once | **Celestial Brew / Infusion**, and its icon turns gold |
| **Black Ox Brew is ready** | It refills the brews, so they press it with them spent: no Celestial charge left in 54 of 78 presses, and a Purifying Brew charge spent in nearly all (estimated: charges are not in the log). The glow does not wait for that | **Black Ox Brew** |
| **Touch of Death can be used on your target** | All twelve use it, when a target can be killed with it | **Touch of Death** |
| **Invoke Niuzao is ready** | About every 135 s, soon after its 2-minute cooldown | **Invoke Niuzao** |
| **Leg Sweep is ready** | (not measured) | **Leg Sweep** |

- **Stagger bar** - your Stagger as a part of your maximum health: green, yellow from 30%, red from 60% (the game's own limits,
  both adjustable), with a line at each, and a pulsing red border while it is very high. In instanced combat the client can hide
  Stagger from addons. The bar still works: hidden values may go into status bars, and the colours and the glow lie inside
  frames that such a bar opens at the limit. The text then shows the amount instead of the percentage, because a hidden number
  cannot be divided before patch 12.2; from there on it shows the percentage by itself.
- **Purifying Brew** - an icon with your charges (green all, yellow last, red none) and the time to the next one, and the "purify
  now" glow on it and on your action bars.
- **Celestial Brew** - an icon for Celestial Brew or Celestial Infusion, whichever is talented: its cooldown, gold in combat
  while every charge is in hand, and the time left with a glow of its own while the buff is on you (drawn by the engine, as for Bone Shield).
- **Shuffle** - works like the Bone Shield tracker: time left, **"REFRESH"** above the icon under 3 seconds, a red pulsing warning
  icon when it is gone in combat, and a voice, **"Refresh Shuffle"** (`Sounds/Shuffle.ogg`), the moment it drops in combat. The
  voice has no "about to run out" call: that would need a clock guessed from your casts.
- **Energy bar** - with a line at 40 (Keg Smash) and an optional glow from the line on.
- **Button highlights** - the glows from the table, each with its own on/off switch, style and colour (Purifying Brew's are on its
  page). The Ability glow page can light any other ability while it is ready.
  - The Empty Barrel glow is drawn by the game itself, inside an engine aura button on your Keg Smash button, because an addon
    cannot see that buff in combat. If the game shows its own proc glow there too, switch one of them off.
  - Touch of Death goes by the client's own "usable" check, since both healths are hidden in combat. The glow stays off until
    that check has said "no" once, and for good if it says "yes" without a target, so it cannot be lit all the time.
  - Black Ox Brew, Invoke Niuzao and Leg Sweep are the plain "it is ready" glows. A "next attack" glow that moved through the
    rotation and one for Chi Burst were too much on the screen, so they were taken out (2026-12-30).
- `/mtr brewdebug` shows what every display and glow reads and why a glow is on or off. The same lines are saved in
  `MonroTrackerDB.brewDiag` 15 seconds into a fight, after it, and at logout or `/reload`.

First seen in game on 2026-12-30: every display was built and Stagger could be read in that fight. The special-situation glows
(same day) are tested only against a simulated client so far.

### 6. Enrage panel
Druid only. A small panel that appears while an enemy carries an enrage you can Soothe and lists those mobs, the one
enraged longest first, so you know which one to cast it on.

- Each row shows the mob's **raid marker** (the Soothe icon when it has none), its **name**, its **health %** and how many
  **seconds** it has been enraged; the mob's health also fills the row behind the text. The header counts the enraged mobs.
- **Say "Soothe"** when a mob enrages, through the same voice as the voice reminders. Several mobs enraging together are one
  callout. **Test** speaks it.
- **Say "Enrage"** (on by default) plays a recorded "Enrage" the moment a Season 2 enrage lands on a mob, for example
  **Mother's Wrath** (spell 1238053) on the Territorial Matriarch and Curious Yearling bears in Den of Nalorakk. The game
  plays it itself (`C_UnitAuras.AddAuraSound`, as EXBoss and BigWigs do for enemy buffs), so it **works in dungeon combat**.
  On entering one of the five dungeons in [docs/midnight-s2-enrages.md](docs/midnight-s2-enrages.md) the addon registers that
  dungeon's enrage spells on every enemy nameplate (the game does not allow this during a fight, so it is done before the
  pull). Needs enemy nameplates on. While it is set up, "Soothe" stays quiet so the two do not overlap. **Test** plays the
  clip. A changed sound file needs a game restart, not just `/reload`.
- **Mark the mob's nameplate** puts a pulsing Soothe icon next to the enraged mob's nameplate, which is how you tell identical
  mobs apart. It is the one part that works in combat inside a dungeon (see below). It never assigns or changes raid markers, and it sits to the **right** of the nameplate by default so it stays
  clear of raid markers (usually drawn above or at the left); **Marker position** moves it to the left, above or below.
  Its size is adjustable, and every enraged mob gets one, also the ones that do not fit in the list.
- **Panel width**, **Mobs listed** (1 to 6) and **location** (drag it). Previewed with sample mobs while the settings are
  open or unlocked.
- Mobs are found through their **enemy nameplates**, so those must be turned on and the mob within nameplate range. The
  panel needs Soothe in your spellbook; the settings page says whether it is found.
- **The marker is drawn by the game, not by the addon.** Every enemy nameplate gets an aura container, the same engine
  mechanism Plater, EllesmereUI and MiniAuras use for enemy buffs. Its filter is evaluated by the game, so it keeps working
  in combat inside a dungeon, where addons are not allowed to read an enemy's buffs. It shows the dispellable buff's own icon
  with an orange pulsing border. **Marker shows** picks the filter: *Enrages I can Soothe* (default, the buffs the game says
  your group can dispel) or *Any dispellable buff* (Magic ones too), the fallback if the first shows nothing.
- **The marker cannot match spell IDs.** Blizzard's aura container only applies a spell-ID list to buffs on a unit you can
  assist, so on an enemy it would let every buff through. A version that tried it (December 2026) was followed by "Your
  AddOns are experiencing a large number of errors" on the first Den of Nalorakk Mythic+ pack, and was removed. The spell IDs stay
  with the "Enrage" voice, which the game matches itself.
- **In dungeon combat the marker is what tells identical mobs apart.** With three Territorial Matriarchs up, "Enrage" says
  *when*, and the icon beside one of the three nameplates says *which*.
- **The list and the voice need the addon to know which mob is enraged.** It tries four ways, from the most direct:
  1. **The buff's dispel type, read as a colour** (the technique the Plater "Purge & Soothe" mod uses): the colour goes through
     a curve that is opaque for Enrage and transparent for everything else. Readable out of combat and in the open world;
     a secret value inside a dungeon in combat.
  2. **The spell looked up by ID** (`GetUnitAuraBySpellID`) for the 11 Season 2 enrage spells. It answers even when the
     buff's details are hidden, but only for spells the client classes as readable.
  3. **A Season 2 enrage spell seen in a `UNIT_AURA` payload**, when the payload is not hidden.
  4. **The marker's size.** A marker that holds an icon is wider than an empty one.
  **In dungeon combat none of them works** (recorded in Den of Nalorakk, normal and Mythic+, December 2026): the game
  refuses every enemy buff read with "Auras cannot be accessed when secret", and even the marker's size comes back hidden.
  So the list and "Soothe" only work out of combat and in the open world, and in dungeons the marker and "Enrage" do the job.
- **Diagnostics.** While `enrageRecord` is on (off by default since the question above was answered), every couple of seconds in combat the addon notes what
  each query returned on each hostile nameplate (hidden or not, the marker's size, each spell's secrecy class) into its saved
  file. The game writes it out on `/reload` or logout. `/mtr enragelog` shows how much is recorded; `clear`, `on` and
  `off` control it. Hidden values are never stored.
- `/mtr enragedebug` prints, per enemy nameplate, how many buffs it has, the colour each buff gives (or "hidden"), the
  buff's spell ID and name where the client lets the addon read them, and the marker container's size, which is the first
  thing to check when a mob is missing. Its first lines also say whether the "Enrage" voice is registered in this dungeon,
  and list the errors the panel caught.
- **Errors are caught, not thrown.** Everything the panel runs from an event, its timer or the marker's buttons goes through
  a guard, so a fault in dungeon combat cannot repeat into the game's "large number of errors" warning. The first one is
  printed in chat once combat ends, and up to five kinds are kept with their counts in the saved file
  (`MonroTrackerDB.enrageErrors`); `/mtr enragelog clear` empties them.
- Every Season 2 Mythic+ mob with an enrage is listed in [docs/midnight-s2-enrages.md](docs/midnight-s2-enrages.md), to use as a
  test list in game.
- It is a display, not a button: targeting and casting are protected actions an addon cannot do for you in combat, so use
  your normal Soothe key or macro (`[@mouseover]` works well) on the marked mob.

### 6a. Dispel callouts
Druid only. Says **"Dispel poison"** (or **"Dispel curse"**) when someone in your group carries one and your dispel (Remove
Corruption, or Nature's Cure for Restoration) is ready, through the same voice as the voice reminders. The **Dispel** page
has a checkbox and a Test button per type, **Also announce debuffs on myself** and **Only in combat**.

- It checks yourself and the party (or the raid), skipping anyone dead, offline or out of range. Only debuffs you can
  remove count; Magic is left out because Guardian cannot dispel it.
- The callout repeats every 6 seconds while the debuff stays and the dispel is ready, and goes quiet while it is on
  cooldown. A cast of yours starts an 8 second timer, because the client hides spell cooldowns in combat. When both
  poison and curse are present, poison is said first.
- **How it sees the debuffs.** Out of combat and in the open world the addon reads each debuff's dispel type. In dungeon
  combat the client hides that, so the addon falls back to invisible engine aura containers (one per member and type,
  filtered to debuffs you can dispel, by dispel type) and reads whether each one is holding an icon, the same width trick
  the enrage marker uses. Not verified in game yet: `/mtr dispeldebug` shows per member whether the type was readable and
  what each container's width says.

### 6b. External defensives
Works on every class. A row of icons, each with the **time left**, for the big defensives other players put on you: Pain
Suppression, Guardian Spirit, Ironbark, Life Cocoon, Time Dilation, Blessing of Protection / Sacrifice / Spellwarding, Roar of
Sacrifice and Lesser Anti-Magic Shell. In combat the client hides other players' buffs from addons, so, like the Bone Shield
tracker, the row is drawn by the game itself: an engine aura container on you with the filter `HELPFUL|EXTERNAL_DEFENSIVE`, which
lets through only buffs the game flags as external defensives. Which ones are shown is a spell-ID list the engine evaluates too,
so your choice keeps working in combat.

- **Show these defensives** - one checkbox per listed defensive (with its class), plus the presets **Select all**,
  **Deselect all** and **Healers only**. The game does not tell an addon who cast a buff, so *Healers only* means the spells
  healers cast (Pain Suppression, Guardian Spirit, Ironbark, Life Cocoon, Time Dilation, Blessing of Protection and Sacrifice);
  a Retribution or Protection Paladin's Blessing counts too. The checkboxes can be adjusted after a preset.
- **Also show defensives not in this list** - on by default: any other buff the game flags as an external defensive is shown
  too (new talents, other sources). *Deselect all* and *Healers only* switch it off, *Select all* switches it on.
- The panel title is the on/off checkbox for the whole row. **Icon size**, **Icons shown at once** (1 to 8), **Time font size**,
  **Show time**, **Swipe** (cooldown swipe on the icons), **Glow on icons** (a pulsing golden border, on by default) and
  **Combat only**. Size, font, time, swipe and glow are baked into the display, so a change shows a moment after you stop
  moving the slider; the choice of spells, the count and Combat only apply at once.
- **Location** - drag it. Unlocking, or having the settings window open, shows three sample icons instead.
- `/mtr extdefdebug` shows whether the engine display was built, its last error, how many spells are switched on and off, and
  what Lua itself can read of the buffs (nothing in combat).
- Untested in game: the filter token and the engine calls are the ones other addons use for the same job, but the first thing to
  check if no icon appears is `/mtr extdefdebug`.

### 6c. Combat potions
Works on every class. A row with one icon for each combat potion in your bags: Potion of Recklessness, Light's Potential, Liquid
Luster and Draught of Rampant Abandon. The icon **glows while you can drink the potion**; while it is on cooldown it is grey with
the time left. A potion you do not carry has no icon, and with none at all the row is not there.

- Both ranks and the Fleeting version of a potion are one icon with one number, because they cast the same spell.
- **Glow while ready**, **Cooldown time left** and **How many you have** - all on by default.
- **Only show in combat** and **Only in dungeons and raids** (delves and other scenarios count too) - both off by default, so the
  row also shows, and glows, in the city.
- **Icon size**, **Time text size** and **Count text size**.
- **Potions to show** - the four combat potions, plus every other potion in your bags (health, mana, invisibility, or one from a
  later season), which you can switch on here.
- **Location** - drag it. While unlocked, or with the settings window open, the icons switch between ready and on cooldown
  every two seconds; if you carry no combat potion, a sample one is shown.
- It is a display only: clicking an icon does not drink the potion.
- The cooldown is read from the item, which the client does not hide in combat, so nothing here is estimated.
- `/mtr potiondebug` lists the potions found in your bags and what the client reports for their cooldowns. The last changes between
  ready and on cooldown are saved in `MonroTrackerDB.potionDiag` at logout and `/reload`.
- The cooldown reading was checked against a combat log (2026-12-29): every potion drunk matched, in combat too.

### 6d. Potion countdown
Works on every class. In the last **5 seconds** of your potion's cooldown, its icon shows in the middle of the screen with the
seconds left as a big number, a cooldown swipe and a moving yellow border. It goes away the moment you can drink the potion. It
works and looks like KiraUI's "Bloodlust ready" icon, and by default it sits right under that one.

- It follows the potions ticked under **Potions to show** on the Combat potions page, and works with the row switched off. With
  several on cooldown it shows the one that is ready first; with none left in your bags it does not show.
- It shows in and out of combat, everywhere.
- **Show it at this many seconds left** (1 to 30), **Icon size** and **Time text size**.
- **Moving border** - on or off, with its color and thickness.
- **Say "Potion ready" when you can drink it** - off by default. Said only when the cooldown ran its length, not when a loading
  screen or the start of a key resets it.
- **Location** - drag it while unlocked; it then counts down over and over.
- Compared with KiraUI's own code in a stand-in client (same moment, numbers, swipe and size). Untested in game.

### 7. Absorb shield
Shows the Power Word: Shield icon with the **total absorb on you** as a full number (e.g. `315081`) while you have any
absorb - Frenzied Regeneration's and any other source's are included in the number. It hides itself when the absorb is gone.

- **Icon size** and **font size**, **location** (drag it).
- **Only while Frenzied Regeneration is active** - off by default. It relies on reading your Frenzied Regeneration buff,
  which the client may hide in Mythic+ and other restricted content; leave it off there.
- The icon and number also work when the client hides the absorb value (Midnight "secret" values, e.g. in Mythic+): they are
  passed straight to the display without the addon reading them.
- `/mtr absorbdebug` prints what the client lets the addon read.

### 8. Voice reminders
Spoken callouts through the game's built-in text-to-speech (the same engine and voice handling as MonroMDTTrack's boss
callouts), so no sound files are needed.

- **Trinket** - pick any **on-use trinket** on your character (equipped or in your bags) from the dropdown. Both options
  below work only while that trinket is equipped.
  - **Say "Trinket ready"** each time its cooldown ends. Lockouts of 30s or less are ignored, so equipping a trinket or
    using your other on-use trinket does not trigger it.
  - **Glow on action bars while ready** - the trinket's button (placed directly or through a macro such as `/use 13`)
    shows the proc glow whenever the trinket can be used. Works on the default Blizzard bars, **ButtonForge**, and
    LibActionButton bars (**Bartender4**, **ElvUI**); not on other bar addons. Previewed while the settings are open.
    `/mtr glowdebug` prints why it is or is not glowing and which buttons hold the trinket.
- **Heart of the Wild ready** - says "Heart of the Wild ready" when Heart of the Wild comes off cooldown (only while talented).
- **Apex proc** - says "Apex" when Wild Guardian (the Guardian apex talent) awakens a guardian spirit, i.e. when you gain
  the Answered Calling buff (1308647). Since patch 12.1 addons cannot see buffs appear, so the addon registers a
  recorded clip (`Sounds/Apex.ogg`, Zira voice) with `C_UnitAuras.AddAuraSound` and the game plays it itself; **Test**
  plays the clip. Registration is not allowed in combat inside instanced PvE, so it happens on login/loading screens
  and is retried when combat ends. `/mtr spy` prints your casts and new buffs, and says whether the sound is registered.
- **Dancing Rune Weapon** (Death Knight) - says "Weapon" when the Dancing Rune Weapon buff (81256) lands on you, whether you
  cast it or another talent triggers it. Same mechanism as Apex: a recorded clip (`Sounds/Weapon.ogg`, Zira voice) registered
  with `C_UnitAuras.AddAuraSound`; **Test** plays it. If a talent proc turns out to use a different buff, `/mtr spy` prints
  the new buffs you gain so its spell ID can be added.
- **Voice** - pick an installed Windows speech voice, or **Automatic**: the voice chosen in MonroMDTTrack if any,
  otherwise the best installed one (Windows 11 "Natural" voices first). **Test** speaks a sample and prints why if it fails.
- Speech rate and volume follow the game's Text to Speech settings. Add more voices under Windows
  **Settings > Time & Language > Speech**, then `/reload`.
- In combat the client can hide a cooldown or report it as ready, so a successful cast also starts the addon's own timer
  (the longest cooldown seen, or the spell's base cooldown). After a cast, a "ready" reading is only trusted once the
  client has shown that cooldown running, and for Heart of the Wild never in combat or in a Mythic+ run, where it follows the timer.

### Turning features on and off
Each feature panel has an enable checkbox as its title (Not in Bear Form text, Moonfire proc indicator, Ability
trackers, Ability glow, Rage panel, Energy bar, Enrage panel, Dispel callouts, External defensives, Combat potions, Potion countdown, Absorb shield, Heart of the Wild ready, Apex proc, Dancing Rune Weapon, Runic power bar, Bone Shield tracker, and the six Brewmaster pages), and the minimap button has **Show minimap button** on the General page. A disabled feature is hidden
completely, including in the unlock/preview mode. Individual trackers can still be toggled on their own, and the trinket's voice and glow have their own checkboxes.

### Positioning
Press **Unlock to move** in the sidebar (or `/mtr unlock`) to show every element regardless of game state and drag
them. While the panel is open, all elements are also previewed so you can see font, color and glow changes live.

### Minimap button
A minimap button (crosshair icon) gives quick access: **left-click** opens the configuration, **right-click** toggles
unlock/lock, **drag** moves it around the minimap. It can be hidden from the General page or with `/mtr minimap`.

## Commands

| Command | Effect |
| --- | --- |
| `/mtr` | open the configuration panel |
| `/mtr unlock` | toggle unlock/lock for dragging |
| `/mtr minimap` | show or hide the minimap button |
| `/mtr reset` | reset this character's settings and positions to defaults |
| `/mtr glowdebug` | show why the trinket and the Glow page's abilities are or are not glowing |
| `/mtr spy` | print your casts and new buffs (run again to stop) |
| `/mtr cddebug` | show what the trinket / Heart of the Wild voice reminders see right now |
| `/mtr trackerdebug` | show what the client reports for each ability tracker and what the addon makes of it |
| `/mtr enragedebug` | show what the client lets the enrage panel read on each enemy nameplate |
| `/mtr dispeldebug` | show what the dispel callout can read on each group member and whether its containers are built |
| `/mtr bonedebug` | show whether the Bone Shield display was built and what Lua can read of the buff |
| `/mtr extdefdebug` | show whether the external defensives display was built and which spells are switched on |
| `/mtr potiondebug` | show the potions found in your bags and what the client reports for their cooldowns |
| `/mtr rpdebug` | show what the client reports for the runic power bar and its glow |
| `/mtr vengeancedebug` | show what the Fury, Soul Fragments, Voidfall, Untethered Rage, Fiery Brand and Felfire Fist displays read and which Voidfall IDs are on you |
| `/mtr brewdebug` | show what the Brewmaster displays and button highlights read, and why each glow is on or off |
| `/mtr energydebug` | show what the client reports for the energy bar and where its split line is |
| `/mtr enragelog [clear\|on\|off]` | the enrage panel's combat diagnostics, saved on `/reload` |