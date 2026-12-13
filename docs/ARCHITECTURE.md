# Architecture

## Layout

```
src/shared   ReplicatedStorage.Shared: data, simulation and helpers used by both sides
  Data/      EngineDefinitions (17 engines), PartSlots (24), PartCatalog (179 parts),
             Progression (economy, rewards, achievements, paint, bay looks), WorkshopLayout
  Engine/    EngineSimulation, Turbo, Combustion, Ecu, TuneAdvisor, Dyno, Damage,
             BuildModel, Compatibility, EngineGeometry, Units
  Net/       Net (remote definitions), StateCodec (packed engine snapshots)
  Audio/     AudioBanks (generated manifest of sound regions), AudioAssetIds
  Util/      Signal, Trove, Validate, MathUtil, Rng, Format
src/server   ServerScriptService.Server
  Core/      pure logic: Profile (schema/sanitising), Economy, BuildOps, Context,
             Store (session-locked persistence), LocalDataStore, RateLimiter
  Services/  PlayerDataService, RequestRouter, BuildService, EngineService,
             WorkshopService, LeaderboardService
  World/     WorkshopBuilder (hall, 8 bays, dyno cell from primitives)
src/client   StarterPlayerScripts.Client
  Core/      App (composition root), ClientState (mirror), Remote, TelemetryFeed
  Controllers/ StationController, InputController, CameraController, EffectsController
  EngineView/  ModelBuilder, Parts, EngineView, Pose, Plan, InstallTimeline, AssemblyAnimator
  Audio/     AudioController, EngineAudio, EngineAudioMix, AudioGraph
  UI/        Interface, Hud, Kit, Theme, Fmt, Graph, MapEditor, Panel, Panels/*
tests        Lune test runner, fixtures and suites (run against the built place)
tools/audio  offline synthesiser and uploader
```

## Authority

The server owns every number that matters: money, prices, ownership, the
installed parts, the tune, health and wear, dyno results and leaderboards.
The client mirrors what the server sends and asks for changes through one
RemoteFunction. Nothing the client sends is trusted:

- `RequestRouter` checks every call. The action must be on its whitelist, the
  payload must be a plain table of at most 16 keys, and each player is
  rate-limited with a token bucket. Handlers validate each field
  (`Validate` rejects NaN, infinity, wrong types and out-of-range values) and
  return `{ ok, reason?, data? }`. Handler errors are caught and logged; the
  client only sees a generic message.
- Prices come from `PartCatalog` and `Progression` on the server. Purchases,
  installs and repairs charge through `Economy.charge`.
- Installs are timed jobs on the server (`BuildService`). Each job is checked
  against the projected parts list (current plus queued jobs) when it is
  queued, and again when it completes.
- Throttle input (`EngineInput`, unreliable) is clamped and rate-limited. It
  times out after 0.6 s without packets, which releases the throttle.
- Dyno results come from the server's own simulation. Leaderboards are
  written only from those results.
- Private builds leave the server only as a covered engine: no parts,
  paint, tune or telemetry go to other players.

## Simulation

`EngineSimulation` is a mean-value engine model integrated at a fixed
sub-step. Each step covers the throttle, the air path (filter, compressor,
intercooler, throttle orifice, manifold filling), fuelling and cuts,
combustion (timing vs. MBT and the knock limit), losses, crank dynamics,
exhaust and turbo (`Turbo`), the thermal model, and damage. `BuildModel`
turns an engine and its installed parts into one physical spec. `Ecu`
resolves the tune into what the simulation uses. `Dyno` drives the same
simulation through its phases.

- The **server** runs the authoritative instance per player
  (`EngineService`). It streams packed snapshots at about 12 Hz
  (`StateCodec`) and discrete events (start, stall, pops, blow-off,
  wastegate, limiter, failure).
- The **client** runs a predicted instance for its own engine
  (`TelemetryFeed`), so revs and sound answer the pedal without network
  delay. Each snapshot pulls it back toward the server state. Other engines
  are smoothed and extrapolated from snapshots.

Damage (`Damage`) is deterministic. It depends only on the simulated
conditions (cylinder pressure, knock, EGT, coolant and oil temperature, oil
pressure, overspeed, boost) and the part strengths, so every failure has an
explainable cause and can be repaired.

