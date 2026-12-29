# The LoopGrid book

LoopGrid is a program for playing music with pieces that repeat (loops). This book explains all of it, slowly. You don't need to read it in order: every help bubble takes you to its section.

The index is on the left. Use ↑ and ↓ to move between sections, F to search for a word and esc to go back to where you were.

## Getting started {#empezar}

LoopGrid is a grid of 8 columns by 8 rows. Each column is a **track** (the drums, the bass, the vocals…). Each cell is a **clip**: a piece of audio that repeats. Only one clip plays at a time in each track.

You choose which clips play together. LoopGrid takes care of the hard part: keeping them all at the same tempo, in the same key and coming in right on the bar.

### Your first song in one minute {#primeros-pasos}

1. Press the session name, at the top left, and open a song from the list.
2. Wait until the clips have color. Now they are ready.
3. Click a drum clip. It comes in on the next bar and turns green.
4. Click one in the bass, then another in a different column. They add up.
5. Click another drum clip: it replaces the one that was playing.
6. Press the space bar to stop everything.

That is enough to play a whole song. The rest is ways to do it better or faster.

### Words this book uses {#palabras}

| Word | What it is |
|---|---|
| Clip or loop | A piece of audio that repeats without an audible seam |
| Track | A column. Usually one instrument |
| Scene | A row. Its clips can all be launched at once |
| Session | The whole grid, saved: clips, volumes, effects, tempo and key |
| Bar | Four beats. Almost everything comes in at the start of a bar |
| Tempo or BPM | How fast the music goes, in beats per minute |
| Deck | A loaded song. There can be up to four at once |
| Landscape | A snapshot of what was playing: which clip was on in each track |
| Clone | A copy of a clip, played again by the computer |

## The window {#ventana}

At the top is the bar: the session, the pages, the transport, the tempo, the key and the general buttons. In the middle, the page you have chosen. At the bottom, in CLIPS, the mixer and the decks.

### The pages {#paginas}

| Page | Key | What it is for |
|---|---|---|
| CLIPS | ⌘1 | The grid and the mixer. This is where you play |
| PADS | ⌘2 | Playing drums with your fingers, recording patterns and learning |
| SCRATCH | ⌘3 | Moving a clip like a record |
| LANDSCAPES | ⌘4 | Ready-made combinations for each song, the ones you have played and new ones |
| WHAT'S NEW | ⌘5 | What each version brings, with boxes to tick off what you have tried |
| CONNECTIONS | ⌘6 | A map of what is connected |
| MANUAL | ⌘7 | This book |
| LIBRARY | ⌘8 | Your processed songs: their sheet, which ones sound alike and which clips go together |

You can also move from one to the next with ← and →. Changing pages does not stop the music.

### Help bubbles {#ayuda}

Rest the mouse on anything, whether it is a button or just a label or a number. After 3 seconds a bubble tells you what it is.

At the bottom of the bubble there is a link: **Read more in the manual**. Move the mouse to it and click. This book opens at the right section. Press esc to go back to where you were.

- The bubble goes away when you move the mouse off, click, turn the wheel or press any key.
- **Help: yes / no**, at the top right (⇧º), turns them off and on.
- You can change the waiting time in Settings, from 1 to 30 seconds.

### Settings {#ajustes}

The gear at the top right (⌥< or ⌘,).

| Setting | What it changes |
|---|---|
| Help bubbles | On or off |
| Show when the mouse rests | The waiting time, from 1 to 30 seconds. Default: 3 |
| Text size | From 80% to 200%. Also ⌘+ and ⌘−; ⌘0 goes back to 100% |
| Painted keys | Whether each control shows its key |
| Clips from soft to intense | Whether this song's columns sort themselves |

Everything is remembered when you quit. The clip order is saved with each session; the rest applies to all of them.

### The keyboard {#teclado}

You can do almost everything without a mouse. Each control has its key painted on it. With º (or the “Shortcuts” button) you hide or show them all at once.

The letter block mirrors the grid: each column of keys is a track.

```
1 2 3 4 5 6 7 8 | 9     scenes 1 to 4 and, on the right, the whole scene
Q W E R T Y U I | O     with ⇧, scenes 5 to 8
A S D F G H J K | L
Z X C V B N M , | .
```

