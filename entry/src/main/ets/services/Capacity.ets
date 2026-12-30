import { hidebug } from '@kit.PerformanceAnalysisKit';

export function requireBudget(bytes: number): void {
  let budget = 512 * 1024 * 1024;
  try {
    const available = Number(hidebug.getSystemMemInfo().availableMem) * 1024;
    const rssLimit = Number(hidebug.getAppMemoryLimit().rssLimit) * 1024;
    const used = Number(hidebug.getAppNativeMemInfo().rss) * 1024;
    if (available > 0) budget = available * 0.56;
    if (rssLimit > 0) budget = Math.min(budget, (rssLimit - used) * 0.86);
  } catch {
    // Use a conservative memory budget if the device omits memory statistics.
  }
  if (bytes > budget) throw new Error('SR_CAPACITY');
}
