import { camera } from '@kit.CameraKit';
import { faceDetector } from '@kit.CoreVisionKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0201;
const TAG: string = 'FacePitchAnalyzer';
const SAMPLE_INTERVAL_MS: number = 160;
const RESULT_TIMEOUT_MS: number = 700;

function correctionForFace(face: faceDetector.Face | undefined): number {
  if (face === undefined || !Number.isFinite(face.probability) || face.probability < 0.75) {
    return 0;
  }

  const pitch = face.pose.pitch;
  const yaw = face.pose.yaw;
  const roll = face.pose.roll;
  if (!Number.isFinite(pitch) || !Number.isFinite(yaw) || !Number.isFinite(roll) || Math.abs(pitch) > 55) {
    return 0;
  }

  const pitchAmount = Math.min(1, Math.max(0, (Math.abs(pitch) - 4) / 30));
  const yawWeight = Math.min(1, Math.max(0, (45 - Math.abs(yaw)) / 20));
  const rollWeight = Math.min(1, Math.max(0, (35 - Math.abs(roll)) / 15));
  return Math.sign(pitch) * 0.14 * pitchAmount * yawWeight * rollWeight;
}

export class FacePitchAnalyzer {
  private readonly receiver: image.ImageReceiver;
  private readonly sourceFormat: image.PixelMapFormat;
  private readonly onCorrection: (amount: number) => void;
  private reading: Promise<void> | null = null;
  private detecting: Promise<void> | null = null;
  private closed: boolean = false;
  private detectorReady: boolean = false;
  private listening: boolean = false;
  private enabled: boolean = false;
  private revision: number = 0;
  private rotation: number = 0;
  private nextSample: number = 0;
  private correction: number = 0;
  private expiryTimer: number = -1;
  private loggedError: boolean = false;

  constructor(profile: camera.Profile, onCorrection: (amount: number) => void) {
    this.receiver = image.createImageReceiver(profile.size, image.ImageFormat.JPEG, 3);
    this.sourceFormat = profile.format === camera.CameraFormat.CAMERA_FORMAT_RGBA_8888 ?
      image.PixelMapFormat.RGBA_8888 : image.PixelMapFormat.NV21;
    this.onCorrection = onCorrection;
  }

  async prepare(): Promise<string> {
    this.detectorReady = await faceDetector.init();
    if (!this.detectorReady) {
      throw new Error('face detector is unavailable');
    }
    return this.receiver.getReceivingSurfaceId();
  }

  start(rotation: number): void {
    this.rotation = rotation;
    this.receiver.on('imageArrival', this.onImageArrival);
    this.listening = true;
  }

  setEnabled(enabled: boolean): void {
    if (this.enabled === enabled) {
      return;
    }
    this.enabled = enabled;
    this.revision++;
    this.nextSample = 0;
    this.clearExpiry();
    this.correction = 0;
    this.onCorrection(0);
  }

  private readonly onImageArrival = (): void => {
    if (!this.closed && this.reading === null) {
      this.reading = this.readFrame().finally(() => {
        this.reading = null;
      });
    }
  };

  private async readFrame(): Promise<void> {
    let frame: image.Image | undefined;
    try {
      frame = await this.receiver.readLatestImage();
      const now = Date.now();
      if (!this.enabled || this.closed || this.detecting !== null || now < this.nextSample) {
        return;
      }
      this.nextSample = now + SAMPLE_INTERVAL_MS;
      const revision = this.revision;
      const pixels = await this.createPixelMap(frame);
      this.detecting = this.detect(pixels, revision).finally(() => {
        this.detecting = null;
      });
    } catch (err) {
      this.logError(err as BusinessError);
    } finally {
      if (frame !== undefined) {
        try {
          await frame.release();
        } catch (err) {
          this.logError(err as BusinessError);
        }
      }
    }
  }

  private async createPixelMap(frame: image.Image): Promise<image.PixelMap> {
    const component = await frame.getComponent(image.ComponentType.JPEG);
    const size = frame.size;
    const rgba = this.sourceFormat === image.PixelMapFormat.RGBA_8888;
    const rows = rgba ? size.height : size.height * 3 / 2;
    const rowBytes = rgba ? size.width * 4 : size.width;
    const stride = Math.max(component.rowStride, rowBytes);
    const length = rowBytes * rows;
    if (component.byteBuffer.byteLength < (rows - 1) * stride + rowBytes) {
      throw new Error('incomplete preview buffer');
    }

    let buffer = component.byteBuffer;
    if (stride !== rowBytes) {
      const packedBuffer = new ArrayBuffer(length);
      const packed = new Uint8Array(packedBuffer);
      for (let row = 0; row < rows; row++) {
        const source = new Uint8Array(buffer, row * stride, rowBytes);
        packed.set(source, row * rowBytes);
      }
      buffer = packedBuffer;
    } else if (buffer.byteLength !== length) {
      buffer = buffer.slice(0, length);
    }

    return image.createPixelMap(buffer, {
      size: { width: size.width, height: size.height },
      srcPixelFormat: this.sourceFormat,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      editable: true
    });
  }

  private async detect(pixels: image.PixelMap, revision: number): Promise<void> {
    try {
      if (!this.closed && this.enabled && revision === this.revision) {
        if (this.rotation !== 0) {
          await pixels.rotate(this.rotation);
        }
        const faces = await faceDetector.detect({ pixelMap: pixels });
        if (!this.closed && this.enabled && revision === this.revision) {
          this.publish(correctionForFace(faces[0]));
        }
      }
    } catch (err) {
      this.logError(err as BusinessError);
    } finally {
      try {
        await pixels.release();
      } catch (err) {
        this.logError(err as BusinessError);
      }
    }
  }

  private publish(target: number): void {
    this.correction += (target - this.correction) * (target === 0 ? 0.5 : 0.38);
    if (Math.abs(this.correction) < 0.001) {
      this.correction = 0;
    }
    this.onCorrection(this.correction);
    this.clearExpiry();
    if (this.correction !== 0) {
      this.expiryTimer = setTimeout(() => {
        this.expiryTimer = -1;
        this.correction = 0;
        this.onCorrection(0);
      }, RESULT_TIMEOUT_MS);
    }
  }

  private clearExpiry(): void {
    if (this.expiryTimer !== -1) {
      clearTimeout(this.expiryTimer);
      this.expiryTimer = -1;
    }
  }

  private logError(error: BusinessError): void {
    if (!this.closed && !this.loggedError) {
      this.loggedError = true;
      hilog.warn(DOMAIN, TAG, 'face sampling failed: %{public}s', error.message ?? 'unknown');
    }
  }

  async release(): Promise<void> {
    this.closed = true;
    this.clearExpiry();
    try {
      if (this.listening) {
        this.receiver.off('imageArrival', this.onImageArrival);
      }
    } finally {
      await this.reading;
      await this.detecting;
      try {
        await this.receiver.release();
      } finally {
        if (this.detectorReady) {
          await faceDetector.release();
        }
      }
    }
  }
}