## Request protocol

`Request(action, payload)` returns `{ ok: boolean, reason: string?, data: any? }`.

| Area | Actions |
| --- | --- |
| Profile | `GetProfile` |
| Shop | `BuyEngine{engineId}`, `BuyPart{partId, engineId?}` |
| Assembly | `Install{slot, partId, autoBuy?}`, `Remove{slot}`, `AssembleStock`, `Teardown`, `CancelJobs` |
| Builds | `NewBuild{engineId, name?}`, `SelectBuild{buildId}`, `RenameBuild{buildId, name}`, `DuplicateBuild{buildId}`, `DeleteBuild{buildId}`, `SetPrivate{buildId, private}` |
| Looks | `Paint{zone, color, finish}`, `SetWorkshop{key = floor or walls or lighting, value}` |
| Engine | `StartEngine`, `StopEngine`, `Repair`, `Rebuild`, `RunDyno`, `AbortDyno`, `GetDetails` |
| Tuning | `TunePatch{patch}`, `SelectTune{slot}`, `RenameTune{slot, name}`, `CopyTune{from, to}` |
| Rewards | `ClaimDaily`, `ClaimChallenge{id}` |
| Settings | `SetSettings{fastInstall?, units?, showHints?, reducedMotion?, volumes?}` |
| Boards | `GetLeaderboards` |

Tune patches are one of:

- `{kind = "reset"}`
- `{kind = "set", key, value}`
- `{kind = "cells", map = "ignition" or "afr", cells = {{row, col, value}}}`
- `{kind = "row", map = "boost" or "dieselFuel", values}`

Each patch is validated against the ECU tier's capabilities and the
engine's limits (`Ecu.applyPatch`).

Server-to-client streams (`Net`) are:

- **Reliable:** `Profile` (a full snapshot, then section patches), `Notify`
  (toasts), `Station` (public bay views), `EngineEvents`, `Dyno` (phases,
  live samples, results) and `Leaderboards`.
- **Unreliable:** `EngineState` (packed snapshots).

## Data

- A profile (`Profile.new`, sanitised on every load by `Profile.sanitize`)
  holds:
  - money, owned engines and parts;
  - builds and their order, and the active build;
  - statistics, the daily streak, today's challenges and achievements;
  - each engine's best result and the recent dyno history;
  - settings (units, volumes, fast install, hints, reduced motion);
  - the bay look (`workshop = {floor, walls, lighting, owned}`).
- A build holds:
  - the engine id and installed parts;
  - three tune slots with their names, the active slot and the slot of the
    last run;
  - component health and wear, paint, the privacy flag;
  - its best result and the last six result summaries, including the
    power curves.
- Persistence (`Store`) uses `UpdateAsync` with a session lock. A lock is
  considered abandoned after 30 minutes. Saves retry and back off, and a
  server that lost its lock may not save. Profiles autosave every 120 s and
  on leave. In Studio, the stores are suffixed with `_STUDIO`.

## Client

`App` creates the state mirror, the request channel and the controllers,
routes the server streams, and owns the shared modes (inspect a bay, engine
control, exploded, cutaway, slow motion). `Main.client` adds the
`Interface` and steps everything once per render frame.

- `StationController` keeps one `EngineView` (code-built model, poses,
  ghosts, paint, exploded and cutaway views), one `AssemblyAnimator` (timed
  install animation from the server's jobs) and one `TelemetryFeed` per
  occupied bay.
- `AudioController` builds the audio graph (listener → compressor → master
  → limiter → output). It also builds one `EngineAudio` rig per station.
- `EffectsController` handles flames, smoke, steam and camera shake.
  `InputController` reads throttle and launch from keyboard, gamepad or the
  touch pedal.
- `Interface`:
  - builds the navigation and the panel host;
  - gives each panel a `Ctx` (request, open, close, units, sound);
  - refreshes the open panel when a state section it watches changes. A
    refresh never happens during a drag, and the scroll position is kept;
  - feeds the HUD.

  Panels rebuild their content from state on each refresh. Their pure parts
  (`Parts.describe`, `Checklist.rows`, `Tune.applicable`, `Airflow.diagram`,
  `Hud.indicators` and others) are unit-tested.
