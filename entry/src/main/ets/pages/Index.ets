import { window, display, matrix4, uiMaterial } from '@kit.ArkUI';
import { abilityAccessCtrl, common, PermissionRequestResult } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { motion } from '@kit.MultimodalAwarenessKit';
import { MirrorCameraService } from '../camera/MirrorCameraService';

const TAG: string = 'MirrorPage';
const DOMAIN: number = 0x0202;
const APP_MAX_ZOOM: number = 10;
const ZOOM_PRESETS: number[] = [1, 2, 5, 10];
const LIGHT_CONTENT_COLOR: string = '#FFFFFF';
const DARK_CONTENT_COLOR: string = '#000000';
const LOG_MAX_ZOOM: number = Math.log2(APP_MAX_ZOOM);
const DIAL_RADIUS: number = 520;
const DIAL_APEX_Y: number = 46;
const DIAL_LABEL_VALUES: number[] = [1, 2, 5, 10];
const PREFS_NAME: string = 'mirror_settings';
const KEY_MIRROR_ON: string = 'mirrorOn';
const KEY_BACK_CAMERA: string = 'backCamera';
const KEY_LIGHT_BRIGHTNESS: string = 'lightBrightness';
const KEY_LIGHT_TONE: string = 'lightTone';
const KEY_TIP_SHOWN: string = 'tipShown';
const KEY_AUTO_PITCH: string = 'autoPitch';

interface LightTone {
  name: string;
  tint: string;
}

const LIGHT_TONES: LightTone[] = [
  { name: '暖光', tint: '#FFEBD6' },
  { name: '中性', tint: '#FFFFFF' },
  { name: '冷光', tint: '#DEEDFF' }
];

const PILL_MATERIAL: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
  style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
  applyShadow: false,
  interactive: true,
  lightEffect: { color: '#FFFFFF' }
});

const ICON_BUTTON_MATERIAL: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
  style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
  applyShadow: false,
  interactive: true,
  lightEffect: { color: '#FFFFFF' }
});

const DOCK_MATERIAL: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
  style: uiMaterial.ImmersiveStyle.THIN,
  interactive: false,
  applyShadow: true
});

const PRIMARY_MATERIAL: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
  style: uiMaterial.ImmersiveStyle.REGULAR,
  materialColor: '#3DFFFFFF',
  interactive: true,
  lightEffect: { color: '#FFFFFF' }
});

const LIGHT_DONE_MATERIAL: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
  style: uiMaterial.ImmersiveStyle.THIN,
  materialColor: '#99000000',
  interactive: true,
  lightEffect: { color: '#FFFFFF' }
});

class MirrorSurfaceController extends XComponentController {
  onCreated?: (surfaceId: string) => void;
  onDestroyed?: (surfaceId: string) => void;

  onSurfaceCreated(surfaceId: string): void {
    this.onCreated?.(surfaceId);
  }

  onSurfaceDestroyed(surfaceId: string): void {
    this.onDestroyed?.(surfaceId);
  }
}

@Entry
@Component
struct Index {
  @State hasCameraPerm: boolean = false;
  @State permDenied: boolean = false;
  @State cameraReady: boolean = false;
  @State cameraFailed: boolean = false;
  @State zoomRatio: number = 1;
  @State previewScale: number = 1;
  @State lightOn: boolean = false;
  @State lightBrightness: number = 1;
  @State lightTone: number = 1;
  @State mirrorOn: boolean = true;
  @State usingBack: boolean = false;
  @State canSwitch: boolean = false;
  @State autoPitch: boolean = true;
  @State pitchAvailable: boolean = false;
  @State pitchAmount: number = 0;
  @State previewHeightPx: number = 0;
  @State tipVisible: boolean = false;
  @State statusBarHeight: number = 0;
  @State navBarHeight: number = 0;
  @State cutoutLeft: number = 0;
  @State cutoutRight: number = 0;
  @State materialSupported: boolean = false;
  @State dialOpen: boolean = false;
  @State dialWidth: number = 360;
  @State gripOnLeft: boolean = false;
  @State screenWidth: number = 360;
  @State screenHeight: number = 780;

  private cameraService: MirrorCameraService = new MirrorCameraService();
  private surfaceController: MirrorSurfaceController = new MirrorSurfaceController();
  private surfaceId: string = '';
  private pinchBaseZoom: number = 1;
  private panBaseZoom: number = 1;
  private dialBaseZoom: number = 1;
  private prefs: preferences.Preferences | null = null;
  private prefsReady: boolean = false;
  private starting: boolean = false;
  private pageVisible: boolean = true;
  private cameraGeneration: number = 0;
  private tipWasShown: boolean = false;
  private tipTimer: number = -1;
  private gripListener: (status: motion.HoldingHandStatus) => void =
    (status: motion.HoldingHandStatus): void => {
      if (status === motion.HoldingHandStatus.LEFT_HAND_HELD) {
        this.gripOnLeft = true;
        hilog.info(DOMAIN, TAG, 'holding hand: left');
      } else if (status === motion.HoldingHandStatus.RIGHT_HAND_HELD) {
        this.gripOnLeft = false;
        hilog.info(DOMAIN, TAG, 'holding hand: right');
      }
    };

