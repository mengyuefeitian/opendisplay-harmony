import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { i18n } from '@kit.LocalizationKit';
import util from '@ohos.util';
import { MdBlock, MdSpan, MdParser, K_H1, K_H2, K_H3, K_P, K_LI, K_HR } from '../common/Markdown';

/**
 * 应用内阅读法务文本。
 *
 * 为什么不是 Web 组件或外部链接：AppGallery 审核明确要求隐私政策在应用内
 * 可打开。用浏览器打开会引入"能否加载成功"这个外部依赖 —— 断网、Pages 未
 * 部署、审核员在飞行模式下复测，都会变成一次驳回。Web 组件还会拉起一个
 * 真实的浏览器内核，把纯文本页变成网络请求。这里直接读 rawfile，零网络。
 *
 * 为什么是 markdown 而不是塞进 string.json：正文两千多字且带层级，塞进资源
 * 表既不可读也没法在仓库里直接看。md 放在 resources/rawfile/legal/ 下，
 * GitHub 上能直接浏览，打版时随包编译进去，两边是同一份源。
 *
 * 解析在 common/Markdown.ets，本文件只负责画。这样解析器能被 tests/ 离线
 * 单测，不需要设备也不需要 ArkUI 运行时。
 */

const DOMAIN: number = 0xD011;
const TAG: string = 'ODLegal';

/**
 * `privacy` / `terms` 对应的正文，语言按系统语言回落：
 * 中文环境读 *_zh.md，其余读 *_en.md。日/韩暂不提供译文 —— 法律文本机翻
 * 出来的措辞差异会被审核当作文本不一致，宁可让这两地用户看英文原文。
 */
@Component
export struct MarkdownView {
  /**
   * `@Watch` 是必需的：同一处位置把 privacy 换成 terms 时，ArkUI 只更新
   * @Prop 的值，不会重新走 aboutToAppear，不监听就会一直显示上一份文本。
   */
  @Prop @Watch('onDocChanged') doc: string = '';
  /** 加载失败时给用户看的原因，正常情况下为空。 */
  @State private note: string = '';
  @State private blocks: MdBlock[] = [];

  aboutToAppear(): void {
    this.load();
  }

  onDocChanged(): void {
    this.load();
  }

  private langSuffix(): string {
    try {
      const lang: string = i18n.System.getSystemLanguage();
      if (lang.startsWith('zh')) {
        return 'zh';
      }
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'getSystemLanguage failed: %{public}s', JSON.stringify(err));
    }
    return 'en';
  }

  private load(): void {
    const context = getContext(this) as common.UIAbilityContext;
    const candidates: string[] = [
      `legal/${this.doc}_${this.langSuffix()}.md`,
      `legal/${this.doc}_zh.md`
    ];
    for (let i = 0; i < candidates.length; i++) {
      try {
        const bytes: Uint8Array = context.resourceManager.getRawFileContentSync(candidates[i]);
        const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
        this.blocks = MdParser.parse(decoder.decodeToString(bytes));
        this.note = '';
        return;
      } catch (err) {
        hilog.error(DOMAIN, TAG, 'read %{public}s failed: %{public}s',
          candidates[i], JSON.stringify(err));
      }
    }
    // 两份都读不到属于打包错误（rawfile 没进包），必须让它在设备上可见，
    // 不能静默变成一张白页。
    this.note = `Cannot read legal/${this.doc}_*.md from the bundle.`;
  }

  @Builder
  BlockBody(b: MdBlock) {
    if (b.kind === K_H1) {
      // 页面标题栏已经显示标题，正文里的 h1 会重复，占一个零高度的位。
      // 不能用 Blank：Blank 在 Column 里会吃掉剩余空间。
      Row().width('100%').height(0)
    } else if (b.kind === K_H2) {
      Text() {
        ForEach(b.spans, (s: MdSpan) => {
          Span(s.text).fontWeight(s.bold ? FontWeight.Bold : FontWeight.Medium)
        }, (s: MdSpan, idx: number) => `${b.key}_${idx}`)
      }
      .fontSize(16)
      .fontColor($r('app.color.od_text_1'))
      .lineHeight(24)
      .width('100%')
      .margin({ top: 22, bottom: 6 })
    } else if (b.kind === K_H3) {
      Text() {
        ForEach(b.spans, (s: MdSpan) => {
          Span(s.text).fontWeight(s.bold ? FontWeight.Bold : FontWeight.Medium)
        }, (s: MdSpan, idx: number) => `${b.key}_${idx}`)
      }
      .fontSize(14.5)
      .fontColor($r('app.color.od_text_1'))
      .lineHeight(22)
      .width('100%')
      .margin({ top: 14, bottom: 4 })
    } else if (b.kind === K_HR) {
      Divider()
        .color($r('app.color.od_divider'))
        .width('100%')
        .margin({ top: 22, bottom: 14 })
    } else if (b.kind === K_LI) {
      Row() {
        Text('·')
          .fontSize(15)
          .fontColor($r('app.color.od_text_3'))
          .lineHeight(23)
          .width(14)
        Text() {
          ForEach(b.spans, (s: MdSpan) => {
            Span(s.text).fontWeight(s.bold ? FontWeight.Bold : FontWeight.Normal)
          }, (s: MdSpan, idx: number) => `${b.key}_${idx}`)
        }
        .fontSize(14.5)
        .fontColor($r('app.color.od_text_2'))
        .lineHeight(23)
        .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .margin({ top: 3 })
    } else {
      Text() {
        ForEach(b.spans, (s: MdSpan) => {
          Span(s.text).fontWeight(s.bold ? FontWeight.Bold : FontWeight.Normal)
        }, (s: MdSpan, idx: number) => `${b.key}_${idx}`)
      }
      .fontSize(14.5)
      .fontColor($r('app.color.od_text_2'))
      .lineHeight(23)
      .width('100%')
      .margin({ top: 6 })
    }
  }

  build() {
    Scroll() {
      Column() {
        if (this.note.length > 0) {
          Text(this.note)
            .fontSize(13)
            .fontColor($r('app.color.od_text_3'))
            .width('100%')
            .margin({ top: 20 })
        }
        ForEach(this.blocks, (b: MdBlock) => {
          this.BlockBody(b)
        }, (b: MdBlock) => b.key)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 20, right: 20, top: 8, bottom: 48 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
  }
}
