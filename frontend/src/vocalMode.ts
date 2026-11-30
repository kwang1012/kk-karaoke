/** Guide level 1 is the original vocal at full gain; 0 is plain karaoke. There is no separate on/off. */
export const hasFullVocal = (guideLevel: number) => guideLevel >= 1;

export const toggledGuideLevel = (guideLevel: number) => (hasFullVocal(guideLevel) ? 0 : 1);

/**
 * The guide level a room message or snapshot carries. Clients that predate the single level
 * only send `vocalOn`, which means 1 (on) or 0 (off).
 */
export function guideLevelOf(data: { guideLevel?: unknown; vocalOn?: unknown }): number | undefined {
  if (typeof data.guideLevel === 'number') return data.guideLevel;
  if (typeof data.vocalOn === 'boolean') return data.vocalOn ? 1 : 0;
  return undefined;
}
