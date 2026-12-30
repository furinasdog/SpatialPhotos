import { image } from '@kit.ImageKit';
import { resourceManager } from '@kit.LocalizationKit';

export interface SpatialPlane {
  left: number;
  top: number;
  width: number;
  height: number;
  shift: number;
  mesh?: ArrayBuffer;
  map: image.PixelMap;
}

export interface SpatialEngine {
  capabilities(): Promise<string>;
  lastInference(): string;
  setBackend(mode: number): void;
  classify(bgra: ArrayBuffer, w: number, h: number, resources: resourceManager.ResourceManager): Promise<number>;
  erase(bgra: ArrayBuffer, w: number, h: number, strokes: ArrayBuffer,
    resources: resourceManager.ResourceManager): Promise<image.PixelMap>;
  enhance(bgra: ArrayBuffer, w: number, h: number, scale: number, limited: boolean,
    resources: resourceManager.ResourceManager): Promise<image.PixelMap>;
  enhanceProgress(): number;
  pauseImport(paused: boolean): void;
  estimate(bgra: ArrayBuffer, w: number, h: number,
    resources: resourceManager.ResourceManager): Promise<ArrayBuffer>;
  modelProgress(): number;
  cancelImport(): void;
  estimateBase(bgra: ArrayBuffer, w: number, h: number,
    resources: resourceManager.ResourceManager): Promise<ArrayBuffer>;
  repair(bgra: ArrayBuffer, w: number, h: number, depth: ArrayBuffer,
    resources: resourceManager.ResourceManager): Promise<ArrayBuffer>;
  layers(bgra: ArrayBuffer, w: number, h: number, depth: ArrayBuffer, maximum: number): Promise<SpatialPlane[]>;
  background(bgra: ArrayBuffer, w: number, h: number, depth: ArrayBuffer): Promise<image.PixelMap>;
  still(bgra: ArrayBuffer, w: number, h: number, depth: ArrayBuffer,
    x: number, y: number, power: number, outW: number, outH: number, panX: number, panY: number): Promise<image.PixelMap>;
  movie(bgra: ArrayBuffer, w: number, h: number, depth: ArrayBuffer,
    power: number, fd: number): Promise<void>;
  movieProgress(): number;
  cancelMovie(): void;
}
declare const engine: SpatialEngine;
export default engine;
