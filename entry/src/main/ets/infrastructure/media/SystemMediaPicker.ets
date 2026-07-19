import { common } from '@kit.AbilityKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { MediaStagingGateway, MediaPickerOutcome, StagedImage, SystemMediaPickerGateway } from './MediaContracts';

/**
 * API 23/24 system-picker adapter. It has no media-library or camera runtime
 * permission because it delegates access to the system picker within a
 * UIAbility context and copies every selected URI immediately into filesDir.
 */
export class SystemMediaPicker implements SystemMediaPickerGateway {
  private readonly context: common.UIAbilityContext;
  private readonly staging: MediaStagingGateway;
  private sequence = 0;

  constructor(context: common.UIAbilityContext, staging: MediaStagingGateway) {
    this.context = context;
    this.staging = staging;
  }

  async pickImages(maximumCount: number, sessionId: string): Promise<MediaPickerOutcome> {
    if (!Number.isInteger(maximumCount) || maximumCount < 1) {
      return { kind: 'cancelled', staged: [] };
    }
    try {
      const options = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = maximumCount;
      const result = await new photoAccessHelper.PhotoViewPicker().select(options);
      if (result.photoUris.length === 0) {
        return { kind: 'cancelled', staged: [] };
      }
      const staged: Array<StagedImage> = [];
      try {
        const count = Math.min(result.photoUris.length, maximumCount);
        for (let index = 0; index < count; index += 1) {
          staged.push(await this.staging.copyPickerUri(result.photoUris[index], sessionId, this.nextAttachmentId()));
        }
        return { kind: 'selected', staged: staged };
      } catch (_) {
        await removeStaged(this.staging, staged);
        return { kind: 'failed', staged: [] };
      }
    } catch (_) {
      return { kind: 'failed', staged: [] };
    }
  }

  async captureImage(sessionId: string): Promise<MediaPickerOutcome> {
    let staged: StagedImage | undefined = undefined;
    try {
      staged = await this.staging.createCameraStaging(sessionId, this.nextAttachmentId());
      const profile: cameraPicker.PickerProfile = {
        cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK,
        saveUri: this.staging.toFileUri(staged.absolutePath)
      };
      const result = await cameraPicker.pick(
        this.context,
        [cameraPicker.PickerMediaType.PHOTO],
        profile
      );
      if (
        result.resultCode === 0 && result.mediaType === cameraPicker.PickerMediaType.PHOTO &&
        result.resultUri.length > 0
      ) {
        return { kind: 'selected', staged: [staged] };
      }
      await this.staging.remove(staged.relativePath);
      // An empty result is the safe cancel mapping. A non-empty failed result
      // remains a local failure without exposing a platform error string.
      return result.resultUri.length === 0 ? { kind: 'cancelled', staged: [] } : { kind: 'failed', staged: [] };
    } catch (_) {
      if (staged !== undefined) {
        try {
          await this.staging.remove(staged.relativePath);
        } catch (_) {}
      }
      return { kind: 'failed', staged: [] };
    }
  }

  private nextAttachmentId(): string {
    this.sequence += 1;
    return 'media-' + Date.now().toString(36) + '-' + this.sequence.toString(36);
  }
}

async function removeStaged(staging: MediaStagingGateway, staged: Array<StagedImage>): Promise<void> {
  for (let index = 0; index < staged.length; index += 1) {
    try {
      await staging.remove(staged[index].relativePath);
    } catch (_) {}
  }
}
