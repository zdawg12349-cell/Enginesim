# Testing

## Automated

Run everything in order (type check, unit tests, build, browser test):

```bash
npm run check
```

### Unit tests

```bash
npm test
```

The unit tests run in Node with vitest. They need no browser and no GPU:
the 3D tests build three.js scene objects, which need no renderer, and the
sound tests render audio into plain arrays.

| Suite | Tests | Covers |
| --- | --- | --- |
| `port` | 107 | The TypeScript simulation against golden data exported from the original Luau version: stock specs for all 17 engines, install and remove verdicts with their reasons, default ECU calibrations, dyno results and transient traces for 23 scenarios, tune advice, deterministic failure, prices, rewards and the daily-challenge random numbers. |
| `models` | 23 | Procedural models. Port fidelity: stock, variant, kit and turbo builds and slot options match the original builders. Also: every part option in every slot of every engine builds, the mechanism (crank, rods, pistons, valves, cams, rotors) poses and returns to rest, clearances, turbo hardware, anchors, fasteners, paint zones and rebuild rules. |
| `game` | 16 | Game rules: a new game, rejected actions and payloads, purchases at the catalogue price, timed installs and cancelling, no work on a running engine, the throttle, a full dyno pull and its payout, daily and offline rewards, builds, saves with a backup and sanitising, save import, and share codes with the visitor stand. |
| `audio` | 25 | DSP (filters, FFT, band-limited noise, seamless loops), the synthesiser (whole engine cycles, levels, distinct engines and variants, matching the original audio export) and the mix (RPM cross-fades, load, limiter, muffler, turbo layers, the high-lift cam, the equal-length boxer header, events, hostile telemetry, volume sliders). |
| `view` | 21 | The 3D engine view: the station, partial rebuilds, posing on the stand, animation from telemetry, exhaust glow, exploded and cutaway views, paint, ghost previews, the dyno absorber, the camera focus, the install timeline (bolts in torque order, swaps, removals) and the assembly animator. |
| `ui` | 36 | Interface logic: HUD text, warning lights and gauge scales; the start button and hints through a real game; throttle input; graph scales; map editing; the 13 sections, compact layout, shortcuts and what the menus cover; the camera projection; the audio status text; panel helpers (readings, curves, checklist, airflow diagram, tune ranges, rewards). |
| `build` | 3 | The zip writer used for `EngineWorkshop.zip`: CRC-32, reading back every entry, and identical output for identical input. |

The golden data is in `tests/golden/`. It was exported with Lune from the
Luau version:

- `tests/tools/export_web_golden.luau` wrote the simulation and rules files;
- `tests/tools/export_web_models.luau` wrote `models.json.gz`;
- `tests/tools/audio_params.luau` wrote `audio_engines.json`.

Those scripts and the Luau code are in the git history up to commit
`8ce85e5`. A failing port test means the browser game no longer computes what
the original computed. Change the golden data only together with a deliberate
change to the rules.

### Type check

```bash
npm run typecheck
```

The project uses strict TypeScript with unused locals and parameters
reported as errors.

### Browser test

The browser test opens the built `index.html` from disk (`file://`), the way
a player does, in headless Chromium. Build first:

```bash
npm run build
```

Then run it:

```bash
npm run e2e
```

It needs Playwright and its Chromium, which are not dependencies of the
project. Install them once:

```bash
npm i -D playwright
```

```bash
npx playwright install chromium
```

WebGL runs in software (SwiftShader), so no GPU is needed. A full run takes
about 10 minutes, most of it in the every-engine section. It prints one
line for each check and fails (exit code 1) on any failed check, uncaught
page error or console error. Screenshots go to `test-results/e2e/`.

| Section | Checks |
| --- | --- |
| Desktop (1400 × 860) | Start-up without errors. Sound starts after the first click. *Assemble* in the Checklist and fast-forward to a complete engine. Start the engine, rev it with W and the digit keys, and use the on-screen pedal. Nothing on the HUD overlaps while revving beside an open panel, or on the visitor stand. A dyno pull from the Dyno panel: valid, a sensible power figure, a payout, a drawn curve and an Overall board entry. A factory-ECU tune change, and a locked setting that explains itself. Buy and install the standalone ECU at its exact price. The map editor: unlocked cells, drag selection, and a nudge that changes only the selected cells. Parts preview, paint, a share code loaded onto the visitor stand and back, units, save export (a JSON download), every panel, Esc, the view-mode keys, and progress surviving a reload. |
| Phone (iPhone 13) | Portrait: the compact layout, bottom bar and sheet, the touch pedal on by default, assembling, Start, a real touch slide on the pedal that revs the engine, releasing it, and holding LAUNCH. Landscape: the side sheet. In both orientations, and on the visitor stand, the top bar, visitor bar, toasts, gauges, hint, buttons and touch controls do not overlap (toasts may pass over the hint). |
| Every engine | Each of the 17 engines is bought, assembled stock, started and revved. Its sound has at least three active layers, a screenshot is taken, and a dyno pull is valid. |
| Without WebGL | The page shows a message in place of the 3D view, and the menus still work. |

The test uses its own save names (`?profile=e2e…`) in a fresh browser
context, so it never touches a player's save.

## What the automated tests cannot check

- Browsers other than Chromium. Firefox and Safari are not run
  automatically.
- Real graphics hardware: frame rate, shading and anti-aliasing on a real
  GPU. Software WebGL is slow, so the browser test checks behaviour, not
  smoothness.
- How the sound actually sounds. The tests check levels, spectra and mixing,
  not taste, and not real speakers or headphones.
- Touch feel on a real phone or tablet, the on-screen keyboard and notches.
- Opening the file by double-clicking it, and hosting on a web server.

## Manual checklist

Use a separate save for testing so a real save is not changed: add
`?profile=test` to the address.

1. **Unzip and open.** Unzip `EngineWorkshop.zip` on Windows and macOS.
   Double-click `index.html`. The boot screen disappears and the workshop
   shows the engine on its stand.
2. **Browsers.** Repeat the steps below in current Chrome or Edge, Firefox
   and Safari.
3. **Core loop.** Checklist → *Assemble*. Watch a few parts go on with tool
   sounds. Start the engine, hold W, check the gauges, let go, stop it.
4. **Sound.** After the first click the sound status reads *Sound is on*.
   Idle, revving, the limiter and shutdown sound like one engine. A diesel,
   a rotary and the SHOGUN V12 sound clearly different. Removing the muffler
   makes it much louder. A turbo engine whines, hisses and blows off. The
   six volume sliders work.
5. **Dyno.** Run a pull: warm-up, sweep and cool-down, a curve, peaks and a
   payout.
6. **Tuning.** With a standalone ECU, edit map cells, run the dyno again and
   compare. A dangerous tune knocks and then fails with an explanation;
   repair it.
7. **Views.** X, C and Z, orbit, zoom, G to frame, and clicking a part.
8. **Phone or tablet.** Open the page from a web server or GitHub Pages
   (phones cannot open a local file easily). Check the bottom bar and sheet,
   the touch pedal, LAUNCH, turning the device, and that nothing hides under
   a notch.
9. **Saving.** Reload: progress stays. Settings → *Export save*, then import
   it in another browser. Close the tab during an install, reopen: the save
   is intact.
10. **Share codes.** Copy a build's share code, paste it in Boards in
    another browser, and run the visitor's engine.
11. **Performance.** On a mid-range laptop and phone, the view stays smooth
    with the engine running and a panel open. Settings → *Graphics: Low*
    (no shadows, lower resolution) helps on slow devices.
12. **GitHub Pages.** Publish the root folder and open the page from its
    address.
