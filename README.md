# Engine Workshop

Build, tune, run and dyno seventeen engines in your web browser. The whole
game is one HTML file. It runs offline, straight from your disk, with nothing
to install.

## Play

1. Download **[EngineWorkshop.zip](EngineWorkshop.zip)** (on GitHub: open the
   file, then press *Download raw file*).
2. Unzip it and double-click `index.html`.

Or download [`index.html`](index.html) on its own: it is the same page.
The zip also has a `README.txt` with the controls.

The game needs a current Chrome, Edge, Firefox or Safari. The 3D view uses
WebGL; without it the menus, simulation and sound still work. Progress is
saved in the browser automatically. Settings → *Export save* writes it to a
file you can import in another browser.

To host it, any static web server works. On GitHub Pages, choose *Deploy
from a branch* with the root folder: `index.html` is at the top level.

## What is in it

- **17 engines**: ten gasoline, six diesel and the special SHOGUN V12.
  - Gasoline: 2.0 NA, 2.0 high-rev, 2.0 turbo and 2.4 inline fours, a turbo
    boxer four, two- and three-rotor Wankels, an NA straight six, a
    twin-turbo V6 and an NA V10.
  - Diesel: a 2.0 four, a 2.5 five, a 3.0 six, a 3.0 six HO with compound
    two-stage turbos, a V6 and a V8.
  - Each engine has its own geometry, firing order, RPM range, torque curve,
    thermal behaviour, failure limits, 3D model and sound.
- **24 part slots and 179 parts** with real trade-offs. When an install is
  refused, the game says why: a missing prerequisite, the wrong fuel or engine
  type, head and camshaft clearance, turbo layout and manifold, parts that
  must come off first, or money.
- **Assembly** on an engine stand in your workshop bay:
  - timed, animated installs with tool sounds (Settings has a fast-install
    option);
  - a 24-step checklist and a ghost preview of a part before you buy it;
  - exploded and cutaway views, slow motion and running internals;
  - click any part on the engine to open its slot.
- **One simulation drives everything**: the dyno, damage, sound, animation and
  gauges all read the same engine model. Power is computed as
  hp = lb-ft × RPM / 5252.
- **Turbo layouts**: NA, single, twin and compound. Each has its own spool,
  surge, wastegate and blow-off behaviour, shown in a live airflow diagram.
- **ECU tuning** with three tune slots and four ECU tiers (factory, piggyback,
  standalone, race):
  - boost, timing, mixture, rev and launch limits, two-step, anti-lag, fuel
    cut, overboost protection and throttle response;
  - RPM × load ignition and mixture maps, plus boost and diesel fuel maps,
    edited cell by cell;
  - an advisor that flags knock-prone, lean and rich cells, and a comparison
    with the last dyno run.
- **Deterministic damage**: component health, wear, an explanation for every
  failure, repair and rebuild.
- **Dyno**: warm-up, stabilise, full-throttle sweep and cool-down. It shows
  live power and torque curves, peaks, saved runs and comparisons, and pays
  out for valid pulls.
- **Sound**: synthesised in the browser from each engine's layout, firing
  order and parts; nothing is downloaded.
  - 21 layers per engine: on-load, off-load and high-cam loops at three RPM
    points, idle, limiter, intake, mechanical, cranking, fan, boil, two turbo
    whines, hiss, surge and wastegate.
  - Layers react to RPM, throttle, load, exhaust parts, muffler, turbo and
    temperature.
  - Pops, crackles, two-step bangs, blow-off and wastegate shots come from
    the simulation. Sound is spatial, and there are six volume sliders.
- **Unlimited money** is on by default: every part and engine is free and
  every engine is unlocked. Switching it off in Settings gives the normal
  career game below; the career balance is kept either way.
- **Progression**: money, engine unlocks, daily rewards with streaks, three
  daily challenges, achievements, playtime rewards, offline earnings (up to 8
  hours), dyno payouts and power milestones.
- **Customisation**: engine paint (5 zones, 16 colours, 5 finishes) and your
  bay's floor, back wall and lighting.
- **Builds**: up to 8 saved builds. *Share code* turns a build (parts, tune,
  paint) into a short text code. Paste a friend's code into Boards → *Visit a
  build* to put their engine on the visitor stand: start it, rev it, run it on
  the dyno, or copy its tune.
- **Leaderboards**: Overall, Naturally Aspirated, Stock Block and Diesel,
  kept in this browser and filled only from valid dyno runs.
- **Interface**: 13 sections plus a HUD with gauges and warning lights.
  - Desktop uses a navigation rail and a side panel.
  - Phones and small windows use a bottom bar, a bottom sheet, a touch
    throttle pedal and a launch button.
  - The 3D view keeps the engine centred in the space the panels leave free.
  - Pressing a disabled button tells you why it is disabled.

## Controls

| Input | Action |
| --- | --- |
| W | Full throttle (hold Shift for half) |
| 1–9 / 0 | Hold 10–90 % throttle / let go |
| Space | Launch control (two-step), while held |
| F | Show or hide the on-screen pedal |
| G | Frame the whole engine |
| X / C / Z | Exploded view, cutaway, slow motion |
| Drag / wheel | Orbit and zoom (arrow keys and + / − too) |
| Click a part | Open its slot in Parts |
| Esc | Close the panel |
| Gamepad | Right trigger throttle, X launch |
| Touch | Pedal: slide up to rev; hold LAUNCH for the two-step |

To keep a separate save (for testing, or two players on one computer), add
`?profile=name` to the address, for example `index.html?profile=test`.

## Development

You need Node.js 22.12 or newer.

Install the dependencies:

```bash
npm install
```

Build `index.html` and `EngineWorkshop.zip`:

```bash
npm run build
```

Rebuild on every change while you edit:

```bash
npm run dev
```

Run the unit tests (simulation, game rules, models, sound, interface logic,
packaging):

```bash
npm test
```

Type-check the code:

```bash
npm run typecheck
```

Run the browser test. It needs Playwright with Chromium; see
[docs/TESTING.md](docs/TESTING.md).

```bash
npm run e2e
```

Run all of the above in order:

```bash
npm run check
```

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): how the code is organised.
- [docs/AUDIO.md](docs/AUDIO.md): how the sound is made and mixed.
- [docs/TESTING.md](docs/TESTING.md): what the tests cover, and a manual
  checklist.

### History

This project started as a Roblox game in Luau. It was then ported to the
browser: the same engines, parts, simulation, rules and models, checked
against golden data exported from the Luau version. The Roblox version is in
the git history: commit `3a3a21c` is the finished Roblox game, and `8ce85e5`,
the last commit before it was removed, also has the Lune scripts that
exported the data and the golden test data. In the browser port, the
multiplayer workshop became share codes, a visitor stand and local
leaderboards.

## Credits

The game is inspired by *Advanced Engine Simulator* by puels. Nothing from
that game is copied: every model is built from code, every sound is
synthesised, and all engine names are invented. The 3D view uses
[three.js](https://threejs.org) (MIT licence); its notice is in
[THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt) and at the top of
`index.html`.
