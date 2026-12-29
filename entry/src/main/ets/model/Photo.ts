export const DEPTH_BYTES = 518 * 518;
export const RESTORED_SIZE = 384;
export const RESTORED_BYTES = DEPTH_BYTES + 8 + 4 * RESTORED_SIZE * RESTORED_SIZE;
export const DEFAULT_POWER = 65;
export enum PhotoAction { Open, Save, Share, Process, Remove, Menu }

export function validDepthSize(n: number): boolean {
  return n === DEPTH_BYTES || n === RESTORED_BYTES;
}
export const MAX_AREA = 4 * 1024 * 1024;
export const MAX_EDGE = 2560;
export const MAX_SUPER_EDGE = 4096;
export const BITMAP_EDGE = 32768;
export const BITMAP_AREA = 128 * 1024 * 1024;

export function needsEnhancement(width: number, height: number, screenWidth: number, always: boolean = false): boolean {
  return always || Math.min(width, height) < screenWidth;
}

export function superSize(width: number, height: number, factor: number, limited: boolean = true): Size {
  if (factor !== 2 && factor !== 4) throw new Error('BAD_SCALE');
  scaledSize(width, height, MAX_SUPER_EDGE);
  const ratio = limited ? Math.min(factor, MAX_SUPER_EDGE / Math.max(width, height)) : factor;
  const w = Math.round(width * ratio);
  const h = Math.round(height * ratio);
  if (w > BITMAP_EDGE || h > BITMAP_EDGE || w * h > BITMAP_AREA ||
    width > BITMAP_EDGE || height > BITMAP_EDGE || width * height > BITMAP_AREA) throw new Error('SR_CAPACITY');
  return { width: w, height: h };
}

// PixelMap, packed readback, native staging and a second copy at output. Allow
// headroom for the loaded model, tile workspaces, the UI and image encoding.
export function enhancementBudget(width: number, height: number, target: Size): number {
  return 176 * 1024 * 1024 + 16 * width * height + 9 * target.width * target.height;
}

export interface Size {
  width: number;
  height: number;
}

export class Photo {
  constructor(public id: string, public title: string, public width: number, public height: number,
    public created: number, public folder: string = '') {
  }

  get detailed(): boolean {
    return this.id.endsWith('_q');
  }

  get multiplier(): number {
    if (this.id.includes('_x4')) return 4;
    if (this.id.includes('_x2')) return 2;
    return 1;
  }

  get sample(): boolean {
    return this.folder.length === 0;
  }
}

export function samples(): Photo[] {
  return [
    new Photo('ray', '水下仰望', 2048, 1536, 0),
    new Photo('bay', '山间湖光', 2048, 1152, 0),
    new Photo('city', '悉尼港湾', 1208, 680, 0)
  ];
}

export function clamp(n: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, n));
}

export function scaledSize(w: number, h: number, longEdge: number, area: number = MAX_AREA,
  even: boolean = false): Size {
  if (!Number.isInteger(w) || !Number.isInteger(h) || w < 2 || h < 2 || w * h > 350000000 ||
    Math.max(w, h) > 32 * Math.min(w, h)) {
    throw new Error('IMAGE_BOUNDS');
  }
  const factor = Math.min(1, longEdge / Math.max(w, h), Math.sqrt(area / (w * h)));
  const unit = even ? 2 : 1;
  return { width: Math.max(2, Math.floor(w * factor / unit) * unit),
    height: Math.max(2, Math.floor(h * factor / unit) * unit) };
}

export function exifCode(tag: string): number {
  const canonical = tag.toLowerCase().trim().replace(/[ _]/g, '-');
  const labels = ['top-left', 'top-right', 'bottom-right', 'bottom-left', 'left-top', 'right-top',
    'right-bottom', 'left-bottom'];
  const value = Number(canonical);
  if (Number.isInteger(value) && value >= 1 && value <= 8) {
    return value;
  }
  return Math.max(1, labels.indexOf(canonical) + 1);
}

export function rotationDegrees(code: number): number {
  if (code === 3 || code === 4) return 180;
  if (code === 5 || code === 8) return 270;
  if (code === 6 || code === 7) return 90;
  return 0;
}

export function mirrored(code: number): boolean {
  return code === 2 || code === 4 || code === 5 || code === 7;
}

export function photoTitle(created: number): string {
  const date = new Date(created);
  return date.getFullYear() + '年' + (date.getMonth() + 1) + '月' + date.getDate() + '日';
}

// Only names committed by PhotoLibrary are valid. Never reconstruct paths from imported file names.
export function fromDirectory(root: string, id: string): Photo | undefined {
  if (!/^[0-9]{13}_[0-9]{6}_[0-9]{1,5}x[0-9]{1,5}(_x[24])?(_q)?$/.test(id)) return undefined;
  const parts = id.split('_');
  const dim = parts[2].split('x');
  const width = Number(dim[0]);
  const height = Number(dim[1]);
  const enhanced = parts[3] === 'x4' || parts[3] === 'x2';
  const edge = enhanced ? BITMAP_EDGE : MAX_EDGE;
  const area = enhanced ? BITMAP_AREA : MAX_AREA;
  if (width < 2 || height < 2 || width > edge || height > edge || width * height > area) return undefined;
  const created = Number(parts[0]);
  return new Photo(id, photoTitle(created), width, height, created, root + '/' + id);
}
