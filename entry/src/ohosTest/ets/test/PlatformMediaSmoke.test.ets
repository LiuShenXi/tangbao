import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import abilityDelegatorRegistry from '@ohos.app.ability.abilityDelegatorRegistry';
import { describe, it } from '@ohos/hypium';
import { HarmonyImageCodec } from '../../../main/ets/infrastructure/media/HarmonyImageCodec';
import { DecodedImage } from '../../../main/ets/infrastructure/media/MediaContracts';

const PNG_WITHOUT_EXIF_BASE64: string =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

/** Native API-24 ImageKit regression for gallery screenshots without EXIF. */
export function platformMediaSmokeSuite(): void {
  describe('Tangbao platform media smoke', () => {
    it('decodes a valid PNG without EXIF orientation metadata', 0, async () => {
      const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
      const path = context.filesDir + '/tangbao-no-exif-' + Date.now().toString() + '.png';
      const helper = new util.Base64Helper();
      const file = await fileIo.open(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        await fileIo.write(file.fd, helper.decodeSync(PNG_WITHOUT_EXIF_BASE64).buffer);
      } finally {
        await fileIo.close(file);
      }
      const codec = new HarmonyImageCodec();
      let decoded: DecodedImage | undefined = undefined;
      try {
        decoded = await codec.decodeRgba(path);
        assertCondition(
          decoded.sourceDimensions.width === 1 && decoded.sourceDimensions.height === 1 && decoded.orientation === undefined,
          'A valid PNG without EXIF must decode as an unrotated image.'
        );
      } finally {
        if (decoded !== undefined) {
          await codec.release(decoded);
        }
        if (await fileIo.access(path)) {
          await fileIo.unlink(path);
        }
      }
    });
  });
}

function assertCondition(condition: boolean, message: string): void {
  if (!condition) {
    throw new Error(message);
  }
}
