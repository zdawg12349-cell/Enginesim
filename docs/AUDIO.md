# Audio

## Where the sound comes from

Every sound is synthesised in the browser by `src/audio/synth.ts` from simple
physical models. Nothing is recorded or downloaded, and no sample libraries
or third-party sounds are used, so the output carries no third-party rights.

Each engine's sound is built from its own data (`src/audio/voices.ts`):

- firing angles and banks, taken from the engine geometry, plus the RPM range
  and voicing;
- exhaust blowdown pulses for each cylinder, with level and timing variation
  for header lengths, unequal-length boxer headers, V banks and rotary ports;
- pipe resonance, collector formants and flow noise in step with the pulses;
- separate intake, mechanical, cranking and rev-limiter loops, plus diesel
  clatter.

The shared effects are:

- turbo whine, inlet hiss, surge and the wastegate vent;
- blow-off valve shots, one for each valve type;
- exhaust pops and two-step bangs;
- knock, the cam-switch clunk, relay and solenoid clicks, shutdown and
  failure;
- the cooling fan and boiling;
- tool and install sounds: ratchets, torque wrench, lift, place, seat and
  remove;
- interface sounds.

Every loop is exactly periodic: whole engine cycles, periodic noise and
steady-state filtering. That is why loops repeat seamlessly. Loops are
rendered at a reference RPM; playback speed shifts them to the engine's RPM.

## Rendering on demand

`SoundBank` (`src/audio/bank.ts`) renders sounds in groups: one engine's
loops, or the shared effects. It renders only what the engine on the stand
needs, in this order:

1. the starter and idle;
2. the shared effects;
3. the rest of the engine's loops.

The rendering runs in a Web Worker. The worker's code is bundled separately
and inlined into the page as a string by `scripts/build.mjs`, then started
from a Blob URL, which also works from `file://`. Where workers are
unavailable, the bank renders one region at a time between frames on the
page itself. Settings shows which of the two is in use.

Browsers allow sound only after the player interacts with the page. The audio
context therefore starts on the first click, tap or key press. Until then,
Settings shows "Sound starts on your first click, tap or key press."

## The mix

`src/audio/mix.ts` is a pure function from the engine state to the mix, and
it is unit tested. There are twenty-one loop layers per engine, grouped by
where the sound comes from:

| Emitter | Layers |
| --- | --- |
| exhaust | idle; on-load, overrun and high-cam loops at low, mid and high RPM; limiter |
| intake | induction roar and throttle hiss |
| block | mechanical (valvetrain, chain or gear whine, injectors), cranking, fan, boil |
| turbo | blade whine for each of two units, inlet hiss, surge |
| wastegate | vent |

- Neighbouring RPM loops cross-fade with equal power.
- Engine load moves the mix between the full-load and overrun loops.
- The muffler is a real low-pass filter and level on the exhaust bus. Fitting
  a different muffler, or none, changes what you hear.
- Turbo layers follow turbo speed and boost; surge follows the simulation's
  surge value.

`src/audio/engineAudio.ts` applies the mix to Web Audio nodes every frame.
Each emitter has its own bus and a 3D panner placed on the engine model: the
exhaust tip, intake, block, turbo, wastegate vent and blow-off valve. The
listener follows the camera.

Layers that stay silent for a moment are stopped. When they are needed again
they restart at a random loop phase, so a quiet engine costs almost nothing
and loops never lock in phase.

One-shot sounds come from simulation events: pops and crackles on overrun,
two-step bangs, blow-off, wastegate chatter, and failures.

## Signal chain

```
engine emitters (panners) ─┐
tool (install) sounds ─────┴─> glue compressor ─┐
interface sounds -> UI gain ──────────────────────┴─> master gain -> limiter -> speakers
```

Settings has six volume sliders: master, engine, exhaust, turbo, mechanical
and interface. Sound pauses while the tab is hidden.
