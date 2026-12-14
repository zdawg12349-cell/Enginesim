# Architecture

Engine Workshop is a TypeScript program bundled into one self-contained HTML
page. There is no server: the game rules, the simulation, the 3D view and
the sound all run in the page, and the save lives in the browser's
`localStorage`.

## Layout

```
src/
  main.ts           entry point: styles, then ui/boot start()
  index.html        page template (the build inlines CSS, JS and notices)
  data/             engines (17), slots (24), parts (179), progression rules;
                    tables in data/generated/*.json
  sim/              the engine model and everything that reads it
    engineSimulation  combustion, airflow, thermal and mechanical state per step
    turbo             compressor/turbine maps, spool, surge, wastegate, blow-off
    combustion        fuels, knock, burn
    ecu               tune format, tiers and limits, maps, limiter, launch, anti-lag
    tuneAdvisor       knock / lean / rich findings and tune diffs
    dyno              warm-up, stabilise, sweep and cool-down, result summary
    damage            component health, wear, failures and their causes
    buildModel        installed parts -> derived spec (what the engine is)
    compatibility     slot requirements, prerequisites and fitment checks
  game/             the single-player game around the simulation
    game              Game: profile, requests, jobs, engine sessions, dyno,
                      saving; emits change / jobs / dyno / sim / note events
    profile           save schema, defaults and sanitising of loaded data
    economy           money, rewards, challenges, achievements, offline earnings
    buildOps          builds, install and remove planning, repairs
    share             build share codes (checksummed, validated on load)
  view/             three.js workshop
    stage             renderer, lights, camera, picking, view modes, framing
    engineView        the engine on its stand: parts, paint, glow, running motion
    modelBuilder, builders/, engineGeometry, parts, plan, pose
                      procedural part geometry for every engine and part
    assemblyAnimator, installTimeline   timed install and removal animations
    effects           sparks, flames, smoke and heat from simulation events
    garage, workshopLayout, materials, camera, math3d
  audio/            synthesised sound (see AUDIO.md)
  ui/               the interface
    boot              starts the game, stage, audio, input and the frame loop
    interface         navigation, the panel sheet, shortcuts, layout insets
    hud               top bar, gauges, warning lights, mode buttons, pedal, toasts
    state             UiState: what panels read, and "dirty" keys for refreshes
    panels/           the 13 sections (builds, engines, checklist, parts, jobs,
                      engine, tune, dyno, airflow, paint, boards, progress, settings)
    dom, graph, mapEditor, input, fmt, theme, panel, styles.css
  util/             units, formatting, maths, seeded RNG, validation
scripts/
  build.mjs         bundles into index.html and writes EngineWorkshop.zip
  zip.mjs           small deterministic zip writer used by the build
  e2e.mjs           browser test of the built page (Playwright + Chromium)
tests/              vitest suites and golden data (see TESTING.md)
```

## How a frame runs

`ui/boot.ts` runs one `requestAnimationFrame` loop:

1. `ThrottleInput.step` eases the pedal toward the strongest input: keyboard,
   number-key hold, gamepad trigger, or the on-screen pedal.
2. `Game.setInput` hands throttle and launch to the engine being looked at.
3. `Game.tick` advances game time by the real elapsed time, so install jobs
   finish while the tab is in the background. The engine simulation steps at
   most 0.1 s per frame.
4. `UiState.step` polls the engine's condition.
5. `Stage.step` renders the 3D view.
6. `AudioController.step` updates the mix.
7. `Interface.step` updates the HUD and the open panel.

Steps 4 to 7 animate at most 0.1 s per frame.

## Requests and rules

Every player action goes through `game.request(action, payload)`. Examples
are `BuyPart`, `Install`, `RunDyno` and `TunePatch`. The game:

- checks the payload's shape;
- runs the same validating rules the original server ran: prices, fitment,
  prerequisites, the engine being stopped, cooldowns and limits;
- returns `{ ok, reason?, data? }`.

The interface never changes the profile directly. A refused request becomes
a toast with the reason. Pressing a disabled control shows why it is
disabled.

Prices and performance always come from the data tables and the
simulation, never from the request. Leaderboards take only valid dyno runs.
A run is valid when it:

- was not aborted;
- returned finite numbers;
- covered at least 80 % of the sweep;
- used an engine that is allowed to start.

Everything runs in the player's own browser, so the saved data can be edited
there. The checks keep the game consistent; they are not anti-cheat.

## Events and refreshes

`Game.on(kind, fn)` delivers these events:

| Event | What it carries |
| --- | --- |
| `change` | which profile sections changed |
| `jobs` | the install queue |
| `dyno` | start, progress and result of a run |
| `sim` | engine events: pops, bangs, blow-off, failures |
| `note` | toast messages |
| `focus` | the player switched between their own stand and the visitor stand |
| `saved` | the profile was written |

`UiState` turns these events into dirty keys. The open panel is rebuilt only
when a key it watches changes, and then:

- at most every 0.15 s;
- never during a drag;
- never while the player is typing in one of the panel's text boxes.

## Saving

`Game.save()` writes the profile as JSON to
`localStorage["engineWorkshop:<profile>:save"]` and keeps the previous good
copy as a backup. It runs:

- about 1.5 s after a change;
- every 30 s in any case;
- when the page is hidden or closed.

A save that cannot be read falls back to the backup. Every loaded save is
sanitised field by field.

`?profile=name` selects another save slot. Settings can export the save to a
file and import it again.

## Share codes and the visitor stand

A share code is `EW1.` + base64url(JSON) + `.` + checksum. It carries one
build: engine, parts, tune and paint. Loading a code validates every field
and puts the build on a visitor stand with its own engine session. The
player can:

- switch between the two stands;
- run the visitor's engine and put it on the dyno (visitor runs pay nothing
  and are not saved);
- copy its tune onto an own build with the same engine.

## The 3D view

`Stage` owns the three.js renderer, the workshop and `EngineView`. Every part
is built procedurally from the engine geometry and the part data; there are
no model files. `AssemblyAnimator` plays the timed installs from the job
queue.

The interface reports the screen area its menus cover through
`Stage.setInsets`. The camera then uses a view offset to keep the engine
centred in the uncovered area (`projectionFor`), framed as if that area were
the whole window.

## Packaging

`scripts/build.mjs` works in three steps:

1. It bundles `src/audio/synthWorker.ts` on its own and inlines it as a
   string. The worker starts from a Blob URL, which also works from
   `file://`.
2. It bundles `src/main.ts` with esbuild, then inlines the JS, the CSS and
   the three.js licence notice into `src/index.html`. The result is
   `index.html` at the repository root.
3. It zips that page with `PLAY.txt`, renamed `README.txt`, into
   `EngineWorkshop.zip`.
