import { TangbaoPalette, TangbaoTokens, scaledTextSize } from '../../design/DesignTokens';

/** A display-only thumbnail item; its URI is resolved by the page from a safe sandbox-relative path. */
export interface AttachmentPreviewItem {
  id: string;
  thumbnailUri: string;
  description: string;
}

/** Compact composer strip. It never receives original picker URIs or image bytes. */
@Component
export struct AttachmentStrip {
  @Prop items: Array<AttachmentPreviewItem> = [];
  @Prop palette: TangbaoPalette = {
    background: '#F7F7FB', surface: '#FFFFFF', surfaceMuted: '#EEEDF8', primary: '#7667F2',
    primarySoft: '#E8E5FF', accent: '#F06B86', textPrimary: '#202230', textSecondary: '#74788C',
    outline: '#DEDFE8', ribbon: '#B8B0FF'
  };
  @Prop systemFontScale: number = 1;
  @BuilderParam onRemove: (attachmentId: string) => void = this.noopRemove;

  @Builder
  private noopRemove(_attachmentId: string): void {}

  build() {
    if (this.items.length > 0) {
      Row({ space: TangbaoTokens.space.sm }) {
        ForEach(this.items, (item: AttachmentPreviewItem): void => {
          Stack({ alignContent: Alignment.TopEnd }) {
            Image(item.thumbnailUri)
              .width(72)
              .height(72)
              .objectFit(ImageFit.Cover)
              .borderRadius(TangbaoTokens.radius.chip)
              .accessibilityText(item.description)
            Button('×')
              .width(28)
              .height(28)
              .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
              .fontColor('#FFFFFF')
              .backgroundColor(this.palette.accent)
              .borderRadius(14)
              .accessibilityText('移除' + item.description)
              .onClick((): void => { this.onRemove(item.id); })
          }
          .width(72)
          .height(72)
        }, (item: AttachmentPreviewItem): string => item.id)
      }
      .width('100%')
    }
  }
}