  aboutToAppear(): void {
    this.materialSupported = uiMaterial.isImmersiveMaterialSupported();
    hilog.info(DOMAIN, TAG, 'immersive material supported: %{public}s',
      this.materialSupported ? 'true' : 'false');
    this.subscribeGrip();
    this.surfaceController.onCreated = (surfaceId: string): void => {
      this.onSurfaceReady(surfaceId);
    };
    this.surfaceController.onDestroyed = (surfaceId: string): void => {
      if (this.surfaceId === surfaceId) {
        this.surfaceId = '';
        this.stopCamera();
      }
    };
    this.setupWindow();
    this.init();
  }

  onPageShow(): void {
    this.pageVisible = true;
    this.startCamera();
  }

  onPageHide(): void {
    this.pageVisible = false;
    if (this.lightOn) {
      this.exitLight();
    }
    this.dialOpen = false;
    this.stopCamera();
  }

  aboutToDisappear(): void {
    this.pageVisible = false;
    if (this.tipTimer !== -1) {
      clearTimeout(this.tipTimer);
    }
    this.unsubscribeGrip();
    this.stopCamera();
    this.restoreWindow();
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async init(): Promise<void> {
    try {
      const prefs: preferences.Preferences = await preferences.getPreferences(this.context(), PREFS_NAME);
      this.prefs = prefs;
      this.mirrorOn = prefs.getSync(KEY_MIRROR_ON, true) !== false;
      this.usingBack = prefs.getSync(KEY_BACK_CAMERA, false) === true;
      this.autoPitch = prefs.getSync(KEY_AUTO_PITCH, true) !== false;
      this.tipWasShown = prefs.getSync(KEY_TIP_SHOWN, false) === true;
      const brightness = prefs.getSync(KEY_LIGHT_BRIGHTNESS, 1);
      const tone = prefs.getSync(KEY_LIGHT_TONE, 1);
      if (typeof brightness === 'number' && Number.isFinite(brightness)) {
        this.lightBrightness = Math.min(1, Math.max(0.05, brightness));
      }
      if (typeof tone === 'number' && Number.isFinite(tone)) {
        this.lightTone = Math.min(LIGHT_TONES.length - 1, Math.max(0, Math.round(tone)));
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'load preferences failed: %{public}s', e.message ?? 'unknown');
    }
    this.prefsReady = true;
    if (this.pageVisible) {
      await this.requestCamera();
    }
  }

  private async savePrefs(): Promise<void> {
    const prefs = this.prefs;
    if (prefs === null) {
      return;
    }
    try {
      prefs.putSync(KEY_MIRROR_ON, this.mirrorOn);
      prefs.putSync(KEY_BACK_CAMERA, this.usingBack);
      prefs.putSync(KEY_AUTO_PITCH, this.autoPitch);
      prefs.putSync(KEY_LIGHT_BRIGHTNESS, this.lightBrightness);
      prefs.putSync(KEY_LIGHT_TONE, this.lightTone);
      prefs.putSync(KEY_TIP_SHOWN, this.tipWasShown);
      await prefs.flush();
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'save preferences failed: %{public}s', e.message ?? 'unknown');
    }
  }

