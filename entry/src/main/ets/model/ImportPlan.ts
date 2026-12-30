export enum Phase {
  Choose, UpscaleChoice, Style, Staging, Reading, Upscale, Enhanced, Depth, Base, Repair,
  Writing, Thumbnail, Reveal, Commit, Done
}

export function styleFactor(acg: number): number {
  if (!Number.isFinite(acg) || acg < 0 || acg > 1) return 0;
  if (acg >= 0.85) return 4;
  return acg <= 0.15 ? 2 : 0;
}

export function styleFeedback(acg: number): string {
  if (!Number.isFinite(acg) || acg < 0 || acg > 1) return '识别失败，请手动选择';
  const confidence = Math.floor(Math.max(acg, 1 - acg) * 100);
  if (!styleFactor(acg)) return '置信度 ' + confidence + '%，请手动选择';
  return '自动识别为' + (acg >= 0.85 ? '二次元' : '非二次元') + ' · ' + confidence + '%';
}

export class ImportPlan {
  private scores: number[] = [];
  undecided: number[] = [];
  anime: number = 0;
  real: number = 0;

  record(index: number, score: number): void {
    this.scores[index] = score;
    const factor = styleFactor(score);
    if (factor === 4) this.anime++;
    else if (factor === 2) this.real++;
    else this.undecided.push(index);
  }

  feedback(index: number): string {
    return this.scores[index] === undefined ? '' : styleFeedback(this.scores[index]);
  }

  automaticLabel(index: number): string {
    return styleFactor(this.scores[index]) ? this.feedback(index) : '';
  }

  finishScan(): Phase {
    if (this.phase !== Phase.Style || this.anime + this.real + this.undecided.length !== this.eligible)
      throw new Error('INCOMPLETE_SCAN');
    if (!this.undecided.length) this.phase = Phase.Staging;
    return this.phase;
  }

  phase: Phase = Phase.Choose;
  quality: number = 0;
  factor: number = 1;

  constructor(public count: number, public eligible: number) {}

  choose(direction: number): Phase {
    if (direction !== -1 && direction !== 1) throw new Error('DIRECTION');
    switch (this.phase) {
      case Phase.Choose:
        this.quality = direction;
        this.phase = this.eligible > 0 ? Phase.UpscaleChoice : Phase.Staging;
        break;
      case Phase.UpscaleChoice:
        this.phase = direction > 0 ? Phase.Style : Phase.Staging;
        break;
      case Phase.Style:
        this.factor = direction < 0 ? 4 : 2;
        this.phase = Phase.Staging;
        break;
    }
    return this.phase;
  }

  back(): boolean {
    if (this.phase === Phase.Style) {
      this.scores = [];
      this.undecided = [];
      this.anime = 0;
      this.real = 0;
      this.phase = Phase.UpscaleChoice;
    }
    else if (this.phase === Phase.UpscaleChoice) this.phase = Phase.Choose;
    else return false;
    return true;
  }

  factorFor(eligible: boolean, index: number = -1): number {
    return eligible ? (styleFactor(this.scores[index]) || this.factor) : 1;
  }
}

export function label(phase: Phase, side: number): string {
  if (phase === Phase.UpscaleChoice) return side < 0 ? '跳过' : '超分';
  if (phase === Phase.Style) return side < 0 ? '二次元' : '现实';
  return side < 0 ? '快速' : '高精';
}

export function subtitle(phase: Phase, side: number): string {
  if (phase === Phase.UpscaleChoice) return side < 0 ? '保留原尺寸' : '提升分辨率';
  if (phase === Phase.Style) return side < 0 ? '插画 · 4 倍' : '实拍 · 2 倍';
  return side < 0 ? '标准景深' : '细化与补全';
}

// Determinate sections use actual tile/stage counts. Single opaque inference
// calls use an asymptotic estimate, never reaching the next checkpoint early.
export function estimatedFraction(ms: number, typical: number): number {
  return 0.94 * (1 - Math.exp(-Math.max(0, ms) * 1.35 / typical));
}

export function photoProgress(phase: Phase, factor: number, fraction: number): number {
  const f = Math.max(0, Math.min(1, fraction));
  const start = factor > 1 ? 63 : 5;
  const span = 90 - start;
  switch (phase) {
    case Phase.Reading: return 2;
    case Phase.Upscale: return 4 + f * 57;
    case Phase.Enhanced: return 62;
    case Phase.Depth: return start + span * f;
    case Phase.Base: return start + span * f * 0.74;
    case Phase.Repair: return start + span * (0.74 + 0.26 * f);
    case Phase.Writing: return 90;
    case Phase.Thumbnail: return 93;
    case Phase.Reveal: return 96 + f * 2;
    case Phase.Commit: return 99;
    case Phase.Done: return 100;
    default: return 0;
  }
}

export function totalProgress(phase: Phase, done: number, total: number, perPhoto: number): number {
  if (phase === Phase.Done) return 100;
  if (phase === Phase.Staging) return Math.min(3, perPhoto * 0.03);
  return Math.min(99.7, 3 + (done + perPhoto * 0.01) * 97 / Math.max(1, total));
}
