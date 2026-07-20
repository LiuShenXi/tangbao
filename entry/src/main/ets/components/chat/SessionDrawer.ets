import { promptAction } from '@kit.ArkUI';
import { drawerSessionSections, DrawerSessionRow, DrawerSessionSection } from '../../application/chat/ChatUiContracts';
import { LIGHT_PALETTE, TangbaoPalette, TangbaoTokens, scaledTextSize } from '../../design/DesignTokens';
import { ChatSession } from '../../domain/chat/ChatEntities';

/** A local-history drawer. Destructive management is unavailable while streaming. */
@Component
export struct SessionDrawer {
  @Link visible: boolean;
  @Prop sessions: Array<ChatSession> = [];
  @Prop currentSessionId: string = '';
  @Prop palette: TangbaoPalette = LIGHT_PALETTE;
  @Prop systemFontScale: number = 1;
  @Prop managementEnabled: boolean = true;
  @BuilderParam onNew: () => void = this.noopNew;
  @BuilderParam onOpen: (sessionId: string) => void = this.noopOpen;
  @BuilderParam onRename: (sessionId: string, title: string) => void = this.noopRename;
  @BuilderParam onDelete: (sessionId: string) => void = this.noopDelete;
  @BuilderParam onSettings: () => void = this.noopSettings;
  @State searchQuery: string = '';
  @State managingSessionId: string = '';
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

  private sections(): Array<DrawerSessionSection> {
    return drawerSessionSections(this.sessions, this.currentSessionId, this.searchQuery, Date.now());
  }

  /** ArkUI applies the system fp scale; do not multiply the linked scale a second time. */
  private textSize(baseSize: number): number {
    return scaledTextSize(baseSize, 1);
  }

