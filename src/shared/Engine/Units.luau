--!strict
-- Unit conversions. The simulation works internally in SI-derived units:
--   torque Nm, power kW, pressure kPa (absolute unless named "boost"),
--   temperature C, mass flow kg/s, rotational speed RPM.
-- Display conversions are kept consistent so that
--   hp = lb-ft x RPM / 5252.113  holds exactly for any sample.

local Units = {}

Units.P_ATM = 101.325 -- kPa
Units.T_AMBIENT = 25 -- C
Units.R_AIR = 287.05 -- J/(kg K)
Units.CP_AIR = 1005 -- J/(kg K)
Units.CP_EXHAUST = 1150 -- J/(kg K)
Units.KW_TO_HP = 1.34102209 -- mechanical horsepower per kW
Units.NM_TO_LBFT = 0.737562149
Units.HP_CONSTANT = 5252 -- hp = lb-ft x RPM / 5252 (the RPM at which hp equals lb-ft)
Units.KPA_TO_PSI = 0.145037738
Units.KPA_TO_BAR = 0.01
Units.RPM_TO_RADS = math.pi / 30

function Units.powerKw(torqueNm: number, rpm: number): number
	return torqueNm * rpm * Units.RPM_TO_RADS / 1000
end

function Units.hp(kw: number): number
	return kw * Units.KW_TO_HP
end

function Units.lbft(nm: number): number
	return nm * Units.NM_TO_LBFT
end

-- Horsepower directly from torque and RPM (consistent with powerKw + hp).
function Units.hpFromTorque(torqueNm: number, rpm: number): number
	return Units.lbft(torqueNm) * rpm / Units.HP_CONSTANT
end

function Units.kelvin(celsius: number): number
	return celsius + 273.15
end

return Units
