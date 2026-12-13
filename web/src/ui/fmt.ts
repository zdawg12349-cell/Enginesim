// Display formatting with the player's unit setting ("Metric" or
// "Imperial"). Power is always shown in horsepower (hp = lb-ft x RPM / 5252)
// with kW alongside in metric.

import * as Format from "../util/format";
import * as Units from "../util/units";

export type UnitSystem = "Metric" | "Imperial";

function finite(n: unknown): number {
  return typeof n === "number" && Number.isFinite(n) ? n : 0;
}

export const money = (n: number): string => Format.money(finite(n));
export const thousands = (n: number): string => Format.thousands(finite(n));
export const duration = (seconds: number): string => Format.duration(finite(seconds));

export function rpm(value: number): string {
  return Format.thousands(finite(value)) + " RPM";
}

export function power(hp: number, units?: UnitSystem): string {
  const v = finite(hp);
  if (units === "Imperial") return `${v.toFixed(1)} hp`;
  return `${v.toFixed(1)} hp (${(v / Units.KW_TO_HP).toFixed(0)} kW)`;
}

/** Lambda for tight spaces (the HUD). */
export function lambdaShort(value: number): string {
  if (!Number.isFinite(value)) return "—";
  return value >= NO_FUEL_LAMBDA ? "cut" : `λ ${value.toFixed(2)}`;
}

/** Whole horsepower, for tight spaces (the HUD). */
export function powerShort(hp: number): string {
  return `${Math.round(finite(hp))} hp`;
}

export function torque(nm: number, units?: UnitSystem): string {
  const v = finite(nm);
  if (units === "Imperial") return `${Units.lbft(v).toFixed(0)} lb-ft`;
  return `${v.toFixed(0)} Nm`;
}

/** Torque value in the display unit (for graphs). */
export function torqueValue(nm: number, units?: UnitSystem): number {
  return units === "Imperial" ? Units.lbft(finite(nm)) : finite(nm);
}

export function torqueUnit(units?: UnitSystem): string {
  return units === "Imperial" ? "lb-ft" : "Nm";
}

export function temp(c: number, units?: UnitSystem): string {
  const v = finite(c);
  if (units === "Imperial") return `${((v * 9) / 5 + 32).toFixed(0)} °F`;
  return `${v.toFixed(0)} °C`;
}

/** Gauge pressure (kPa above atmospheric). */
export function boost(kpa: number, units?: UnitSystem): string {
  const v = finite(kpa);
  if (units === "Imperial") return `${(v * Units.KPA_TO_PSI).toFixed(1)} psi`;
  return `${(v * Units.KPA_TO_BAR).toFixed(2)} bar`;
}

export function pressureBar(bar: number, units?: UnitSystem): string {
  const v = finite(bar);
  if (units === "Imperial") return `${(v * 100 * Units.KPA_TO_PSI).toFixed(0)} psi`;
  return `${v.toFixed(1)} bar`;
}

/** Lambda with the gasoline AFR equivalent. */
/** The simulation reports lambda 99 for a cycle with no fuel injected (fuel cut). */
export const NO_FUEL_LAMBDA = 50;

export function lambda(value: number, diesel?: boolean): string {
  const v = finite(value);
  if (v >= NO_FUEL_LAMBDA) return "No fuel (cut)";
  if (diesel) return `λ ${v.toFixed(2)}`;
  return `λ ${v.toFixed(2)} (${(v * 14.7).toFixed(1)}:1)`;
}

export function percent(f: number, decimals = 0): string {
  return `${(finite(f) * 100).toFixed(decimals)}%`;
}

export function signed(n: number, decimals = 0): string {
  return Format.signed(finite(n), decimals);
}

export function displacement(litres: number): string {
  return `${finite(litres).toFixed(1)} L`;
}
