/** Guide level 1 is the original vocal at full gain; 0 is plain karaoke. There is no separate on/off. */
export const hasFullVocal = (guideLevel: number) => guideLevel >= 1;

export const toggledGuideLevel = (guideLevel: number) => (hasFullVocal(guideLevel) ? 0 : 1);
