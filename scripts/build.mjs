// Bundles the game into ONE self-contained HTML file (index.html at the
// repository root) that works when opened straight from disk (file://): no
// modules to fetch, no external assets. Also writes EngineWorkshop.zip with
// that page and the player's README.
import { build, context } from "esbuild";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { makeZip } from "./zip.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const pagePath = join(root, "index.html");
const zipPath = join(root, "EngineWorkshop.zip");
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
  const html = page(js, css);
  writeFileSync(pagePath, html);
  return html.length;
}

function zip() {
  const archive = makeZip([
    { name: "EngineWorkshop/", data: "" },
    { name: "EngineWorkshop/index.html", data: readFileSync(pagePath) },
    { name: "EngineWorkshop/README.txt", data: readFileSync(join(root, "PLAY.txt")) },
  ]);
  writeFileSync(zipPath, archive);
  return archive.length;
}

// esbuild needs an output name to pick file types; nothing is written there.
const outfile = join(root, "build-output", "bundle.js");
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
  const zipSize = zip();
  console.log(`index.html ${(size / 1024).toFixed(0)} KB, EngineWorkshop.zip ${(zipSize / 1024).toFixed(0)} KB`);
}
