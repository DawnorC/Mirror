import { camera } from '@kit.CameraKit';
import { display } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FacePitchAnalyzer } from './FacePitchAnalyzer';

const TAG: string = 'MirrorCamera';
const DOMAIN: number = 0x0201;

export class MirrorCameraService {
  private pending: Promise<void> = Promise.resolve();
  private cameraInput: camera.CameraInput | null = null;
  private previewOutput: camera.PreviewOutput | null = null;
  private analysisOutput: camera.PreviewOutput | null = null;
  private pitchAnalyzer: FacePitchAnalyzer | null = null;
  private photoSession: camera.PhotoSession | null = null;
  private minCamZoom: number = 1;
  private maxCamZoom: number = 1;
  private frontAvailable: boolean = false;
  private backAvailable: boolean = false;
  private activeBack: boolean = false;

  getCamMaxZoom(): number {
    return this.maxCamZoom;
  }

  canSwitchCamera(): boolean {
    return this.frontAvailable && this.backAvailable;
  }

  isUsingBackCamera(): boolean {
    return this.activeBack;
  }

  supportsPitchCorrection(): boolean {
    return this.pitchAnalyzer !== null;
  }

  setPitchEnabled(enabled: boolean): void {
    this.pitchAnalyzer?.setEnabled(enabled);
  }

  start(context: Context, surfaceId: string, screenAspect: number, preferBack: boolean,
    onCorrection: (amount: number) => void): Promise<void> {
    const operation = this.pending.then(async () => {
      try {
        await this.openCamera(context, surfaceId, screenAspect, preferBack, onCorrection);
      } catch (err) {
        await this.closeCamera();
        throw new Error((err as BusinessError).message ?? 'camera start failed');
      }
    });
    this.pending = operation.catch(() => {});
    return operation;
  }

