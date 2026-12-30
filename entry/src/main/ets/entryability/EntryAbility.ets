import { Configuration, ConfigurationConstant, UIAbility } from '@kit.AbilityKit';
import { window, display } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { accessibility } from '@kit.AccessibilityKit';
import { sweepCache } from '../services/Sharing';
import { processingScope } from '../services/ImportJob';
import { hilog } from '@kit.PerformanceAnalysisKit';

export default class EntryAbility extends UIAbility {
  private readonly reductionChanged = (reduced: boolean): void => {
    AppStorage.setOrCreate('systemReduced', reduced);
    AppStorage.setOrCreate('reduceMotion', reduced || AppStorage.get<boolean>('animations') === false);
  };

  onCreate(): void {
    this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    sweepCache(this.context).catch(() => {});
    this.reductionChanged(false);
    if (deviceInfo.sdkApiVersion >= 23) {
      try {
        this.reductionChanged(accessibility.isAnimationReduceEnabledSync());
        accessibility.onAnimationReduceStateChange(this.reductionChanged);
      } catch {
        hilog.warn(0, 'SpatialPhotos', 'Animation preference unavailable');
      }
    }
  }

  private main?: window.Window;
  private warmup: number = -1;

  private layoutFull: boolean = false;
  private readonly insetsChanged = (): void => {
    if (!this.main || !this.layoutFull) return;
    try {
      const bars = this.main.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cutout = this.main.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const gesture = this.main.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const unit = display.getDefaultDisplaySync().densityPixels;
      const top = Math.max(bars.topRect.height, cutout.topRect.height);
      const bottom = Math.max(bars.bottomRect.height, cutout.bottomRect.height, gesture.bottomRect.height);
      const padding: Padding = { top: top / unit, bottom: bottom / unit };
      AppStorage.setOrCreate<Padding>('windowInsets', padding);
    } catch {
      hilog.warn(0, 'SpatialPhotos', 'Waiting for window insets');
    }
  };

  private async syncBars(): Promise<void> {
    const main = this.main;
    if (!main) return;
    try {
      const resources = this.context.resourceManager;
      const ink = '#' + (resources.getColorSync($r('app.color.ink').id) >>> 0).toString(16);
      const canvas = '#' + (resources.getColorSync($r('app.color.canvas').id) >>> 0).toString(16);
      main.setWindowBackgroundColor(canvas);
      await main.setWindowSystemBarProperties({
        statusBarColor: '#00000000', statusBarContentColor: ink,
        navigationBarColor: '#00000000', navigationBarContentColor: ink
      });
    } catch {
      hilog.warn(0, 'SpatialPhotos', 'Window colors managed by system');
    }
  }

  onConfigurationUpdate(_config: Configuration): void {
    this.syncBars();
    this.insetsChanged();
  }

  onWindowStageDestroy(): void {
    try { this.main?.off('avoidAreaChange', this.insetsChanged); } catch {}
    clearTimeout(this.warmup);
    this.layoutFull = false;
    this.main = undefined;
  }

  async onWindowStageCreate(stage: window.WindowStage): Promise<void> {
    try {
      this.main = stage.getMainWindowSync();
      await this.main.setWindowLayoutFullScreen(true);
      this.layoutFull = true;
      this.insetsChanged();
      await this.syncBars();
      this.main.on('avoidAreaChange', this.insetsChanged);
    } catch {
      hilog.warn(0, 'SpatialPhotos', 'Using system window insets');
    }
    stage.loadContent('pages/Index', (err) => {
      this.insetsChanged();
      if (err.code) {
        hilog.error(0, 'SpatialPhotos', 'Cannot load gallery (%{public}d)', err.code);
      } else {
        // Bind the module while the wall is idle, before the first release gesture.
        // The native nets and weights are created lazily on the worker.
        this.warmup = setTimeout(() => {
          if (this.main && AppStorage.get<boolean>('foreground') !== false) {
            import('libspatial.so').then((module) => module.default.capabilities()).catch(() => {});
          }
        }, 420);
      }
    });
  }

  onForeground(): void {
    this.insetsChanged();
    processingScope.visibility(true);
    AppStorage.setOrCreate('foreground', true);
  }

  onBackground(): void {
    processingScope.visibility(false);
    AppStorage.setOrCreate('foreground', false);
  }

  onDestroy(): void {
    if (deviceInfo.sdkApiVersion >= 23) {
      try {
        accessibility.offAnimationReduceStateChange(this.reductionChanged);
      } catch {
        hilog.warn(0, 'SpatialPhotos', 'Animation observer unavailable');
      }
    }
  }
}
