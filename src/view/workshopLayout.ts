// Engine stand geometry (studs; the engine models use 1 stud = 0.2 m, so a
// 2.0 litre four is about 3 studs long). Engine model space has the crank
// along Z with the rear at +Z, where the rear face meets the stand's mount
// head, and the exhaust side at +X.

/** Crank centreline above the floor. */
export const STAND_HEIGHT = 4.2;
/** Stand post offset behind the engine (model +Z). */
export const STAND_POST_X = 3.2;
/** Mount head face in engine model space. */
export const MOUNT_FACE_Z = STAND_POST_X - 0.6;
export const METRES_PER_STUD = 0.2;
