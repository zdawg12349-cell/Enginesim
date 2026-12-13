// Entry point of the single-file build: styles, then the game.
import "./ui/styles.css";
import { start } from "./ui/boot";

function fail(err: unknown): void {
  console.error(err);
  const boot = document.getElementById("boot");
  if (!boot) return;
  boot.classList.add("error");
  boot.classList.remove("hidden");
  boot.innerHTML = "";
  const title = document.createElement("h1");
  title.textContent = "Engine Workshop could not start";
  const text = document.createElement("p");
  text.textContent = err instanceof Error ? err.message : String(err);
  const hint = document.createElement("p");
  hint.textContent = "Try a current version of Chrome, Edge, Firefox or Safari.";
  boot.append(title, text, hint);
}

function main(): void {
  const root = document.getElementById("app");
  if (!root) throw new Error("The page is missing its #app element.");
  const running = start(root);
  document.getElementById("boot")?.classList.add("hidden");
  // Testing and debugging handle (only when asked for in the address).
  if (/[?&]debug=1\b/.test(location.search)) (window as unknown as { engineWorkshop: unknown }).engineWorkshop = running;
}

try {
  main();
} catch (err) {
  fail(err);
}