| Keys | What they do |
|---|---|
| ⏎ and Space | Start and stop everything |
| + and − | One BPM more or less |
| ' and ¡ | Lower or raise the key |
| ç | Major or minor |
| 0 | AUTO |
| P | What next? |
| ↓ and a clip's key | That clip's menu |
| ⌥ and the block | By rows: stop the track, mute, solo and effects |
| ⌃ and the Q and A rows | Turn each track's volume up and down |

While a panel is open, the keyboard belongs to it: its keys are painted inside and esc closes it. While you type in a field, the keys belong to the field.

### Sessions {#sesiones}

A session is the saved grid. The button with its name, at the top left, opens its panel: start a new one, open, save, save under another name and the list of saved ones.

- They are saved in `Music/LoopGrid/Sesiones`. Anything that appears in that folder shows up in the list right away.
- A session does not contain the audio: it points to the files. If you move a file, its cell can no longer load.
- If there are unsaved changes, the title says “edited” and LoopGrid asks before switching sessions.
- With two songs loaded, ⌘S saves the one you see: with deck B in front, B’s session. If you quit or load something else into B, LoopGrid warns you about its unsaved changes. Decks C and D are not saved.
- Also, whatever you have open is remembered by itself: when you open LoopGrid again, it comes back as it was.

If the name has “(v2)”, “(v3)”…, they are versions of the same song. The highest one is the newest.

## The grid {#clips}

Each cell shows the clip's name, its waveform and, below, its length, tempo and key.

| How it looks | What it means |
|---|---|
| Track color | Ready to play |
| Green | Playing |
| Orange border | Waiting for its bar |
| Pale color | Still loading |
| Red | Could not be loaded |
| Gray | Empty cell |
| ≈ | Sounds a lot like another one in its column |
| REAL or CLONE | Which version plays: the one from the song or a copy |

A clip's bubble shows, in small print, what LoopGrid has measured in it and what it has done to make it fit.

### Where each clip is {#avance}

Each clip has a **progress bar** at the bottom. The little lines divide the clip into bars, or into beats if it is only one bar long. That way you can see how long it is even when it is stopped.

| State | The bar | The text |
|---|---|---|
| Stopped | Empty, just the little lines | The usual: tempo, key and bars |
| Playing | Fills up and starts over on every pass | “5/16 · 12 left · pass 2” |
| Waiting for its bar | Fills with orange until it comes in | “enters in 3” |
| Playing, but about to be replaced | Stays the same | “5/16 · leaves in 3” |

- **5/16**: it is playing beat 5 of its 16.
- **12 left**: beats until the end of the pass, counting the current one. Four beats are one bar.
- **Pass 2**: how many times it has started since you launched it.

If the column is narrow, the end of the text is cut off. The bar's bubble gives you the length in bars and in seconds.

### Filtering the clips {#filtro}

The **Filters** row, above the grid, keeps only the clips you want at hand. You can choose before you press play or while the music is running.

| Filter | What it keeps | Key |
|---|---|---|
| **Bars** | Loops of that length: 1, 2, 4… It shows the ones the song has | ⌃0 |
| **Intensity** | The soft, medium or loud clips in each column | ⌃' |
| **Part** | What comes from that part of the song: verse, chorus… | ⌃¡ |
| **Clear** | All of them again | ⌃⌫ |

Filters **add up**: 2 bars + Soft keeps the clips that meet both conditions. On the right it says how many are left.

- The other clips look **dimmed** but don't move: each one keeps its key. Clicking a dimmed one still launches it.
- **Scenes** launch the clip in that row for each column. If it does not pass the filter, they launch the nearest one that does. If the column has none, it stays silent.
- **AUTO** chooses only among the ones left, starting with the next phrase.
- **The part buttons** respect the bars and the intensity.
- LANDSCAPES, “What next?” and column sequences ignore the filters.

Intensity is compared **within each column**, in three thirds: that way every track has something soft and something loud. In Part, library clips are dimmed because they don't come from the song.

Filters are not saved with the song.

### Loading audio {#cargar}

Click an empty cell and choose a file, or drag one from the Finder. If you drag several, they are placed downward.

LoopGrid listens to it and decides:

- If it lasts more than 1.6 seconds, it is a **loop**: LoopGrid measures its tempo and key and fits it to the session's. If the file name includes the BPM or the key and it makes sense, it trusts the name.
- If it is shorter, it is a **one-shot**: it plays once, tuned to the root note.
- If it is percussion, its pitch is never changed.

