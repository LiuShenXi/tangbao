import { common, Want } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { safeLinkForOpen } from '../../application/chat/ChatUiContracts';

export type ChatToast = (message: string) => void;

/** Keeps platform clipboard/browser calls outside rendering components and validates every link first. */
export class ChatPlatformAdapter {
  private readonly context: common.UIAbilityContext;
  private readonly toast: ChatToast;

  constructor(context: common.UIAbilityContext, toast: ChatToast) {
    this.context = context;
    this.toast = toast;
  }

  copy(text: string): void {
    if (text.length === 0) {
      return;
    }
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      this.toast('已复制');
    }).catch((): void => {
      this.toast('暂时无法复制，请重试。');
    });
  }

  openLink(rawUrl: string): void {
    const url = safeLinkForOpen(rawUrl);
    if (url === undefined) {
      this.toast('链接地址无效，未打开。');
      return;
    }
    const want: Want = {
      action: 'ohos.want.action.viewData',
      uri: url
    };
    this.context.startAbility(want).catch((): void => {
      this.toast('暂时无法打开链接。');
    });
  }
}
