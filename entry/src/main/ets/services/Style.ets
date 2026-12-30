import { common } from '@kit.AbilityKit';
import { openPhoto, readPixels } from './Images';
import { Source } from './Sources';

// Only decode a preview for classification. Never use it as the source for SR.
export async function classify(ctx: common.UIAbilityContext, source: Source): Promise<number> {
  try {
    const engine = (await import('libspatial.so')).default;
    const map = await openPhoto(ctx, source.uri, source.sample, 1280, 1200000);
    try {
      const p = await readPixels(map);
      return await engine.classify(p.bgra, p.w, p.h, ctx.resourceManager);
    } finally {
      await map.release();
    }
  } catch {
    return -1;
  }
}