If it gets it wrong, fix it in the clip's menu, under “Type”.

### Launching and stopping {#lanzar}

- **Click a clip**: it comes in on the next bar and replaces whatever is playing in its track.
- **⏎ or ▶**: starts the beat. Launching a clip when everything is stopped starts it too.
- **■ below a track**: stops only that one.
- **Space or the ■ at the top**: stops everything, both decks included.

A clip launched late doesn't spoil anything: it waits for the next bar. You choose that moment in Quantize.

### Scenes {#escenas}

A scene is a row. The ▶ with a number, on the right, launches the whole row at once. Empty cells in that row stop their track.

With the columns sorted from soft to intense, the scenes at the top are the calmest and the ones at the bottom are the fullest.

### Clip order {#orden}

In each column, clips go **from less to more intensity**: the softest at the top, the loudest and fullest at the bottom. So moving down the column builds the music up.

Intensity combines two things:

- **How loud it sounds.** It is measured the way radio does it (in LUFS), which imitates the ear: very low bass counts less than vocals and snares.
- **How busy it is.** How many notes or hits it has per beat. Twice as many notes adds about 2 decibels.

It used to count only the hits. That is why quiet cymbals, which have lots of them, ended up at the very bottom.

- In songs prepared by LoopGrid, the order is automatic.
- Turn it on and off in Settings (“Clips in each column, from soft to intense”) or in the session panel (S).
- To sort just once: right-click a track's name, or press D in the session panel for all of them.
- What is playing is not cut off: it changes cell and carries on.
- A clone goes where its original is, whichever one is playing.

The number is in each clip's bubble: “Intensity: level … LUFS and … notes per beat”. A level of −14 is louder than one of −20.

### A clip's menu {#menu-clip}

Right-click the clip, or press ↓ and its key. The keyboard panel has:

| Option | What it does |
|---|---|
| Load sample | Changes the cell's audio |
| Scratch | Opens it on the SCRATCH page |
| Blend | Moves little by little from what is playing in the column to this one |
| Sequences | Several clips from the column, one after another |
| Real or clone | Which one plays and which ones there are, with each file's name |
| Pitch in the scale | Moves it up or down by degrees, always in tune |
| Type | Loop, one-shot or let LoopGrid decide |
| Adjust key | Whether it is transposed to match the session |
| Arm | Gets it ready to slice onto the pads |
| SELECT | Adds it to the group you control together |
| Empty | Removes it from the cell. The file is not deleted |

When **blending**, if the two clips are not very alike, LoopGrid goes through a third one from the column that works as a bridge.

### Near duplicates {#parecidos}

The **≈** sign appears when a clip sounds a lot like another one higher up. The bubble says which one and how much. In its menu, “Swap for a different one” looks for another clip of the same instrument, in the song or in your library.

### Parts of the song {#partes}

Above the grid are the parts of the song (intro, verse, chorus…) if the session has them measured. When you press one, a clip from that part comes in on every track. Press it again and another combination from the same part comes in.

### Sequences {#secuencias}

A sequence launches several clips from a column by itself, one after another, and starts over. For example, 1-1-3-4: the first one twice, then the third and the fourth.

- The “+” above the column (⌃1 to ⌃8) opens the panel. Type the scene numbers and press ⏎.
- Choose how many bars each one plays.
- “Save” leaves it above the column, so you can play it with one click.
- LoopGrid also suggests some: the ones that move best from one clip to the next.

### SELECT: several clips at once {#selec}

Mark clips with ⌘-click, or with ⇥ and their keys. You can have one per track. With the marked clips you can:

- launch and stop them on the same bar;
- make a variation while you hold “Vary”: repeat a little piece, go backward, slow down, reorder;
- give them the same effect with the same knob.

### ARM and SLICE {#trocear}

**ARM** (Ñ) means the next clip you touch does not play: it is made ready, with a pair of scissors on it. **SLICE** cuts it at its hits and puts one slice on each pad. PADS opens and you can play the clip in a different order.

### Sample the microphone {#samplear}

⌃P opens Sample. It records a voice, an instrument or a noise and puts it in a cell as one more loop.

