// Display formatting helpers (UI only; never used for simulation maths).

export function thousands(n: number): string {
  const negative = n < 0;
  const s = String(Math.floor(Math.abs(n) + 0.5));
  const out = s.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  return (negative ? "-" : "") + out;
}

export function money(n: number): string {
  return "$" + thousands(n);
}

export function fixed(n: number, decimals: number): string {
  return n.toFixed(decimals);
}

export function duration(seconds: number): string {
  const total = Math.max(0, Math.floor(seconds));
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = total % 60;
  const two = (v: number) => String(v).padStart(2, "0");
  if (h > 0) return `${h}h ${two(m)}m`;
  if (m > 0) return `${m}m ${two(s)}s`;
  return `${s}s`;
}

export function signed(n: number, decimals = 0): string {
  const text = n.toFixed(decimals);
  return n > 0 ? "+" + text : text;
}