  @Builder
  private controlGlyph(glyph: string, baseSize: number, color: string): void {
    Row() {
      Text(glyph)
        .width(24)
        .height(24)
        .lineHeight(24)
        .textAlign(TextAlign.Center)
        .fontSize(this.textSize(baseSize))
        .fontColor(color)
        .maxFontScale(1.2)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
  }

  private beginRename(row: DrawerSessionRow): void {
    if (!this.managementEnabled) {
      return;
    }
    this.renamingSessionId = row.id;
    this.renameDraft = row.title;
  }

  private completeRename(): void {
    if (!this.managementEnabled) {
      this.renamingSessionId = '';
      this.renameDraft = '';
      this.managingSessionId = '';
      return;
    }
    const title = this.renameDraft.trim();
    if (this.renamingSessionId.length > 0 && title.length > 0) {
      this.onRename(this.renamingSessionId, title);
    }
    this.renamingSessionId = '';
    this.renameDraft = '';
    this.managingSessionId = '';
  }

  private async confirmDelete(row: DrawerSessionRow): Promise<void> {
    if (!this.managementEnabled) {
      return;
    }
    try {
      const response: promptAction.ShowDialogSuccessResponse = await this.getUIContext().getPromptAction().showDialog({
        title: '删除这个会话？',
        message: '“' + row.title + '”及其本地消息和附件缓存将被删除。',
        buttons: [
          { text: '取消', color: this.palette.textSecondary },
          { text: '删除', color: this.palette.accent }
        ]
      });
      if (response.index === 1 && this.managementEnabled) {
        this.onDelete(row.id);
      }
    } catch (_) {
      // A dismissed or unavailable system dialog must not create an unhandled callback rejection.
    }
  }

  @Builder
  private sessionRow(row: DrawerSessionRow): void {
    Column({ space: TangbaoTokens.space.xs }) {
      if (this.renamingSessionId === row.id) {
        TextInput({ text: this.renameDraft, placeholder: '会话名称' })
          .height(TangbaoTokens.control.compactTouchTarget)
          .maxLength(80)
          .backgroundColor(this.palette.surfaceMuted)
          .borderRadius(TangbaoTokens.radius.chip)
          .fontSize(this.textSize(TangbaoTokens.type.label))
          .accessibilityText('重命名会话')
          .onChange((value: string): void => { this.renameDraft = value; })
        Row({ space: TangbaoTokens.space.xs }) {
          Button('保存')
            .height(40)
            .enabled(this.managementEnabled && this.renameDraft.trim().length > 0)
            .backgroundColor(this.palette.primarySoft)
            .fontColor(this.palette.primary)
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('保存会话名称')
            .onClick((): void => this.completeRename())
          Button('取消')
            .height(40)
            .backgroundColor(this.palette.surfaceMuted)
            .fontColor(this.palette.textSecondary)
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('取消重命名会话')
            .onClick((): void => { this.renamingSessionId = ''; this.renameDraft = ''; })
        }
      } else {
        Row({ space: TangbaoTokens.space.xs }) {
          if (row.selected) {
            Column()
              .width(3)
              .height(36)
              .backgroundColor(this.palette.primary)
              .borderRadius(TangbaoTokens.radius.pill)
          }
          Button() {
            Column({ space: TangbaoTokens.space.xs }) {
              Text(row.title)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .fontSize(this.textSize(TangbaoTokens.type.label))
                .fontWeight(row.selected ? FontWeight.Medium : FontWeight.Regular)
                .fontColor(this.palette.textPrimary)
                .maxFontScale(1.6)
              Text(row.updatedAtText)
                .fontSize(this.textSize(TangbaoTokens.type.caption))
                .fontColor(this.palette.textSecondary)
                .maxFontScale(1.5)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
          .layoutWeight(1)
          .constraintSize({ minHeight: 52 })
          .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm })
          .backgroundColor(Color.Transparent)
          .accessibilityText('打开会话，' + row.title + '，最近更新于' + row.updatedAtText)
          .onClick((): void => {
            this.onOpen(row.id);
            this.visible = false;
          })
          if (row.selected) {
            Button(this.managingSessionId === row.id ? '收起' : '管理')
              .height(40)
              .enabled(this.managementEnabled)
              .backgroundColor(Color.Transparent)
              .fontColor(this.palette.primary)
              .fontSize(this.textSize(TangbaoTokens.type.caption))
              .borderRadius(TangbaoTokens.radius.chip)
              .accessibilityText(this.managingSessionId === row.id ? '收起会话管理' : '管理当前会话')
              .onClick((): void => {
                this.managingSessionId = this.managingSessionId === row.id ? '' : row.id;
              })
          }
        }
        .width('100%')
        .padding({ left: row.selected ? TangbaoTokens.space.xs : TangbaoTokens.space.sm, right: TangbaoTokens.space.xs })
        .backgroundColor(row.selected ? this.palette.primarySoft : Color.Transparent)
        .borderRadius(TangbaoTokens.radius.chip)
        .alignItems(VerticalAlign.Center)
        if (this.managingSessionId === row.id) {
          Row({ space: TangbaoTokens.space.xs }) {
            Blank()
          Button('重命名')
            .height(40)
            .enabled(this.managementEnabled)
            .backgroundColor(Color.Transparent)
            .fontColor(this.palette.primary)
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .accessibilityText('重命名会话，' + row.title)
            .onClick((): void => { this.beginRename(row); })
          Button('删除')
            .height(40)
            .enabled(this.managementEnabled)
            .backgroundColor(Color.Transparent)
            .fontColor(this.palette.accent)
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .accessibilityText('删除会话，' + row.title)
            .onClick((): void => { void this.confirmDelete(row); })
          }
          .width('100%')
        }
      }
    }
    .width('100%')
  }

  @Builder
  private sessionSection(section: DrawerSessionSection): void {
    Column({ space: TangbaoTokens.space.xs }) {
      Text(section.label)
        .fontSize(this.textSize(TangbaoTokens.type.caption))
        .fontWeight(FontWeight.Medium)
        .fontColor(this.palette.textSecondary)
        .maxFontScale(1.5)
      ForEach(section.rows, (row: DrawerSessionRow): void => {
        this.sessionRow(row)
      }, (row: DrawerSessionRow): string => row.id)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private drawerFooter(): void {
    Column({ space: TangbaoTokens.space.xs }) {
      Column()
        .width('100%')
        .height(0.5)
        .backgroundColor(this.palette.outline)
      Row({ space: TangbaoTokens.space.sm }) {
        Text('糖')
          .width(32)
          .height(32)
          .textAlign(TextAlign.Center)
          .fontSize(this.textSize(TangbaoTokens.type.caption))
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette.primary)
          .backgroundColor(this.palette.primarySoft)
          .borderRadius(TangbaoTokens.radius.chip)
        Column({ space: TangbaoTokens.space.xs }) {
          Text('个人空间')
            .fontSize(this.textSize(TangbaoTokens.type.label))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.palette.textPrimary)
            .maxFontScale(1.6)
          Text('本地数据仅存此设备')
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .fontColor(this.palette.textSecondary)
            .maxFontScale(1.5)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Button() {
          this.controlGlyph('⊛', 18, this.palette.primary)
        }
          .width(TangbaoTokens.control.compactTouchTarget)
          .height(TangbaoTokens.control.compactTouchTarget)
          .padding(0)
          .backgroundColor(this.palette.surfaceMuted)
          .borderRadius(TangbaoTokens.radius.chip)
          .accessibilityText('打开设置')
          .onClick((): void => {
            this.onSettings();
            this.visible = false;
          })
      }
      .width('100%')
      .accessibilityText('个人空间，本地数据仅存此设备')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ top: TangbaoTokens.space.xs })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('rgba(0, 0, 0, 0.36)')
        .accessibilityText('关闭会话抽屉')
        .onClick((): void => { this.visible = false; })

      Column({ space: TangbaoTokens.space.sm }) {
        Row({ space: TangbaoTokens.space.sm }) {
          Text('糖包')
            .fontSize(this.textSize(TangbaoTokens.type.body))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.palette.textPrimary)
            .maxFontScale(1.6)
          .layoutWeight(1)
          Button() {
            this.controlGlyph('×', 18, this.palette.primary)
          }
            .width(TangbaoTokens.control.compactTouchTarget)
            .height(TangbaoTokens.control.compactTouchTarget)
            .padding(0)
            .backgroundColor(this.palette.surfaceMuted)
            .borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('关闭会话抽屉')
            .onClick((): void => { this.visible = false; })
        }
        .width('100%')
        .accessibilityText('糖包会话抽屉')

        Button('+ 新建对话')
          .width('100%')
          .height(TangbaoTokens.control.compactTouchTarget)
          .enabled(this.managementEnabled)
          .backgroundColor(this.palette.primary)
          .fontColor('#FFFFFF')
          .fontSize(this.textSize(TangbaoTokens.type.label))
          .borderRadius(TangbaoTokens.radius.chip)
          .accessibilityText('新建对话')
          .onClick((): void => {
            this.onNew();
            this.visible = false;
          })

        TextInput({ text: this.searchQuery, placeholder: '⌕  搜索会话' })
          .width('100%')
          .height(TangbaoTokens.control.compactTouchTarget)
          .maxLength(80)
          .backgroundColor(this.palette.surfaceMuted)
          .borderRadius(TangbaoTokens.radius.chip)
          .fontSize(this.textSize(TangbaoTokens.type.label))
          .accessibilityText('搜索会话标题')
          .onChange((value: string): void => { this.searchQuery = value; })

        if (!this.managementEnabled) {
          Text('正在生成，完成后可管理会话。')
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .fontColor(this.palette.textSecondary)
            .accessibilityText('正在生成，完成后可管理会话')
        }

        Column() {
          if (this.sections().length === 0) {
            Text(this.searchQuery.trim().length > 0 ? '没有匹配的会话' : '还没有本地会话')
              .width('100%')
              .fontSize(this.textSize(TangbaoTokens.type.label))
              .fontColor(this.palette.textSecondary)
              .padding({ top: TangbaoTokens.space.xl })
              .accessibilityText(this.searchQuery.trim().length > 0 ? '没有匹配的会话' : '还没有本地会话')
          } else {
            List({ space: TangbaoTokens.space.md }) {
              ForEach(this.sections(), (section: DrawerSessionSection): void => {
                ListItem() {
                  this.sessionSection(section)
                }
              }, (section: DrawerSessionSection): string => section.group)
            }
            .layoutWeight(1)
            .width('100%')
          }
        }
        .layoutWeight(1)
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        this.drawerFooter()
      }
      .width('86%')
      .height('100%')
      .padding(TangbaoTokens.space.lg)
      .backgroundColor(this.palette.surface)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
  }
}