1. Choose how many bars: 1, 2, 4 or 8. With “Free” it records until you stop it.
2. Press ⏎. If the music is playing, it waits for the next bar and stops by itself.
3. The recording goes to the first column with room, or to the one you choose with Q. If W is on, it starts playing on the next bar.

Use headphones: with speakers, the microphone also picks up the music. The recordings stay on this Mac, in `Music/LoopGrid/Microphone`.

For something longer, E processes the last recording like a song: it separates the instruments and makes a session with its loops. It takes two or three minutes.

## Real and clones {#clones}

A drum or bass clip can have two kinds of sound:

- **Real**: the sound taken from the song.
- **Clone**: a copy. The computer measures the real clip and **plays it again from scratch**, with calculated sounds. It does not use a single piece of the original audio.

### The three clones {#clones-tipos}

| The clip says | Full name | What it is |
|---|---|---|
| REAL | Real | The one from the song, not cloned |
| NEAR CLONE | Near clone | The same hits or notes, in the same place |
| SIM. CLONE | Similar clone | The important things stay; the small ones change |
| FREE CLONE | Free clone | A different rhythm or different notes, with the same feel |

### Cloning a clip {#clones-hacer}

Open the clip's menu (right-click, or ↓ and its key) and choose **Clone this clip** (⇧I in the menu). It takes 10 to 30 seconds and the music does not stop. Then the clip has its tag and its three clones; the real one keeps playing until you change it.

- **Which clips**: drums and bass, loops of 1 to 16 whole bars. In the others, the menu says why not.
- **How it learns the sound**: from all the drum (or bass) loops of the same song. A clip that is not from a song learns only from itself, so its clones are less faithful.
- **Where they are kept**: in `Music/LoopGrid/Clones`, one folder per clip. Nothing is overwritten. Save the session to keep them in the cell.
- **What it needs**: Python with numpy on the Mac. If it is missing, the menu tells you.

### Knowing which one is playing {#clones-cual}

- **On the clip**: the colored tag, at the top right. If there is no tag, that clip has no clones and the real one plays.
- **In the clip's bubble**: “Real or clone”, with the name of the original.
- **In the clip's menu** (↓ and its key): the list of all four, a dot on the one that is playing, each file's name and how close it is to the original.

A clone's file has its type in the name, in Spanish: “Batería 1 casi igual” (near), “Batería 1 parecida” (similar), “Batería 1 libre” (free). The real one starts with the name of the song.

### Switching between them {#clones-cambiar}

- **One clip**: click its tag to go to the next one. In its menu you can pick a specific one; I goes to the next.
- **All of them**: the “Real or clone” selector, above the grid. ⇧0 goes to the next one.

If the clip is playing, the change comes in at the same point, without losing the beat. Your choice is saved with the session.

### What you can adjust when cloning {#clones-ajustes}

To clone a whole song at once there is a separate program (`imitate_loops.py`). These are its options:

| Option | What it decides | Default |
|---|---|---|
| `--baterias` | Which drum loops are cloned | 1, 2, 3 and 5 |
| `--bajos` | Which bass loops are cloned | 1, 2, 3 and 5 |
| `--semilla` | A number. A different one gives other variations | 1 |
| `--versiones` | The session the clones are added to | None |
| `--de` | Use clones already made, without playing them again | No |

The rest is fixed inside the program:

- **Near**: nothing changes. Only the sound is new.
- **Similar, drums**: the strong hits stay. Of the weak ones, one in three moves a little or goes silent.
- **Similar, bass**: notes on the beat and long notes stay. Of the others, more than half change to a nearby note in the scale.
- **Free, drums**: each beat comes from a different bar of the song.
- **Free, bass**: random rhythm and notes, with the song's habits and scale.

There are only drum and bass clones. Vocals, guitars and keys are not cloned.

### What the percentages mean {#clones-parecido}

In the clip's menu, each clone has two numbers, measured when it was made:

- **Rhythm** (or **notes**, for the bass): how many hits or notes match the real one. In the near clone it is close to 90%; in the free one it is low on purpose.
- **Sound**: how similar the timbre is.

## Tempo, key and bar {#tempo}

The number next to “BPM” is the tempo of everything. Type another one and press ⏎, or use + and −. Clips stretch or shrink without changing pitch. With two songs, both go at the same tempo.

The further the tempo is from the original, the more you notice the stretching. A 10% change usually goes unnoticed.

