# Testing

## Automated

Run the full check with `scripts/check.sh`. It runs StyLua, Selene, the
luau-lsp type check with the official Roblox definitions, a Rojo build and
then every suite. To run some suites only, name them:

```bash
scripts/check.sh ui audio
```

The suites run the real ModuleScripts from the built place
(`build/test.rbxl`) in Lune, with the Roblox datatypes and instance tree.

| Suite | Tests | Covers |
| --- | --- | --- |
| `sim_core` | 14 | every engine starts, idles and completes a dyno pull; distinct curves; determinism; hostile inputs; limiter abuse; warm-up |
| `parts_effects` | 8 | parts change behaviour: mufflers, NA versus single, twin and compound turbos, spool lag, intercooler, E85 with flex-fuel injectors, cams |
| `compatibility` | 9 | slots, catalog and compatibility rules; every rejection explained |
| `damage` | 7 | deterministic, explainable, repairable damage |
| `ecu` | 13 | tune patch validation and tier gating, sanitising, timing, boost, overboost, rev limit, idle and launch control in the simulation, the advisor and tune diffs |
| `geometry` | 7 | layouts, firing-order phasing, piston, rod and valve kinematics, rotary motion, stroker cranks |
| `engine_models` | 16 | every part option in every slot of every engine builds; mechanism poses, clearances, turbo hardware, anchors, fasteners, paint zones |
| `engine_view` | 20 | partial rebuilds, posing, telemetry animation, exploded view, private covers, paint, ghosts, the install and removal animation with bolts in torque order |
| `codec_progression` | 8 | snapshot codec round trips; progression rules |
| `server_core` | 37 | profile sanitising, purchases, rewards, builds, installs, tuning, repairs, paint, bay looks, persistence locking, rate limiting |
| `client_core` | 14 | state mirror, requests, telemetry prediction, stations, input, camera, effects |
| `audio` | 17 | banks and packs, no guessed ids, mix profiles, muffler levels, crossfades, turbo layers, events, the full graph around a station |
| `ui` | 27 | panel helpers, every panel built and its buttons pressed through a recording app, no dead buttons, no handler leaks, HUD, touch controls, compact layout |

Lune has no renderer, no physics, no audio output and no GUI input events.
The UI tests therefore press buttons through the handlers recorded by
`Kit.on`, and they cannot check layout, text fitting or touch feel.

## Manual checklist in Roblox Studio

Use an unpublished place, or a published test place with
*Enable Studio Access to API Services*. Studio always uses the `_STUDIO`
data stores.

**Start and workshop**
- [ ] The workshop hall, 8 bays and the dyno cell appear. You spawn at your
      bay, and its name board shows your name.
- [ ] The bay customisation (Paint → Bay) changes the floor, back wall and
      light, and other players see it.

**Building**
- [ ] Engines: buy an engine; a locked or unaffordable engine explains why.
- [ ] Builds: create, rename, duplicate, make private, delete (asks to
      confirm).
- [ ] Checklist → Assemble stock. Parts animate in one by one with ratchet
      sounds, and the queue panel counts down. Fast install shortens it.
- [ ] Parts: Preview shows a ghost and highlight on the engine. An
      incompatible part shows its reason. Install queues a timed job.
- [ ] G orbits your engine; drag and wheel work. X, C and Z toggle the
      exploded view, cutaway and slow motion.

**Running and tuning**
- [ ] Start: the starter cranks and the engine idles. With F (control), W
      revs it and the limiter bounces at the rev limit.
- [ ] Gauges show RPM, the redline zone, throttle, boost (turbo only),
      temperatures and mixture, plus warning lights.
- [ ] Tune with a Standalone ECU: change timing and see the advice update.
      Edit map cells (select all, +/−); the selection survives each change.
- [ ] Two-step (Space with launch enabled) gives bangs and flames.
      Overrun gives pops.
- [ ] Dyno: warm-up, stabilise, sweep and cool-down; live curves; the result
      card shows the payout; the history compare works.
- [ ] Abuse (lean mixture, too much timing or boost) produces warnings and
      then damage with a named cause. Repair and rebuild are charged.

**Sound** (after uploading the packs, see `docs/AUDIO.md`)
- [ ] Each engine sounds different. Pitch follows RPM smoothly, with no
      clicks at loop points.
- [ ] Muffler order from quiet to loud: touring, stock, performance,
      straight-through, delete. No muffler is as loud as delete.
- [ ] Turbo whine follows boost. The blow-off sound matches the valve type,
      and the wastegate chatters. Without a BOV, the compressor surges.
- [ ] The six volume sliders work and are remembered after rejoining. A
      full server of running engines does not clip.
- [ ] Sound is positional: walking away from a bay fades it.

**Multiplayer** (Studio: *Test → Clients and Servers*, 2 players)
- [ ] Each player sees the other's engine, installs and dyno runs live
      (Boards → Visit).
- [ ] A private build shows a covered engine to the other player, with no
      sound or telemetry.
- [ ] After a dyno run, the leaderboards update in the right categories
      (Overall, NA, Stock Block, Diesel).

**Progress and persistence**
- [ ] Daily reward, challenges, achievements and milestones pay once.
- [ ] Leave and rejoin: money, builds, tunes, paint, bay look and settings
      are kept. Offline earnings appear after at least 5 minutes away.

**Mobile** (Studio device emulator: a phone in landscape)
- [ ] The navigation moves to a bottom bar and panels open as a bottom
      sheet. Everything is reachable and readable.
- [ ] In engine control, the throttle pedal revs the engine (slide up),
      Launch holds the two-step, and both release when control ends.
