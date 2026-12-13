# Engine Workshop (Enginesim)

A Roblox engine-building simulator written in strict Luau and managed with
Rojo. Players pick one of 17 engines, assemble it part by part on an engine
stand, configure intake, fuel, ignition, turbo and exhaust, tune the ECU,
start and rev it, measure it on the dyno, and compete on leaderboards while
other players in the workshop watch and listen.

The game is inspired by *Advanced Engine Simulator* by puels. Nothing from
that game is copied: every model is built from code-generated geometry,
every sound is synthesised offline by `tools/audio/synth.py`, and all engine
names are invented.

## Features

- **17 engines**: ten gasoline (2.0 NA, 2.0 high-rev, 2.0 turbo and 2.4 inline
  fours, a turbo boxer four, two- and three-rotor Wankels, an NA straight six,
  a twin-turbo V6, an NA V10), six diesels (2.0 four, 2.5 five, 3.0 six, a
  3.0 six HO with compound two-stage turbos, a V6 and a V8) and the special
  SHOGUN V12. Each has its own geometry, firing order, RPM range, torque
  curve, thermal behaviour, failure thresholds, model and sound.
- **24 part slots, 179 parts** with real trade-offs. Every rejected install
  is explained: a missing prerequisite, the wrong fuel or engine type, head
  and camshaft clearance, turbo layout and manifold, parts that must come off
  first, or money.
- **Assembly** on an engine stand in your own bay. An orbit camera, a ghost
  preview with highlights, and timed animated installs with bolts and
  ratchet sounds (a fast-install setting is available). A 24-step checklist,
  exploded and cutaway views, slow motion, and running internals.
- **One authoritative simulation** (`shared/Engine/EngineSimulation`) on the
  server. It drives the dyno, damage, sound, animation and the other players'
  view. Clients run a predicted copy for instant throttle response.
  hp = lb-ft × RPM / 5252.
- **Turbo layouts**: NA, single, twin and compound. Each has its own spool,
  surge, wastegate and blow-off behaviour, and an airflow diagram.
- **ECU tuning** in three tune slots. Settings cover boost, timing, mixture,
  rev and launch limits, two-step, anti-lag, fuel cut, overboost and
  throttle response. The RPM × load ignition and mixture maps and the boost
  and diesel fuel maps are edited cell by cell. You also get warnings and
  suggestions, a comparison with the last run, and reset. Four ECU tiers
  unlock more.
- **Deterministic damage**: component health, wear, explained causes, repair
  and rebuild.
- **Dyno**: warm-up, stabilise, sweep and cool-down, with live power and
  torque curves, peaks, saved results and comparison.
- **Audio**: 21 layers per engine (on-load, off-load and high-cam loops at
  three RPM points, idle, limiter, intake, mechanical, cranking, fan, boil,
  two turbo whines, hiss, surge, wastegate). Layers react to RPM, throttle,
  load, exhaust parts, muffler, turbo and temperature. The pops, crackles,
  two-step bangs, blow-off and wastegate shots come from the simulation.
  Sound is spatial, the mix is compressed and limited, and there are six
  volume sliders.
- **Progression**: money, engine unlocks, daily rewards with streaks, three
  daily challenges, achievements, playtime rewards, offline earnings capped
  at 8 hours, dyno payouts and power milestones.
- **Customisation**: engine paint (5 zones, 16 colours, 5 finishes) and your
  bay's floor, back wall and lighting.
- **Builds and multiplayer**: up to 8 saved builds per player. You can visit
  any bay to watch the engine run and be installed live; private builds show
  a covered engine.
- **Leaderboards**: Overall, Naturally Aspirated, Stock Block and Diesel,
  filled only from server-validated dyno runs.
- **Interface**: 13 panels plus a HUD. Desktop uses a navigation rail and a
  side panel; phones use a bottom bar, a bottom sheet, and a touch throttle
  pedal and launch button. A disabled button says why when pressed.

## Getting started

Install the pinned toolchain with [Rokit](https://github.com/rojo-rbx/rokit)
(see `rokit.toml`):

```bash
rokit install
```

Build a place file and open it in Roblox Studio:

```bash
rojo build -o build/EngineWorkshop.rbxl
```

To live-sync while editing, run the following and connect with the Rojo
Studio plugin:

```bash
rojo serve
```

### Sound

The game is silent until the three audio packs have been uploaded to Roblox
under the account or group that owns the experience. The Settings panel says
so when they are missing. See [docs/AUDIO.md](docs/AUDIO.md). In short:

```bash
python3 tools/audio/upload_audio.py --user-id <your user id>
```

### Data stores

Player data is session-locked in `PlayerData_v1`. When running in Studio,
the game uses separate `PlayerData_v1_STUDIO` and `Leaderboard_*_STUDIO`
stores, so testing never touches real player data. Without Studio API access
it falls back to an in-memory store, and progress is not kept.

## Controls

| Input | Action |
| --- | --- |
| G | Inspect your engine (orbit camera) / walk again |
| F | Engine control on or off (throttle goes to your engine) |
| W / ↑ | Full throttle (hold Shift for half) |
| 1–9 / 0 | Hold 10–90 % throttle / let go |
| Space | Launch control (two-step) |
| X / C / Z | Exploded view, cutaway, slow motion (while inspecting) |
| Drag / wheel | Orbit and zoom while inspecting |
| Gamepad | R2 throttle, X launch, right stick orbit |
| Touch | HUD buttons for every mode, a throttle pedal and a launch button |

## Development

Run everything (format, lint, type check, build, tests):

```bash
scripts/check.sh
```

To run one test suite:

```bash
scripts/check.sh ui
```

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): how the code is organised,
  the request protocol, data shapes and the security model.
- [docs/AUDIO.md](docs/AUDIO.md): sound synthesis, the runtime mix and
  uploading.
- [docs/TESTING.md](docs/TESTING.md): what the automated suites cover and
  the manual checklist for Roblox Studio.

## Status

- The automated suites (197 tests) run the real ModuleScripts from the built
  place in [Lune](https://lune-org.github.io/docs). They cover the
  simulation, server logic, persistence, client state, engine models,
  audio graph and interface.
- Lune has no renderer, no physics and no GUI input events. Rendering,
  layout, camera feel, the Roblox audio engine and touch input therefore
  still need a pass in Roblox Studio and on devices. See the manual
  checklist in [docs/TESTING.md](docs/TESTING.md).
- Nothing has been published to a live experience.