### Key and scale {#tono}

The key is the note where the music comes to rest. Clips are transposed as little as possible to fit it. Percussion is left alone.

- Press the key to choose the note, and “major” or “minor” next to it. Major usually sounds happier; minor, darker.
- The **scale** (natural, Dorian, Phrygian, flamenco…) sets which notes a clip moves through when you raise or lower it by degrees in its menu.
- A clip can be left untransposed: turn off “Adjust key automatically” in its menu.

### Quantize {#cuantizar}

It sets which moment the things you launch wait for before coming in.

| Value | When it comes in |
|---|---|
| none | Right away |
| 1/4 | On the next beat of the bar |
| 1/2 | On the next half of the bar |
| 1 bar | At the start of the next bar. This is the usual setting |
| 2 bars | On the next group of two |

## The mixer {#mezclador}

Below each track:

- **■** stops it at the end of the bar.
- **The moving bar** is how loud it is right now.
- **The slider** is the volume. Double-click: 0 dB, the normal level.
- **M** (mute) silences it. It keeps running underneath and, when you unmute it, it comes back in time.
- **S** (solo) lets only that one play, or all the ones that have it on.
- **FX** opens its effects.
- **The headphones** send the column only to your headphones. See [Headphones](#auriculares).

On the right, the **Master** is the volume of everything together. If its meter turns amber, turn it down.

### Effects {#efectos}

Each track has three slots. In each one you choose an effect and move a single knob: at zero it does nothing.

| Effect | What it sounds like |
|---|---|
| Filter | Duller, as if from another room |
| HP filter | No bass. Good for preparing a build |
| Delay | Echoes in time with the beat |
| Reverb | Like being inside a hall |
| Distortion | Dirtier and stronger |
| Chorus, phaser, flanger | Wider or with a sweep |
| Tremolo, autopan, gate | The volume or the side moves with the beat |
| Bitcrusher, ring mod | Broken digital or metallic |
| Compressor | More even and fuller |
| Width | More open to the sides |

The round button turns an effect off without losing the knob's position.

### Headphones {#auriculares}

For hearing something on your own while everyone else hears the rest. Open it with **⌃Ñ** or with the headphones button at the top.

There are two outputs: **Speakers**, what everyone hears, and **Headphones**, what only you hear. By default both are the Mac's output and everything plays together. To separate them:

1. Connect the headphones.
2. In **Speakers**, choose the MacBook's. Do it even if the sound was already coming from there: when you connect Bluetooth headphones, the Mac usually switches its output to them.
3. In **Headphones**, choose yours.

LoopGrid remembers it for next time. Then you can send to the headphones:

- **A column**: the headphones button next to M, S and FX, or its number in the panel. It stops coming out of the speakers.
- **A clip**: move the mouse over it and press its headphones (or ↓, the clip and **H**). It plays only for you, on the beat and without effects, and whatever is playing in its column carries on. One at a time. It also works with everything stopped.

With several songs loaded, the headphones also let you hear the one the crossfader is keeping silent.

**Getting them to arrive together.** Bluetooth arrives late. LoopGrid delays the speakers by the time the Mac says the headphones take. If it still doesn't line up, put on one earphone, leave the other ear free and move the **adjust by ear** control until they match. The trade-off is that what you play takes longer to be heard: for the PADS, or with TOGETHER, it is better to turn it off.

If the headphones disconnect, whatever you were sending them goes silent. It does not jump to the speakers.

## AUTO: let it play by itself {#auto}

With AUTO (0), LoopGrid plays the session. It goes in phrases of 8 bars and follows a curve: intro, build, peak, rest, and around again. Depending on the intensity of each phrase, it decides how many tracks play and with which clips.

- **− and +**: less or more intensity in the next phrases.
- **Hold still**: the next phrase repeats what is playing.
- **Change now**: it does not wait for the end of the phrase.
- **Drop**: everything comes in at once. **Break**: only the base stays.
- **Slower** (⌃.): phrases of 16 or 32 bars.
- **Try** (⌃9): looks for new moves among the clips with the most stars.

If you launch or stop something yourself, that track is yours until the end of the phrase. AUTO carries on with the others.

### Stars {#estrellas}

Give what is playing 1 to 5 stars. AUTO remembers it, by clip and by pair of clips, and chooses what you like more often.

### What next? {#y-ahora}

The light bulb (P) suggests two or three ideas for what to do next: bring in a silent track, swap one clip for another, take something out so the music can breathe. Each card says why. One click does it, on the bar.

### Voice commands {#voz}

Press ⇧P and speak. It is recognized on this Mac: nothing is sent or saved. It listens in Spanish if your Mac is in Spanish and in English if not; both work.

| For | Say |
|---|---|
| Tempo | “faster”, “a bit slower”, “at 110” |
| Tracks | “turn up the drums”, “mute the vocals”, “bring back the vocals”, “only the guitar” |
| Clips | “play bass 3”, “scene 2”, “chorus” |
| Key | “raise the key”, “in A minor” |
| AUTO | “turn on auto”, “more intensity”, “drop”, “five stars” |
| Everything | “play”, “stop everything” |

## PADS {#pads}

Sixteen pads for playing drums with the mouse or the keyboard (Z to V for the bottom row, 1 to 4 for the top one). They play on top of whatever the grid is playing.

- **Kit** (5): the set of sounds. It can also be a sliced clip.
- **DRUMS / NOTES** (6): one sound per pad, or a single sound across the notes of the scale. There are no wrong notes in the scale.
- **LOOP** (⇧G): while you hold a pad, its whole sound repeats, from start to end, until you let go. It turns on by itself when you slice a clip and off when you go back to a drum kit. A short tap plays it once.
- **REPEAT** (G): while you hold a pad, the hit repeats by itself on the beat, at the speed shown next to it. It cuts the sound if it is longer. LOOP and REPEAT don't work at the same time.

### Recording a pattern {#pads-grabar}

1. Press **REC** (T). It records in a loop, on top of what is already there.
2. Play. You can undo each pass with J.
3. **Quantize** (U) moves the hits into place. **Swing** makes them sway.
4. Below, you see the pattern as cells. One click adds or removes a hit.

The length is 1, 2 or 4 bars, and ×2 doubles it. It is saved with the session.

### Lessons {#lecciones}

B opens the list: pulse, kick and snare, rock, house, boom bap, dembow, trap… The pads you need to play light up in amber just before. Each hit is scored: on time, early or late. “Listen” plays it for you and “Rain” shows the notes falling.

## SCRATCH {#scratch}

A clip that is already playing, moved like a record. Choose the track (1 to 8) and drag the waveform: one way goes forward and the other way goes back. The sound moves as fast as the mouse.

- **CUT** (F, hold): silences it while you press.
- **H, J and K** (hold): the record stopped, backward and forward.
- **Q, W, E, R**: how much of the clip you see. With less, the movement is finer.
- When you let go, the clip returns to its place in the bar.

## LANDSCAPES {#paisajes}

A landscape is a combination of clips: which one plays in each track. Click one and it plays.

Each thumbnail is a small version of the grid: the columns are the tracks and the rows are the scenes. The clips that play are in green; the others are dimmed, in their place. In the big one in “Next up” you can read the names.

**Each song comes with a few ready-made ones** the first time you open it:

- One for each part of the song (Intro, Verse, Chorus…) and almost always a **soft** one too: the same clips without the drums.
- A few more by character: Calm, Groove, Melodic, With vocals.
- The steps between them, with their score: the parts in the order of the song, and the others linked to the part that suits them best.

Their name is below the drawing. If a song's parts have not been measured, you only get the ones by character. If you already had fewer than four, the ready-made ones are added after them; with four or more, nothing is touched. In a new session, which you fill yourself, nothing is prepared.

LoopGrid adds yours by itself: when a combination lasts 4 bars, when you follow a suggestion and when you give stars. The ones you delete don't come back.

- **Next up**: the current one in the center and the best ones to follow, with their score.
- **Linear**: all of them, in the order they were saved.
- **Net**: all of them on a map, joined by the steps that sound best.

### The score from 0 to 100 {#nota}

It says how well one landscape moves to another. It takes into account the key, the energy (neither flat nor abrupt) and how many tracks change: one or two is smooth, many is a cut.

### The Net {#red}

Each frame is a landscape. Its color goes from blue (the first) to red (the last). The lines are the steps: thicker means a better score; solid, you have already done it; dashed, it is only possible.

Drag to move around, I and O zoom in and out, and esc shows them all again.

### Morphing {#morphing}

With “Morphing” on (M), going to a landscape is not a cut: what is playing blends into what is new. A knob appears below, from A (where you leave from) to B (where you are going). It moves by itself, on the beat. If you move it, your hand is in charge; when you let go it carries on to B.

### Journey {#travesia}

A journey goes from one landscape to another that is far away, passing through others in between that fit. ⇧T opens its panel:

- **From** and **to**.
- **Bars**: how long each step plays.
- **Intensity**: on the left it goes straight there; on the right it builds energy before arriving.
- **How it moves**: all at once, with volume, with a filter, track by track or blending.

The step with the ‡ sign is the hardest one on the route.

### Generate {#generar}

A opens “Generate”: it combines your clips into new landscapes of the type you ask for (calm, groove, melodic, with vocals, full). Only the ones that reach the minimum score appear. “Find routes” looks for paths through several landscapes that go up, go down or make an arc.

### Arrange {#arreglo}

Arrange (⇧A) puts landscapes one after another until you have a whole song. Each track is a lane and time runs from left to right, as in a classic sequencer.

You put the first one and LoopGrid proposes the next, dimmed at the end of the timeline. **⇥ accepts it**, and it proposes another. Below there are other ways to go on, each with its score and the reason:

- **Build**: more energy. **Breakdown**: less. **Same energy**: something changes, but not the intensity. **Go back**: something that already played.
- O looks for others. C adds four in a row.
- W adds what is playing now. You can also click one of your landscapes, at the bottom.

| Keys | What they do |
|---|---|
| J and K | Choose a block. What you add goes after it |
| H | How many bars it lasts |
| ⇧J and ⇧K | Move it |
| D, ⌫ and U | Duplicate, delete and undo |
| G | Play from the chosen block. If you launch something by hand, the grid obeys you too |
| S | Save the whole song as audio, without playing it |

The arrangement is saved by itself with the name of the session.

## The library {#libreria}

LIBRARY (⌘8) has the songs you have processed. V changes the view. The small ▶ listens to a clip alone, without touching the grid.

- **Songs**: the sheet of each song. When it was processed, with what, at which tempo and key and, for each clip, the seconds of the original it was cut from. If it came from the internet with its license noted, that is there too.
- **Map**: the songs whose clips sound alike are close together. Click a song and then one of its clips: below it you see the clips of other songs that sound most like it. “Put in grid” brings one to the open session. Only the last version of each song counts.
- **Combine**: clips of two songs that go together, with a score and the reason. “Open as a grid” saves the best eight as a new session, one per scene. “On deck B” does the same without stopping what is playing.

The score of a combination, from 0 to 100, looks at whether they share notes, how far they have to be stretched and transposed, whether there is only one bass and whether the attacks coincide. It avoids clashes; it does not know whether you will like it.

It brings itself up to date about half a minute after a new song comes in.

## Several songs at once {#platos}

LoopGrid has four decks. **A** leads: the others follow its tempo and its bar.

- **A and B** (⇧← and ⇧→): two songs that you mix.
- **C and D** (⇧' and ⇧¡): in the background, to add rhythm, or in the net with the others.
- The deck lit in orange is the one you see and control on every page. The others keep playing.
- **Decks and mashups** (⇧↓) loads a song into a deck and saves or opens a mix.

### Crossfader, curve and key {#crossfader}

The crossfader shares out the sound: A on the left, B on the right, both in the center. ⌥← and ⌥→ move it and ⌥↓ centers it.

- **Smooth curve**: the total volume does not change as you cross. **Cut curve**: both at full until almost the edge, as in scratching.
- **Key** (⇧↑): B goes to A's key, A to B's, or a point in between.

### The automatic crossfader {#crossfader-solo}

Press ⇧⏎ and it moves by itself, on the beat. Five ways:

| Way | What it does |
|---|---|
| Sway | Goes slowly from one to the other and back |
| Turns | One in full and, in the last bar, the other |
| Random | To any point, fast or slow |
| Cuts | Jumps all at once, in rhythm |
| Listen | Looks at what is playing in each one and decides |

“Every” sets how many bars go by between changes. Next to it, it explains what it is doing and why. If you move it yourself, it does what you say until the next change.

### Decks C and D: background and in the net {#red-canciones}

A **background** song has its own volume and starts with just its drums.

- **▶ rhythm** launches its next drum loop.
- **Comes in by itself**: it fades up when what you hear has no drums and leaves when it does.

If you put it **in the net**, the crossfader becomes a triangle (or a square). Drag the dot: on a letter only that song plays, on a line the two it joins, and inside, several.

## Sharing and exporting your music {#compartir}

⌥P shares what has just played, even if you were not recording: the last 15, 30 or 60 seconds.

- **Video**, square or vertical, with the title if you like.
- **Audio** only.
- **Web link**: uploads it to your server and copies the address. It lasts 30 days and you can take it down sooner. Anyone with the link can listen to it.

### To Ableton Live {#ableton}

⌘E creates an Ableton Live project with the whole grid: the 8 tracks, the clips in their cells, the volumes and the tempo. It includes the original audio files and you can change everything in Live. ⌥⏎ does the same with only what is playing now.

## Other devices {#aparatos}

The sound can come from the Mac while you play it from somewhere else.

### iPad and iPhone {#ipad}

The iPad and iPhone apps find the Mac by themselves, over Wi-Fi or by cable. They can work in two ways:

- **Remote**: the Mac plays and the iPad controls it.
- **Standalone**: the iPad plays, even if the Mac is off.

From the iPad, in Remote, you can also ask the Mac for clones of a clip and send columns or clips to the Mac’s headphones: SELECT, tap the clip, and CLONE or LISTEN.

### Mac + iPad {#mac-ipad}

⇧Ñ opens the panel. It has two things:

- **What the Launch Control controls**: automatic, this Mac or the iPad; and which deck.
- **TOGETHER**: the same song on both, on the same bar. One of them plays, the one you choose, and you can play it from both. The audio files have to be on both.

It is best if the Mac and the iPad have the same version.

### Launch Control XL 3 {#launch-control}

The faders are the volumes. The top row of buttons is solo and the bottom one is mute. The knobs move the effects and light up in their track's color. With Shift, the button rows control AUTO and the stars.

### An old tablet as a controller {#tableta}

⇧< turns on a web page on the Mac. On the tablet, open the address it shows and type the code. Any tablet or phone with a browser works, even an iPad 2. There is nothing to install and the sound comes from the Mac.

It goes over Wi-Fi without encryption: use it only on a network you trust and turn it off when you finish.

### CONNECTIONS {#conexiones}

⌘6 shows a map: on the left what is in control, in the middle this Mac and on the right where the sound comes out. For each device it shows the version, whether it uses cable, Wi-Fi or Bluetooth, the protocol and how long it takes.

**Latency** is the delay, in milliseconds. Below 10 you don't notice it; above 30, when you play the pads, you do. Numbers with ≈ are calculated, not measured.

### Claude {#claude}

With the app open, Claude can control LoopGrid from Claude Code: see what is playing, launch clips, change the tempo or turn on AUTO. Just ask in everyday words.

## Preparing songs {#canciones}

A song becomes a grid in three steps, with a separate program (`song_grid.py`):

1. **Separate** the instruments: drums, bass, vocals, guitar, keys and the rest.
2. **Cut** each one into loops of 1, 2 or 4 bars that close on themselves.
3. **Choose** eight per column that are truly different.

If the song doesn't have eight different ones, variations are made and the name says so: slow, cymbals only, no bass, reversed, loose, with cuts…

In the Terminal, `LoopGrid open-music "trip hop"` looks for music that may be cut and reused in ccMixter and the Internet Archive. With `--get 3 --process yes` it downloads the third one and makes its session. The author, the page and the license stay in its sheet, so that you can credit them.

### WHAT'S NEW {#novedades}

⌘5: what each version brings, with a box to tick off what you have already tried. F shows only what is left. The version number and when it was made are always at the top right.

## If something goes wrong {#problemas}

| What happens | What to check |
|---|---|
| There is no sound | Is any clip green? Is the Master turned down, or is solo on in another track? |
| A clip is red | Its file is no longer where it was. Load it again |
| The sound breaks up | Look at the CPU, at the top right. Above 70% it is at risk: remove effects or decks |
| A clip runs at double or half speed | Put the BPM in the file name and load it again |
| The iPad can't find the Mac | Are they on the same Wi-Fi? Try the cable |
| The bubbles don't appear | Check whether it says “Help: no”, at the top right (⇧º) |