  private subscribeGrip(): void {
    try {
      motion.on('holdingHandChanged', this.gripListener);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'holdingHand subscribe failed: %{public}s', e.message ?? 'unknown');
    }
  }

  private unsubscribeGrip(): void {
    try {
      motion.off('holdingHandChanged', this.gripListener);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'holdingHand unsubscribe failed: %{public}s', e.message ?? 'unknown');
    }
  }

  private async setupWindow(): Promise<void> {
    try {
      const win: window.Window = await window.getLastWindow(this.context());
      await win.setWindowKeepScreenOn(true);
      await win.setWindowLayoutFullScreen(true);
      await win.setWindowSystemBarProperties({
        statusBarContentColor: LIGHT_CONTENT_COLOR,
        navigationBarContentColor: LIGHT_CONTENT_COLOR
      });
      const sysAvoid: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const navAvoid: window.AvoidArea =
        win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const cutoutAvoid: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const uiContext = this.getUIContext();
      this.statusBarHeight = uiContext.px2vp(sysAvoid.topRect.height);
      this.navBarHeight = uiContext.px2vp(navAvoid.bottomRect.height);
      this.cutoutLeft = uiContext.px2vp(cutoutAvoid.leftRect.width);
      this.cutoutRight = uiContext.px2vp(cutoutAvoid.rightRect.width);
      const screen: display.Display = display.getDefaultDisplaySync();
      this.screenWidth = uiContext.px2vp(screen.width);
      this.screenHeight = uiContext.px2vp(screen.height);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'setupWindow failed: %{public}s', e.message ?? 'unknown');
    }
  }

  private async restoreWindow(): Promise<void> {
    try {
      const win: window.Window = await window.getLastWindow(this.context());
      await win.setWindowBrightness(-1);
      await win.setWindowKeepScreenOn(false);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'restoreWindow failed: %{public}s', e.message ?? 'unknown');
    }
  }

  private async setSystemBarDark(dark: boolean): Promise<void> {
    try {
      const win: window.Window = await window.getLastWindow(this.context());
      const color: string = dark ? DARK_CONTENT_COLOR : LIGHT_CONTENT_COLOR;
      await win.setWindowSystemBarProperties({
        statusBarContentColor: color,
        navigationBarContentColor: color
      });
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'setSystemBarDark failed: %{public}s', e.message ?? 'unknown');
    }
  }

  private async requestCamera(): Promise<void> {
    try {
      const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const result: PermissionRequestResult =
        await atManager.requestPermissionsFromUser(this.context(), ['ohos.permission.CAMERA']);
      if (result.authResults.length > 0 && result.authResults[0] === 0) {
        animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
          this.hasCameraPerm = true;
          this.permDenied = false;
        });
        this.startCamera();
      } else {
        this.hasCameraPerm = false;
        this.permDenied = true;
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.error(DOMAIN, TAG, 'request camera permission failed: %{public}s', e.message ?? 'unknown');
      this.permDenied = true;
    }
  }

  private async startCamera(): Promise<void> {
    if (!this.pageVisible || !this.prefsReady || !this.hasCameraPerm ||
      this.surfaceId === '' || this.cameraReady || this.starting) {
      return;
    }
    this.starting = true;
    this.cameraFailed = false;
    const generation = this.cameraGeneration;
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      const long: number = Math.max(d.width, d.height);
      const short: number = Math.min(d.width, d.height);
      await this.cameraService.start(this.context(), this.surfaceId, short / long, this.usingBack,
        (amount: number): void => {
          if (generation === this.cameraGeneration) {
            this.pitchAmount = amount;
          }
        });
      if (generation !== this.cameraGeneration) {
        return;
      }
      this.canSwitch = this.cameraService.canSwitchCamera();
      this.pitchAvailable = this.cameraService.supportsPitchCorrection();
      const actualBack = this.cameraService.isUsingBackCamera();
      if (this.usingBack !== actualBack) {
        this.usingBack = actualBack;
        this.savePrefs();
      }
      animateTo({ duration: 240, curve: Curve.EaseOut }, () => {
        this.cameraReady = true;
      });
      this.applyZoom(this.zoomRatio, false);
      this.updatePitchAnalysis();
      this.showFirstRunTip();
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.error(DOMAIN, TAG, 'camera start failed: %{public}s', e.message ?? 'unknown');
      if (generation === this.cameraGeneration) {
        this.cameraFailed = true;
      }
    } finally {
      this.starting = false;
      if (generation !== this.cameraGeneration) {
        this.startCamera();
      }
    }
  }

  private stopCamera(): Promise<void> {
    this.cameraGeneration++;
    this.cameraReady = false;
    this.pitchAvailable = false;
    this.updatePitchAnalysis();
    return this.cameraService.release();
  }

  private updatePitchAnalysis(): void {
    const enabled = this.cameraReady && this.pitchAvailable && this.autoPitch && !this.lightOn;
    this.cameraService.setPitchEnabled(enabled);
    if (!enabled) {
      this.pitchAmount = 0;
    }
  }

  private pitchTransform(): matrix4.Matrix4Transit | undefined {
    if (this.pitchAmount === 0 || this.previewHeightPx <= 0) {
      return undefined;
    }

    // w 随纵坐标变化。向上仰视时下半部相对收窄，等比放大覆盖画面边缘。
    const perspectiveY = 2 * this.pitchAmount / this.previewHeightPx;
    const overscan = 1 + Math.abs(this.pitchAmount);
    return matrix4.init([
      overscan, 0, 0, 0,
      0, overscan, 0, perspectiveY,
      0, 0, 1, 0,
      0, 0, 0, 1
    ]);
  }

  private onSurfaceReady(surfaceId: string): void {
    if (this.surfaceId !== '' && this.surfaceId !== surfaceId) {
      this.stopCamera();
    }
    this.surfaceId = surfaceId;
    this.startCamera();
  }

  private async switchCamera(): Promise<void> {
    if (!this.cameraReady || !this.canSwitch) {
      return;
    }
    this.usingBack = !this.usingBack;
    this.zoomRatio = 1;
    this.previewScale = 1;
    this.dialOpen = false;
    this.savePrefs();
    await this.stopCamera();
    this.startCamera();
  }

  private showFirstRunTip(): void {
    if (this.tipWasShown) {
      return;
    }
    this.tipVisible = true;
    this.tipWasShown = true;
    this.savePrefs();
    this.tipTimer = setTimeout(() => {
      this.tipVisible = false;
      this.tipTimer = -1;
    }, 5000);
  }

  private isZoomPresetActive(preset: number): boolean {
    return Math.abs(this.zoomRatio - preset) < 0.08;
  }

  private applyZoom(target: number, animated: boolean): void {
    if (!this.cameraReady || this.lightOn) {
      return;
    }
    const clamped: number = Math.min(Math.max(target, 1), APP_MAX_ZOOM);
    const update = (): void => {
      this.zoomRatio = clamped;
      const camMax: number = this.cameraService.getCamMaxZoom();
      if (camMax > 1) {
        this.cameraService.setCamZoom(Math.min(clamped, camMax));
        this.previewScale = Math.max(1, clamped / camMax);
      } else {
        this.previewScale = clamped;
      }
    };
    if (animated) {
      animateTo({ duration: 200, curve: Curve.EaseOut }, update);
    } else {
      update();
    }
  }

  private zoomText(): string {
    return this.zoomRatio.toFixed(1) + '×';
  }

  private toggleDial(): void {
    if (!this.cameraReady || this.lightOn) {
      return;
    }
    animateTo({ duration: 200, curve: Curve.EaseOut }, () => {
      this.dialOpen = !this.dialOpen;
    });
  }

  private dialTheta(): number {
    const width: number = this.dialWidth > 0 ? this.dialWidth : 360;
    const extent: number = Math.min(width * 0.42, 200);
    return Math.asin(Math.min(1, extent / DIAL_RADIUS));
  }

  private dialAngleFor(logZoom: number): number {
    return (logZoom - Math.log2(this.zoomRatio)) / LOG_MAX_ZOOM * (2 * this.dialTheta());
  }

  private dialTickX(angle: number, height: number): number {
    const width: number = this.dialWidth > 0 ? this.dialWidth : 360;
    return width / 2 + (DIAL_RADIUS - height / 2) * Math.sin(angle);
  }

  private dialTickY(angle: number, height: number): number {
    return DIAL_APEX_Y + (DIAL_RADIUS - height / 2) * (1 - Math.cos(angle));
  }

  private isDialLabelTick(logZoom: number): boolean {
    for (let i: number = 0; i < DIAL_LABEL_VALUES.length; i++) {
      if (Math.abs(Math.log2(DIAL_LABEL_VALUES[i]) - logZoom) < 0.02) {
        return true;
      }
    }
    return false;
  }

  private isDialMidTick(logZoom: number): boolean {
    return Math.abs(logZoom * 2 - Math.round(logZoom * 2)) < 0.01;
  }

  private dialTickHeight(logZoom: number): number {
    if (this.isDialLabelTick(logZoom)) {
      return 14;
    }
    return this.isDialMidTick(logZoom) ? 10 : 7;
  }

  private dialTickOpacity(logZoom: number): number {
    const ratio: number = Math.abs(this.dialAngleFor(logZoom)) / this.dialTheta();
    return Math.max(0.32, 1 - ratio * 0.55);
  }

  private visibleDialTicks(): number[] {
    const ticks: number[] = [];
    const current: number = Math.log2(this.zoomRatio);
    const halfVisible: number = LOG_MAX_ZOOM / 2;
    for (let index: number = 0; index <= 33; index++) {
      const logZoom: number = index * 0.1;
      if (Math.abs(logZoom - current) <= halfVisible) {
        ticks.push(logZoom);
      }
    }
    if (Math.abs(LOG_MAX_ZOOM - current) <= halfVisible) {
      ticks.push(LOG_MAX_ZOOM);
    }
    return ticks;
  }

  private visibleDialLabels(): number[] {
    const labels: number[] = [];
    const theta: number = this.dialTheta();
    for (let i: number = 0; i < DIAL_LABEL_VALUES.length; i++) {
      const angle: number = this.dialAngleFor(Math.log2(DIAL_LABEL_VALUES[i]));
      if (Math.abs(angle) <= theta * 0.94) {
        labels.push(DIAL_LABEL_VALUES[i]);
      }
    }
    return labels;
  }

  private dialLabelX(value: number): number {
    const width: number = this.dialWidth > 0 ? this.dialWidth : 360;
    return width / 2 + DIAL_RADIUS * Math.sin(this.dialAngleFor(Math.log2(value)));
  }

  private dialLabelY(value: number): number {
    return DIAL_APEX_Y + DIAL_RADIUS * (1 - Math.cos(this.dialAngleFor(Math.log2(value)))) + 26;
  }

  private dialLabelColor(value: number): string {
    return Math.abs(Math.log2(value) - Math.log2(this.zoomRatio)) < 0.08 ? '#F2FFFFFF' : '#D9FFFFFF';
  }

  private async enterLight(): Promise<void> {
    animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
      this.lightOn = true;
      this.dialOpen = false;
    });
    this.updatePitchAnalysis();
    this.setSystemBarDark(true);
    try {
      const win: window.Window = await window.getLastWindow(this.context());
      await win.setWindowBrightness(this.lightBrightness);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'enterLight failed: %{public}s', e.message ?? 'unknown');
    }
  }

  private async exitLight(): Promise<void> {
    animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
      this.lightOn = false;
    });
    this.updatePitchAnalysis();
    this.savePrefs();
    this.setSystemBarDark(false);
    try {
      const win: window.Window = await window.getLastWindow(this.context());
      await win.setWindowBrightness(-1);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'exitLight failed: %{public}s', e.message ?? 'unknown');
    }
  }

  private setLightBrightness(level: number): void {
    this.lightBrightness = Math.min(1, Math.max(0.05, level));
    if (!this.lightOn) {
      return;
    }
    const winPromise: Promise<window.Window> = window.getLastWindow(this.context());
    winPromise.then((win: window.Window): Promise<void> => {
      return win.setWindowBrightness(this.lightBrightness);
    }).catch((err: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'set brightness failed: %{public}s', err.message ?? 'unknown');
    });
  }

  @Builder
  PreviewAction(label: () => string, selected: () => boolean, action: () => void) {
    Stack() {
      Text(label())
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
    }
    .height(42)
    .padding({ left: 14, right: 14 })
    .borderRadius(21)
    .systemMaterial(this.materialSupported ? ICON_BUTTON_MATERIAL : undefined)
    .backgroundColor(selected() ? '#4DFFFFFF' : '#66000000')
    .onClick(action)
    .accessibilityText(label())
  }

  @Builder
  PreviewControls() {
    Row({ space: 8 }) {
      if (!this.usingBack) {
        this.PreviewAction(() => this.mirrorOn ? '镜像开' : '镜像关', () => this.mirrorOn, () => {
          this.mirrorOn = !this.mirrorOn;
          this.savePrefs();
        })
        if (this.pitchAvailable) {
          this.PreviewAction(() => this.autoPitch ? '俯仰矫正开' : '俯仰矫正关', () => this.autoPitch, () => {
            this.autoPitch = !this.autoPitch;
            this.updatePitchAnalysis();
            this.savePrefs();
          })
        }
      }
      if (this.canSwitch) {
        this.PreviewAction(() => this.usingBack ? '切到前摄' : '切到后摄', () => false, () => {
          this.switchCamera();
        })
      }
    }
    .position({ x: '50%', y: this.statusBarHeight + 12 })
    .translate({ x: '-50%' })
  }

  @Builder
  ZoomPill(preset: number) {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width('100%')
        .height('100%')
        .borderRadius(15)
        .backgroundColor('#F2FFFFFF')
        .opacity(this.isZoomPresetActive(preset) ? 1 : 0)
        .animation({ duration: 180, curve: Curve.EaseOut })
      Text(preset.toString() + '×')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.isZoomPresetActive(preset) ? '#1A1A1A' : '#F2FFFFFF')
        .animation({ duration: 180, curve: Curve.EaseOut })
    }
    .width(40)
    .height(30)
    .borderRadius(15)
    .systemMaterial(this.materialSupported ? PILL_MATERIAL : undefined)
    .backgroundColor(this.materialSupported ? '#26000000' : '#1FFFFFFF')
    .onClick(() => {
      this.applyZoom(preset, true);
    })
    .accessibilityText((preset.toString()) + '倍变焦')
  }

  @Builder
  DialTick(logZoom: number) {
    Rect()
      .width(1.5)
      .height(this.dialTickHeight(logZoom))
      .fill('#FFFFFF')
      .opacity(this.dialTickOpacity(logZoom))
      .position({
        x: this.dialTickX(this.dialAngleFor(logZoom), this.dialTickHeight(logZoom)) - 0.75,
        y: this.dialTickY(this.dialAngleFor(logZoom), this.dialTickHeight(logZoom)) -
          this.dialTickHeight(logZoom) / 2
      })
      .rotate({ angle: this.dialAngleFor(logZoom) * 180 / Math.PI })
  }

  @Builder
  DialLabel(value: number) {
    Text(value.toString() + '×')
      .fontSize(12)
      .fontWeight(Math.abs(Math.log2(value) - Math.log2(this.zoomRatio)) < 0.08
        ? FontWeight.Medium : FontWeight.Regular)
      .fontColor(this.dialLabelColor(value))
      .position({ x: this.dialLabelX(value), y: this.dialLabelY(value) })
      .translate({ x: '-50%', y: '-50%' })
  }

  @Builder
  ZoomDial() {
    Column() {
      Text(this.zoomText())
        .fontSize(34)
        .fontWeight(FontWeight.Lighter)
        .fontColor('#F2FFFFFF')
        .width('100%')
        .height(44)
        .textAlign(TextAlign.Center)
      Stack() {
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 180,
            colors: [['#00000000', 0], ['#59000000', 0.55], ['#8C000000', 1]]
          })
        ForEach(this.visibleDialTicks(), (logZoom: number) => {
          this.DialTick(logZoom)
        }, (logZoom: number) => 'tick' + logZoom.toFixed(2))
        ForEach(this.visibleDialLabels(), (value: number) => {
          this.DialLabel(value)
        }, (value: number) => 'label' + value.toString())
        Rect()
          .width(2)
          .height(16)
          .fill('#FF453A')
          .position({ x: this.dialWidth / 2 - 1, y: DIAL_APEX_Y - 16 })
        Circle()
          .width(6)
          .height(6)
          .fill('#FFFFFF')
          .position({ x: this.dialWidth / 2 - 3, y: DIAL_APEX_Y - 3 })
      }
      .width('100%')
      .height(124)
      .clip(true)
      .onAreaChange((oldValue: Area, newValue: Area) => {
        const width: number = parseFloat(newValue.width.toString());
        if (width > 0 && Math.abs(width - this.dialWidth) > 0.5) {
          this.dialWidth = width;
        }
      })
    }
    .width('100%')
    .height(168)
    .margin({ bottom: this.navBarHeight + 86 })
    .gesture(GestureGroup(GestureMode.Exclusive,
      PanGesture({ direction: PanDirection.Horizontal, distance: 4 })
        .onActionStart(() => {
          this.dialBaseZoom = this.zoomRatio;
        })
        .onActionUpdate((event: GestureEvent) => {
          const target: number = Math.pow(2, Math.log2(this.dialBaseZoom) + event.offsetX / 90);
          this.applyZoom(target, false);
        }),
      TapGesture({ count: 1 }).onAction(() => {
        this.toggleDial();
      })
    ))
    .transition(TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut }))
  }

  @Builder
  SideZoom() {
    Column({ space: 2 }) {
      Text(this.zoomText())
        .fontSize(10)
        .fontColor('#D9FFFFFF')
      Slider({
        value: this.zoomRatio,
        min: 1,
        max: APP_MAX_ZOOM,
        step: 0.1,
        direction: Axis.Vertical,
        reverse: true,
        style: SliderStyle.OutSet
      })
        .width(26)
        .height(140)
        .trackThickness(3)
        .blockSize({ width: 14, height: 14 })
        .selectedColor('#F2FFFFFF')
        .trackColor('#40FFFFFF')
        .blockColor('#FFFFFF')
        .onChange((value: number, mode: SliderChangeMode) => {
          this.applyZoom(value, false);
        })
    }
    .width(46)
    .height(176)
    .padding({ top: 10, bottom: 10, left: 4, right: 4 })
    .borderRadius(23)
    .systemMaterial(this.materialSupported ? ICON_BUTTON_MATERIAL : undefined)
    .backgroundColor(this.materialSupported ? '#33000000' : '#26FFFFFF')
    .position({
      x: this.gripOnLeft ? 12 + this.cutoutLeft :
        this.screenWidth - 46 - 12 - this.cutoutRight,
      y: this.screenHeight - this.navBarHeight - 92 - 176
    })
    .transition(TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut }))
    .accessibilityText('变焦滑条')
  }

  @Builder
  ControlDock() {
    Column() {
      Row() {
        Row({ space: 2 }) {
          ForEach(ZOOM_PRESETS, (preset: number) => {
            this.ZoomPill(preset)
          }, (preset: number) => preset.toString())
          Rect()
            .width(1)
            .height(16)
            .fill('#33FFFFFF')
            .margin({ left: 4, right: 4 })
          Stack({ alignContent: Alignment.Center }) {
            SymbolGlyph($r(this.dialOpen ? 'sys.symbol.arrow_down' : 'sys.symbol.arrow_up'))
              .fontSize(11)
              .fontColor(['#D9FFFFFF'])
          }
          .width(26)
          .height(30)
          .borderRadius(15)
          .backgroundColor(this.dialOpen ? '#24FFFFFF' : '#00000000')
          .onClick(() => {
            this.toggleDial();
          })
          .accessibilityText(this.dialOpen ? '收起变焦环' : '展开变焦环')
        }
        .padding(4)
        .backgroundColor('#14FFFFFF')
        .borderRadius(22)
        .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 8 })
          .onActionStart(() => {
            this.dialBaseZoom = this.zoomRatio;
            if (!this.dialOpen) {
              animateTo({ duration: 200, curve: Curve.EaseOut }, () => {
                this.dialOpen = true;
              });
            }
          })
          .onActionUpdate((event: GestureEvent) => {
            const target: number = Math.pow(2, Math.log2(this.dialBaseZoom) + event.offsetX / 90);
            this.applyZoom(target, false);
          }))

        Blank()

        Stack() {
          SymbolGlyph($r('sys.symbol.sun_max_fill'))
            .fontSize(19)
            .fontColor(['#F2FFFFFF'])
        }
        .width(40)
        .height(40)
        .borderRadius(20)
        .systemMaterial(this.materialSupported ? ICON_BUTTON_MATERIAL : undefined)
        .backgroundColor(this.materialSupported ? '#33000000' : '#26FFFFFF')
        .onClick(() => {
          this.enterLight();
        })
        .accessibilityText('补光')
      }
      .width('100%')
      .constraintSize({ maxWidth: 440 })
      .padding({ left: 8, right: 8, top: 8, bottom: 8 })
      .systemMaterial(this.materialSupported ? DOCK_MATERIAL : undefined)
      .backgroundColor(this.materialSupported ? '#33000000' : '#38000000')
      .backdropBlur(this.materialSupported ? 0 : 28)
      .border({ width: this.materialSupported ? 0 : 1, color: '#26FFFFFF' })
      .borderRadius(28)
      .shadow({
        radius: this.materialSupported ? 0 : 28,
        color: this.materialSupported ? '#00000000' : '#40000000',
        offsetY: this.materialSupported ? 0 : 10
      })
    }
    .width('100%')
    .padding({ left: 16 + this.cutoutLeft, right: 16 + this.cutoutRight })
    .margin({ bottom: this.navBarHeight + 14 })
    .transition(TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.EaseOut }))
  }

  @Builder
  MirrorEmblem() {
    Stack() {
      Circle()
        .width(116)
        .height(116)
        .fill('#10FFFFFF')
        .stroke('#38FFFFFF')
        .strokeWidth(1)
      Circle()
        .width(86)
        .height(86)
        .fill('#08FFFFFF')
        .stroke('#1FFFFFFF')
        .strokeWidth(1)
      Rect()
        .width(170)
        .height(30)
        .fill('#1CFFFFFF')
        .rotate({ angle: -38 })
        .translate({ x: 4, y: 34 })
        .blur(10)
      Circle()
        .width(7)
        .height(7)
        .fill('#A6FFFFFF')
        .translate({ x: 28, y: -30 })
    }
    .width(116)
    .height(116)
    .borderRadius(58)
    .clip(true)
  }

  @Builder
  PermissionOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 180,
          colors: [['#FF14171C', 0], ['#FF0A0B0E', 0.55], ['#FF050608', 1]]
        })
      Column()
        .width('100%')
        .height('100%')
        .radialGradient({
          center: ['50%', '16%'],
          radius: 560,
          colors: [['#26FFFFFF', 0], ['#00FFFFFF', 1]]
        })

      Column() {
        this.MirrorEmblem()
        Text('镜子')
          .fontSize(30)
          .fontWeight(FontWeight.Bold)
          .fontColor('#F2FFFFFF')
          .letterSpacing(1)
          .margin({ top: 22 })
        Text('前置镜头 · 即开即用')
          .fontSize(13)
          .fontColor('#73FFFFFF')
          .margin({ top: 8 })

        Row({ space: 12 }) {
          Stack() {
            SymbolGlyph($r('sys.symbol.photo_self_portrait'))
              .fontSize(20)
              .fontColor(['#E6FFFFFF'])
          }
          .width(38)
          .height(38)
          .borderRadius(12)
          .backgroundColor('#14FFFFFF')

          Column({ space: 3 }) {
            Text('相机权限')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#E6FFFFFF')
            Text('用于实时前置画面，仅在本机显示')
              .fontSize(11.5)
              .fontColor('#80FFFFFF')
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding(14)
        .margin({ top: 38 })
        .backgroundColor('#0DFFFFFF')
        .borderRadius(16)
        .border({ width: 1, color: '#1FFFFFFF' })

        Stack({ alignContent: Alignment.Center }) {
          Text(this.permDenied ? '重新授权' : '允许使用相机')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.materialSupported ? '#F2FFFFFF' : '#141518')
        }
        .width('100%')
        .height(48)
        .borderRadius(24)
        .systemMaterial(this.materialSupported ? PRIMARY_MATERIAL : undefined)
        .backgroundColor(this.materialSupported ? '#1AFFFFFF' : '#F2FFFFFF')
        .margin({ top: 22 })
        .onClick(() => {
          this.requestCamera();
        })
        .accessibilityText(this.permDenied ? '重新授权' : '允许使用相机')

        if (this.permDenied) {
          Text('若不再弹出授权框，请前往 设置 > 应用 > 镜子 > 权限 中开启相机')
            .fontSize(11.5)
            .fontColor('#73FFFFFF')
            .textAlign(TextAlign.Center)
            .lineHeight(18)
            .margin({ top: 14 })
        } else {
          Text('画面仅在本机处理，不会上传或保存')
            .fontSize(11.5)
            .fontColor('#59FFFFFF')
            .margin({ top: 14 })
        }
      }
      .width('100%')
      .padding({ left: 34, right: 34 })
    }
    .width('100%')
    .height('100%')
    .transition(TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.EaseOut }))
  }

  @Builder
  LoadingOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 10 }) {
        LoadingProgress()
          .width(28)
          .height(28)
          .color('#F2FFFFFF')
        Text('正在准备镜面…')
          .fontSize(12.5)
          .fontColor('#CCFFFFFF')
      }
      .padding({ left: 22, right: 22, top: 16, bottom: 16 })
      .backgroundColor('#59000000')
      .backdropBlur(20)
      .borderRadius(18)
    }
    .width('100%')
    .height('100%')
    .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut }))
  }

  @Builder
  CameraErrorOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 8 }) {
        Text('相机启动失败')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#F2FFFFFF')
        Text('请确认相机未被其他应用占用')
          .fontSize(12)
          .fontColor('#99FFFFFF')
        Stack({ alignContent: Alignment.Center }) {
          Text('重试')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.materialSupported ? '#F2FFFFFF' : '#141518')
        }
        .width(120)
        .height(40)
        .borderRadius(20)
        .systemMaterial(this.materialSupported ? PRIMARY_MATERIAL : undefined)
        .backgroundColor(this.materialSupported ? '#1AFFFFFF' : '#F2FFFFFF')
        .margin({ top: 10 })
        .onClick(() => {
          this.startCamera();
        })
        .accessibilityText('重试')
      }
      .padding({ left: 28, right: 28, top: 22, bottom: 22 })
      .backgroundColor('#59000000')
      .backdropBlur(20)
      .borderRadius(20)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  LightOverlay() {
    Column() {
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.sun_max_fill'))
          .fontSize(13)
          .fontColor(['#8C000000'])
        Text('补光模式')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#8C000000')
      }
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .backgroundColor('#0F000000')
      .borderRadius(14)
      .margin({ top: this.statusBarHeight + 16 })

      Blank()

      Row({ space: 8 }) {
        ForEach(LIGHT_TONES, (tone: LightTone, index: number) => {
          Text(tone.name)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.lightTone === index ? '#FFFFFF' : '#1A1A1A')
            .backgroundColor(this.lightTone === index ? '#1A1A1A' : '#14000000')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .borderRadius(18)
            .onClick(() => {
              this.lightTone = index;
              this.savePrefs();
            })
        }, (tone: LightTone) => tone.name)
      }
      .margin({ bottom: 12 })

      Row({ space: 14 }) {
        Slider({
          value: this.lightBrightness * 100,
          min: 5,
          max: 100,
          step: 5,
          style: SliderStyle.OutSet
        })
          .layoutWeight(1)
          .height(36)
          .trackThickness(2)
          .blockSize({ width: 16, height: 16 })
          .selectedColor('#1A1A1A')
          .trackColor('#14000000')
          .blockColor('#1A1A1A')
          .onChange((value: number, mode: SliderChangeMode) => {
            this.setLightBrightness(value / 100);
            if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
              this.savePrefs();
            }
          })

        Text(Math.round(this.lightBrightness * 100).toString() + '%')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#8C000000')
          .width(40)
          .textAlign(TextAlign.End)

        Stack({ alignContent: Alignment.Center }) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.checkmark'))
              .fontSize(13)
              .fontColor(['#1A1A1A'])
            Text('完成')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#1A1A1A')
          }
        }
        .height(40)
        .padding({ left: 14, right: 16 })
        .borderRadius(20)
        .systemMaterial(this.materialSupported ? LIGHT_DONE_MATERIAL : undefined)
        .backgroundColor(this.materialSupported ? '#26000000' : '#14000000')
        .onClick(() => {
          hilog.info(DOMAIN, TAG, 'exit light mode');
          this.exitLight();
        })
        .accessibilityText('完成补光')
      }
      .width('100%')
      .padding({ left: 22 + this.cutoutLeft, right: 22 + this.cutoutRight })
      .margin({ bottom: this.navBarHeight + 22 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LIGHT_TONES[this.lightTone].tint)
    .transition(TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.EaseOut }))
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Stack() {
        Stack() {
          XComponent({ type: XComponentType.SURFACE, controller: this.surfaceController })
            .width('100%')
            .height('100%')
            .renderFit(RenderFit.RESIZE_FILL)
            .scale({ x: this.usingBack || this.mirrorOn ? this.previewScale : -this.previewScale,
              y: this.previewScale })
        }
        .width('100%')
        .height('100%')
        .transform3D(this.pitchTransform())
      }
      .width('100%')
      .height('100%')
      .clip(true)
      .onSizeChange((_: SizeOptions, size: SizeOptions) => {
        if (typeof size.height === 'number') {
          this.previewHeightPx = this.getUIContext().vp2px(size.height);
        }
      })
      .gesture(GestureGroup(GestureMode.Parallel, PinchGesture({ fingers: 2 }).onActionStart(() => {
        this.pinchBaseZoom = this.zoomRatio;
      }).onActionUpdate((event: GestureEvent) => {
        this.applyZoom(this.pinchBaseZoom * event.scale, false);
      }), PanGesture({ fingers: 1, direction: PanDirection.Vertical, distance: 8 }).onActionStart(() => {
        this.panBaseZoom = this.zoomRatio;
      }).onActionUpdate((event: GestureEvent) => {
        this.applyZoom(this.panBaseZoom * (1 - event.offsetY / 280), false);
      }), TapGesture({ count: 2 }).onAction(() => {
        this.applyZoom(this.zoomRatio < 1.5 ? 2 : 1, true);
      })))

      Column() {
        Row()
          .width('100%')
          .height(this.statusBarHeight + 96)
          .linearGradient({
            angle: 180,
            colors: [['#99000000', 0], ['#00000000', 1]]
          })
        Blank()
        Row()
          .width('100%')
          .height(this.navBarHeight + 210)
          .linearGradient({
            angle: 180,
            colors: [['#00000000', 0], ['#B3000000', 1]]
          })
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.Transparent)

      if (this.cameraReady && !this.lightOn) {
        this.PreviewControls()
      }

      if (this.cameraReady && this.zoomRatio > 1.04 && !this.lightOn && !this.dialOpen) {
        Text(this.zoomRatio.toFixed(1) + '×')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#F2FFFFFF')
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .backgroundColor('#66000000')
          .backdropBlur(16)
          .borderRadius(14)
          .position({ x: '50%', y: this.statusBarHeight + 62 })
          .translate({ x: '-50%' })
          .transition(TransitionEffect.OPACITY.animation({ duration: 160, curve: Curve.EaseOut }))
      }

      if (this.cameraReady && !this.lightOn) {
        this.ControlDock()
      }

      if (this.cameraReady && !this.lightOn && !this.dialOpen) {
        this.SideZoom()
      }

      if (this.cameraReady && !this.lightOn && this.dialOpen) {
        this.ZoomDial()
      }

      if (this.tipVisible && this.cameraReady && !this.lightOn && !this.dialOpen) {
        Text('双指或上下滑动变焦 · 双击切换 1× / 2×')
          .fontSize(12)
          .fontColor('#F2FFFFFF')
          .backgroundColor('#66000000')
          .borderRadius(14)
          .padding({ left: 12, right: 12, top: 7, bottom: 7 })
          .position({ x: '50%', y: this.screenHeight - this.navBarHeight - 110 })
          .translate({ x: '-50%' })
          .hitTestBehavior(HitTestMode.None)
      }

      if (this.hasCameraPerm && !this.cameraReady && !this.cameraFailed) {
        this.LoadingOverlay()
      }

      if (this.hasCameraPerm && !this.cameraReady && this.cameraFailed) {
        this.CameraErrorOverlay()
      }

      if (!this.hasCameraPerm) {
        this.PermissionOverlay()
      }

      if (this.lightOn) {
        this.LightOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
