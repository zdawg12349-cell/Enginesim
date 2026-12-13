// Unit conversions. The simulation works internally in SI-derived units:
//   torque Nm, power kW, pressure kPa (absolute unless named "boost"),
//   temperature C, mass flow kg/s, rotational speed RPM.
// Display conversions are kept consistent so that
//   hp = lb-ft x RPM / 5252  holds exactly for any sample.

export const P_ATM = 101.325; // kPa
export const T_AMBIENT = 25; // C
export const R_AIR = 287.05; // J/(kg K)
export const CP_AIR = 1005; // J/(kg K)
export const CP_EXHAUST = 1150; // J/(kg K)
export const KW_TO_HP = 1.34102209;
export const NM_TO_LBFT = 0.737562149;
export const HP_CONSTANT = 5252;
export const KPA_TO_PSI = 0.145037738;
export const KPA_TO_BAR = 0.01;
export const RPM_TO_RADS = Math.PI / 30;

export function powerKw(torqueNm: number, rpm: number): number {
  return (torqueNm * rpm * RPM_TO_RADS) / 1000;
}

export function hp(kw: number): number {
  return kw * KW_TO_HP;
}

export function lbft(nm: number): number {
  return nm * NM_TO_LBFT;
}

/** Horsepower directly from torque and RPM: lb-ft x RPM / 5252. */
export function hpFromTorque(torqueNm: number, rpm: number): number {
  return (lbft(torqueNm) * rpm) / HP_CONSTANT;
}

export function kelvin(celsius: number): number {
  return celsius + 273.15;
}
