import { promptAction } from '@kit.ArkUI';
import { ChatSession } from '../../domain/chat/ChatEntities';
import { TangbaoPalette, TangbaoTokens, scaledTextSize } from '../../design/DesignTokens';

/** A local-history drawer. Destructive management is unavailable while streaming. */
@Component
export struct SessionDrawer {
  @Link visible: boolean;
  @Prop sessions: Array<ChatSession> = [];
  @Prop currentSessionId: string = '';
  @Prop palette: TangbaoPalette = {
    background: '#F7F7FB', surface: '#FFFFFF', surfaceMuted: '#EEEDF8', primary: '#7667F2',
    primarySoft: '#E8E5FF', accent: '#F06B86', textPrimary: '#202230', textSecondary: '#74788C',
    outline: '#DEDFE8', ribbon: '#B8B0FF'
  };
  @Prop systemFontScale: number = 1;
  @Prop managementEnabled: boolean = true;
  @BuilderParam onNew: () => void = this.noopNew;
  @BuilderParam onOpen: (sessionId: string) => void = this.noopOpen;
  @BuilderParam onRename: (sessionId: string, title: string) => void = this.noopRename;
  @BuilderParam onDelete: (sessionId: string) => void = this.noopDelete;
  @BuilderParam onSettings: () => void = this.noopSettings;
  @State renamingSessionId: string = '';
  @State renameDraft: string = '';

  @Builder
  private noopNew(): void {}

  @Builder
  private noopOpen(_sessionId: string): void {}

  @Builder
  private noopRename(_sessionId: string, _title: string): void {}

  @Builder
  private noopDelete(_sessionId: string): void {}

  @Builder
  private noopSettings(): void {}

  private beginRename(session: ChatSession): void {
    if (!this.managementEnabled) {
      return;
    }
    this.renamingSessionId = session.id;
    this.renameDraft = session.title;
  }

  private completeRename(): void {
    if (!this.managementEnabled) {
      this.renamingSessionId = '';
      this.renameDraft = '';
      return;
    }
    const title = this.renameDraft.trim();
    if (this.renamingSessionId.length > 0 && title.length > 0) {
      this.onRename(this.renamingSessionId, title);
    }
    this.renamingSessionId = '';
    this.renameDraft = '';
  }

  private async confirmDelete(session: ChatSession): Promise<void> {
    if (!this.managementEnabled) {
      return;
    }
    const response: promptAction.ShowDialogSuccessResponse = await this.getUIContext().getPromptAction().showDialog({
      title: '删除这个会话？',
      message: '“' + session.title + '”及其本地消息和附件缓存将被删除。',
      buttons: [
        { text: '取消', color: this.palette.textSecondary },
        { text: '删除', color: this.palette.accent }
      ]
    });
    if (response.index === 1 && this.managementEnabled) {
      this.onDelete(session.id);
    }
  }

  private sessionTime(value: number): string {
    const date = new Date(value);
    return (date.getMonth() + 1).toString() + '月' + date.getDate().toString() + '日';
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('rgba(0, 0, 0, 0.36)')
        .accessibilityText('关闭会话抽屉')
        .onClick((): void => { this.visible = false; })

      Column({ space: TangbaoTokens.space.md }) {
        Row() {
          Text('会话')
            .layoutWeight(1)
            .fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.palette.textPrimary)
          Button('关闭')
            .height(48)
            .backgroundColor(this.palette.surfaceMuted)
            .fontColor(this.palette.primary)
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
            .borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('关闭会话抽屉')
            .onClick((): void => { this.visible = false; })
        }
        .width('100%')

        Button('新建对话')
          .width('100%')
          .height(48)
          .enabled(this.managementEnabled)
          .backgroundColor(this.palette.primary)
          .fontColor('#FFFFFF')
          .borderRadius(TangbaoTokens.radius.card)
          .accessibilityText('新建对话')
          .onClick((): void => {
            this.onNew();
            this.visible = false;
          })

        if (!this.managementEnabled) {
          Text('正在生成，完成后可管理会话。')
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
            .fontColor(this.palette.textSecondary)
            .accessibilityText('正在生成，完成后可管理会话')
        }

        List({ space: TangbaoTokens.space.sm }) {
          ForEach(this.sessions, (session: ChatSession): void => {
            ListItem() {
              Column({ space: TangbaoTokens.space.xs }) {
                if (this.renamingSessionId === session.id) {
                  TextInput({ text: this.renameDraft, placeholder: '会话名称' })
                    .maxLength(80)
                    .accessibilityText('重命名会话')
                    .onChange((value: string): void => { this.renameDraft = value; })
                  Row({ space: TangbaoTokens.space.xs }) {
                    Button('保存')
                      .height(40)
                      .enabled(this.managementEnabled && this.renameDraft.trim().length > 0)
                      .backgroundColor(this.palette.primarySoft)
                      .fontColor(this.palette.primary)
                      .borderRadius(TangbaoTokens.radius.chip)
                      .accessibilityText('保存会话名称')
                      .onClick((): void => this.completeRename())
                    Button('取消')
                      .height(40)
                      .backgroundColor(this.palette.surfaceMuted)
                      .fontColor(this.palette.textSecondary)
                      .borderRadius(TangbaoTokens.radius.chip)
                      .accessibilityText('取消重命名会话')
                      .onClick((): void => { this.renamingSessionId = ''; this.renameDraft = ''; })
                  }
                } else {
                  Button(session.title)
                    .width('100%')
                    .height(48)
                    .enabled(this.managementEnabled)
                    .backgroundColor(session.id === this.currentSessionId ? this.palette.primarySoft : this.palette.surfaceMuted)
                    .fontColor(this.palette.textPrimary)
                    .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
                    .borderRadius(TangbaoTokens.radius.chip)
                    .accessibilityText('打开会话，' + session.title)
                    .onClick((): void => {
                      this.onOpen(session.id);
                      this.visible = false;
                    })
                  Row({ space: TangbaoTokens.space.xs }) {
                    Text(this.sessionTime(session.updatedAt))
                      .layoutWeight(1)
                      .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
                      .fontColor(this.palette.textSecondary)
                    Button('重命名')
                      .height(40)
                      .enabled(this.managementEnabled)
                      .backgroundColor(Color.Transparent)
                      .fontColor(this.palette.primary)
                      .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
                      .accessibilityText('重命名会话，' + session.title)
                      .onClick((): void => { this.beginRename(session); })
                    Button('删除')
                      .height(40)
                      .enabled(this.managementEnabled)
                      .backgroundColor(Color.Transparent)
                      .fontColor(this.palette.accent)
                      .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
                      .accessibilityText('删除会话，' + session.title)
                      .onClick((): void => { void this.confirmDelete(session); })
                  }
                  .width('100%')
                }
              }
              .width('100%')
              .padding(TangbaoTokens.space.sm)
              .backgroundColor(this.palette.surface)
              .borderRadius(TangbaoTokens.radius.card)
            }
          }, (session: ChatSession): string => session.id)
        }
        .layoutWeight(1)
        .width('100%')

        Button('设置')
          .width('100%')
          .height(48)
          .backgroundColor(this.palette.surfaceMuted)
          .fontColor(this.palette.primary)
          .borderRadius(TangbaoTokens.radius.card)
          .accessibilityText('打开设置')
          .onClick((): void => {
            this.onSettings();
            this.visible = false;
          })
      }
      .width('86%')
      .height('100%')
      .padding(TangbaoTokens.space.lg)
      .backgroundColor(this.palette.background)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
  }
}
