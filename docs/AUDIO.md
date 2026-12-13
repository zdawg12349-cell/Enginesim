# Audio

## Where the sound comes from

All sound in this game is original. `tools/audio/synth.py` generates it
offline from simple physical models. No recordings, sample libraries or
third-party sounds are used, so the output carries no third-party rights.
The engine sounds are built from each engine's own data:

- firing angles, banks, cylinder count, RPM range and voicing, exported from
  the game by `tests/tools/audio_params.luau` into `tools/audio/engines.json`;
- exhaust blowdown pulses per cylinder, with header-length and bank
  differences (unequal-length boxer headers, V banks, rotary ports), pipe
  resonance, collector formants and flow noise;
- separate intake, mechanical, cranking and rev-limiter loops, plus diesel
  clatter.

The effects pack contains:

- turbo whine, hiss and surge;
- blow-off valves (recirculating, vented, hybrid and race) and wastegate;
- exhaust pops, crackles and two-step bangs, knock, the cam switch, a
  starter relay and failure sounds;
- workshop tools (lift, place, ratchet, torque wrench, loosen, seat,
  remove);
- interface sounds.

Every loop is a whole number of engine cycles, so it loops without a
click. Loops are rendered at a reference RPM, and the game pitch-shifts
them with `PlaybackSpeed`.

## Packs

Roblox limits audio uploads per month: 10 without ID verification, 100 with
it. Each file may be up to 7 minutes long. Everything is therefore packed
into three files:

| Pack | File | Contents |
| --- | --- | --- |
| `engines_gasoline` | `assets/audio/engines_gasoline.ogg` | 11 engines × their loops |
| `engines_diesel` | `assets/audio/engines_diesel.ogg` | 6 engines × their loops |
| `effects` | `assets/audio/effects.ogg` | turbo, exhaust, tool and UI sounds |

The game plays regions of these files with `PlaybackRegion` and
`LoopRegion`. The generated manifest `src/shared/Audio/AudioBanks.luau`
lists every region: its pack, its start and end, its loop points and its
reference RPM.

## Regenerating

You need Python 3 with numpy and scipy, and ffmpeg built with libvorbis
(see `tools/audio/requirements.txt`).

Export the engine data:

```bash
lune run tests/tools/audio_params.luau > tools/audio/engines.json
```

Write `assets/audio/*.ogg` and the manifest:

```bash
python3 tools/audio/synth.py
```

To render a single engine for listening:

```bash
python3 tools/audio/synth.py --only i4_na_20 --wav
```

If you change the engine data or the synthesiser, upload the packs again,
because the regions move.

## Uploading

The packs must belong to the same user or group as the experience that
plays them. Upload them with your own Open Cloud API key. The key needs the
`asset:read` and `asset:write` permissions. The script never stores the key
and only uses the Python standard library.

Check the files without contacting Roblox:

```bash
python3 tools/audio/upload_audio.py --user-id <your user id> --dry-run
```

Set the key, then upload as a user, or as a group for a group-owned
experience:

```bash
export ROBLOX_OPEN_CLOUD_KEY=<your key>
```

```bash
python3 tools/audio/upload_audio.py --user-id <your user id>
```

```bash
python3 tools/audio/upload_audio.py --group-id <group id>
```

The script:

- posts each pack to `https://apis.roblox.com/assets/v1/assets`;
- waits for the operation to finish;
- writes the asset ids into `src/shared/Audio/AudioAssetIds.luau`.

Only packs whose id is still empty are uploaded; `--force` uploads them
again. Commit the updated ids file. Until the ids are filled in, the game
stays silent: it warns once in the output, and Studio and the Settings panel
explain why. No asset id is ever guessed.

## Runtime mix

Each occupied bay gets an `EngineAudio` rig with emitters at the engine's
real positions: exhaust tip, intake, block, turbo, wastegate and blow-off
valve. There are 21 layers per engine:

| Layers | Role |
| --- | --- |
| `on_low/mid/high`, `off_low/mid/high` | on-load and off-load exhaust at three RPM points, crossfaded with equal power by RPM and by load |
| `hc_low/mid/high` | high-cam variants for engines with a two-stage cam switch |
| `idle`, `limiter`, `crank` | idle, the limiter cut rhythm, the starter |
| `intake`, `mech` | induction roar with throttle; valvetrain, chain and injector noise |
| `fan`, `boil` | cooling fan and coolant boiling from the thermal model |
| `turbo1`, `turbo2`, `hiss`, `surge`, `wastegate` | whine pitched from each turbo's shaft speed, compressor hiss, surge flutter, wastegate flow |

The installed parts shape the exhaust bus:

- The muffler sets the level and a low-pass "Muffler" filter. From quietest
  to loudest: touring, stock, performance, straight-through, delete. Delete
  is at least 10 dB over stock, and having no muffler at all sounds like
  delete. The filter opens up with load.
- A "PipeTone" EQ boosts the low end for wider piping and cuts the mids for
  chambered or Helmholtz mufflers.
- Pops are louder with less muffling.
- Equal-length headers give the boxer its own, smoother sound set.

Discrete server events play one-shots from small pools: start, stall, pops,
two-step bangs, blow-off (by valve type) and wastegate.

The output graph is listener → compressor (threshold −16 dB, ratio 3) →
master → limiter (max −1 dB) → device, so a full workshop cannot clip.

There are six volume sliders, saved per player: master, engine, exhaust,
turbo, mechanical and interface. Each slider maps v to a gain of v².

## Verification

The `audio` test suite builds the whole graph around a real station with
temporary fake asset ids. It checks:

- the regions;
- the muffler ordering and levels;
- the crossfades and pitch;
- the turbo layers for every layout;
- the event mapping;
- that hostile telemetry stays finite;
- the sliders.

It cannot play sound. Listening in Studio is in the manual checklist in
`docs/TESTING.md`.