  private async openCamera(context: Context, surfaceId: string, screenAspect: number, preferBack: boolean,
    onCorrection: (amount: number) => void): Promise<void> {
    const manager = camera.getCameraManager(context);
    const cameras = manager.getSupportedCameras();
    let front: camera.CameraDevice | undefined = undefined;
    let back: camera.CameraDevice | undefined = undefined;
    for (let i = 0; i < cameras.length; i++) {
      const device: camera.CameraDevice = cameras[i];
      if (device.cameraPosition === camera.CameraPosition.CAMERA_POSITION_FRONT && front === undefined) {
        front = device;
      }
      if (device.cameraPosition === camera.CameraPosition.CAMERA_POSITION_BACK && back === undefined) {
        back = device;
      }
    }
    this.frontAvailable = front !== undefined;
    this.backAvailable = back !== undefined;
    let target: camera.CameraDevice | undefined = preferBack ? back : front;
    if (target === undefined) {
      target = front !== undefined ? front : back;
    }
    if (target === undefined && cameras.length > 0) {
      target = cameras[0];
    }
    if (target === undefined) {
      throw new Error('no camera device found');
    }
    this.activeBack = target.cameraPosition === camera.CameraPosition.CAMERA_POSITION_BACK;

    const capability: camera.CameraOutputCapability =
      manager.getSupportedOutputCapability(target, camera.SceneMode.NORMAL_PHOTO);
    if (capability.previewProfiles.length === 0) {
      throw new Error('no preview profile supported');
    }
    const profiles = capability.previewProfiles;
    const profile = this.pickPreviewProfile(profiles, screenAspect);
    let started = false;
    if (target.cameraPosition === camera.CameraPosition.CAMERA_POSITION_FRONT) {
      const analysisProfile = this.pickAnalysisProfile(profiles);
      if (analysisProfile !== undefined) {
        try {
          this.pitchAnalyzer = new FacePitchAnalyzer(analysisProfile, onCorrection);
          const analysisSurface = await this.pitchAnalyzer.prepare();
          const displayProfiles = profiles.filter((candidate: camera.Profile): boolean =>
            candidate.size.width * candidate.size.height <= 1920 * 1080);
          const displayProfile = displayProfiles.length > 0 ?
            this.pickPreviewProfile(displayProfiles, screenAspect) : profile;
          await this.openPreview(manager, target, displayProfile, surfaceId, analysisProfile, analysisSurface);
          started = true;
        } catch (err) {
          const e = err as BusinessError;
          hilog.warn(DOMAIN, TAG, 'pitch correction unavailable: %{public}s', e.message ?? 'unknown');
          await this.closeCamera();
        }
      } else {
        const supported = profiles.map((candidate: camera.Profile): string =>
          `${candidate.size.width}x${candidate.size.height}:${candidate.format}`).join(', ');
        hilog.info(DOMAIN, TAG, 'no face analysis profile in %{public}s', supported);
      }
    }
    if (!started) {
      await this.openPreview(manager, target, profile, surfaceId);
    }

    try {
      const range = this.photoSession?.getZoomRatioRange();
      if (range !== undefined && range.length >= 2 && range[1] > range[0]) {
        this.minCamZoom = range[0];
        this.maxCamZoom = range[1];
      }
      hilog.info(DOMAIN, TAG, 'camera zoom range: %{public}f - %{public}f', this.minCamZoom, this.maxCamZoom);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'getZoomRatioRange failed: %{public}s', e.message ?? 'unknown');
    }
  }

  private async openPreview(manager: camera.CameraManager, target: camera.CameraDevice, profile: camera.Profile,
    surfaceId: string, analysisProfile?: camera.Profile, analysisSurface?: string): Promise<void> {
    hilog.info(DOMAIN, TAG, 'preview profile: %{public}d x %{public}d', profile.size.width, profile.size.height);
    this.cameraInput = manager.createCameraInput(target);
    await this.cameraInput.open();
    const preview = manager.createPreviewOutput(profile, surfaceId);
    this.previewOutput = preview;

    const session = manager.createSession<camera.PhotoSession>(camera.SceneMode.NORMAL_PHOTO);
    this.photoSession = session;
    session.beginConfig();
    session.addInput(this.cameraInput);
    session.addOutput(preview);
    if (this.pitchAnalyzer !== null && analysisProfile !== undefined && analysisSurface !== undefined) {
      const output = manager.createPreviewOutput(analysisProfile, analysisSurface);
      this.analysisOutput = output;
      if (!session.canAddOutput(output)) {
        throw new Error('camera does not support an analysis preview stream');
      }
      session.addOutput(output);
    }
    await session.commitConfig();
    try {
      const rotation = preview.getPreviewRotation();
      preview.setPreviewRotation(rotation);
      hilog.info(DOMAIN, TAG, 'display preview rotation: %{public}d', rotation);
    } catch (err) {
      const e = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'set display preview rotation failed: %{public}s', e.message ?? 'unknown');
    }
    if (this.analysisOutput !== null) {
      const rotation = this.analysisOutput.getPreviewRotation();
      const displayRotation = display.getDefaultDisplaySync().rotation;
      this.pitchAnalyzer?.start(displayRotation % 2 === 0 ? rotation : (rotation + 180) % 360);
    }
    await session.start();
  }

  setCamZoom(ratio: number): void {
    if (this.photoSession === null) {
      return;
    }
    const clamped: number = Math.min(Math.max(ratio, this.minCamZoom), this.maxCamZoom);
    try {
      this.photoSession.setZoomRatio(clamped);
    } catch {
      // 缩放属于高频手势路径，失败时保持静默，避免刷日志
    }
  }

  release(): Promise<void> {
    this.pending = this.pending.then(() => this.closeCamera());
    return this.pending;
  }

  private async closeCamera(): Promise<void> {
    try {
      if (this.photoSession !== null) {
        await this.photoSession.stop();
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'session stop failed: %{public}s', e.message ?? 'unknown');
    }
    try {
      if (this.photoSession !== null) {
        await this.photoSession.release();
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'session release failed: %{public}s', e.message ?? 'unknown');
    }
    try {
      if (this.previewOutput !== null) {
        await this.previewOutput.release();
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'preview release failed: %{public}s', e.message ?? 'unknown');
    }
    try {
      await this.analysisOutput?.release();
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'analysis output release failed: %{public}s', e.message ?? 'unknown');
    }
    try {
      await this.pitchAnalyzer?.release();
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'pitch analyzer release failed: %{public}s', e.message ?? 'unknown');
    }
    try {
      if (this.cameraInput !== null) {
        await this.cameraInput.close();
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'input close failed: %{public}s', e.message ?? 'unknown');
    }
    this.photoSession = null;
    this.previewOutput = null;
    this.analysisOutput = null;
    this.pitchAnalyzer = null;
    this.cameraInput = null;
    this.minCamZoom = 1;
    this.maxCamZoom = 1;
  }

  private pickAnalysisProfile(profiles: Array<camera.Profile>): camera.Profile | undefined {
    let best: camera.Profile | undefined;
    let bestScore = Number.MAX_VALUE;
    for (const profile of profiles) {
      const size = profile.size;
      const nv21 = profile.format === camera.CameraFormat.CAMERA_FORMAT_YUV_420_SP;
      if ((!nv21 && profile.format !== camera.CameraFormat.CAMERA_FORMAT_RGBA_8888) ||
        Math.min(size.width, size.height) < 240) {
        continue;
      }
      const bytesPerPixel = nv21 ? 1.5 : 4;
      const score = Math.abs(Math.log(size.width * size.height / (640 * 480))) + Math.log(bytesPerPixel);
      if (score < bestScore) {
        bestScore = score;
        best = profile;
      }
    }
    return best;
  }

  private pickPreviewProfile(profiles: Array<camera.Profile>, screenAspect: number): camera.Profile {
    let best: camera.Profile = profiles[0];
    let bestScore: number = Number.MAX_VALUE;
    for (let i = 0; i < profiles.length; i++) {
      const p: camera.Profile = profiles[i];
      const long: number = Math.max(p.size.width, p.size.height);
      const short: number = Math.min(p.size.width, p.size.height);
      if (long <= 0) {
        continue;
      }
      const aspectDiff: number = Math.abs(short / long - screenAspect);
      const area: number = p.size.width * p.size.height;
      const score: number = aspectDiff * 100 - area / 1000000;
      if (score < bestScore) {
        bestScore = score;
        best = p;
      }
    }
    return best;
  }
}
