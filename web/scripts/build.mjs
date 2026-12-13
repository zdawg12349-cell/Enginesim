// Bundles the game into ONE self-contained HTML file (dist/index.html) that
// works when opened straight from disk (file://): no modules to fetch, no
// external assets. Also writes dist/EngineWorkshop.zip containing it.
import { build, context } from "esbuild";
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, rmSync, writeFileSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const dist = join(root, "dist");
const watch = process.argv.includes("--watch");

const target = ["es2020", "chrome90", "firefox90", "safari15"];

// The sound synthesiser runs in a worker; its bundle is inlined into the page
// as a string (started from a Blob URL, which also works from file://).
async function workerSource() {
  const result = await build({
    entryPoints: [join(root, "src/audio/synthWorker.ts")],
    bundle: true,
    format: "iife",
    target,
    minify: !watch,
    legalComments: "none",
    write: false,
    logLevel: "warning",
  });
  return result.outputFiles[0].text;
}

const options = {
  entryPoints: [join(root, "src/main.ts")],
  bundle: true,
  format: "iife",
  target,
  minify: !watch,
  sourcemap: false,
  legalComments: "none",
  write: false,
  logLevel: "warning",
  define: { "process.env.NODE_ENV": '"production"', __SYNTH_WORKER__: JSON.stringify(await workerSource()) },
};

function page(js, css) {
  const template = readFileSync(join(root, "src/index.html"), "utf8");
  // Guard against "</script>" inside the bundle ending the inline script early.
  const safeJs = js.replace(/<\/script/gi, "<\\/script");
  const notice = readFileSync(join(root, "THIRD_PARTY_NOTICES.txt"), "utf8").replace(/--/g, "- -");
  return template
    .replace("/*__CSS__*/", () => css)
    .replace("/*__JS__*/", () => safeJs)
    .replace("<!--__NOTICES__-->", () => `<!--\n${notice}\n-->`);
}

function emit(result) {
  const js = result.outputFiles.find((f) => f.path.endsWith(".js")).text;
  const cssFile = result.outputFiles.find((f) => f.path.endsWith(".css"));
  const css = cssFile ? cssFile.text : "";
  mkdirSync(dist, { recursive: true });
  const html = page(js, css);
  writeFileSync(join(dist, "index.html"), html);
  return html.length;
}

function zip() {
  const zipPath = join(dist, "EngineWorkshop.zip");
  if (existsSync(zipPath)) rmSync(zipPath);
  const staging = join(dist, "EngineWorkshop");
  rmSync(staging, { recursive: true, force: true });
  mkdirSync(staging, { recursive: true });
  writeFileSync(join(staging, "index.html"), readFileSync(join(dist, "index.html")));
  writeFileSync(join(staging, "README.txt"), readFileSync(join(root, "PLAY.txt")));
  // -X: no extra file attributes, so the zip is the same for the same input.
  execFileSync("zip", ["-q", "-r", "-X", "EngineWorkshop.zip", "EngineWorkshop"], { cwd: dist });
  rmSync(staging, { recursive: true, force: true });
  return zipPath;
}

const outfile = join(dist, "bundle.js");
if (watch) {
  const ctx = await context({
    ...options,
    outfile,
    plugins: [
      {
        name: "inline",
        setup(b) {
          b.onEnd((r) => {
            if (r.errors.length === 0) console.log(`built ${(emit(r) / 1024).toFixed(0)} KB`);
          });
        },
      },
    ],
  });
  await ctx.watch();
} else {
  const result = await build({ ...options, outfile, metafile: true });
  const size = emit(result);
  const zipPath = zip();
  console.log(`dist/index.html ${(size / 1024).toFixed(0)} KB, ${zipPath.replace(root + "/", "")}`);
}
