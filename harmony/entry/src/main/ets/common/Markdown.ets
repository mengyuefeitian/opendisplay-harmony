/**
 * 法务文本的迷你 markdown 解析器（纯逻辑，不依赖 ArkUI）。
 *
 * 为什么自己做而不引库：这四份文档只用到标题、段落、无序列表、分隔线和
 * 行内粗体五种语法。一个范围明确的解析器可以被 tests/ 覆盖，越界写法能
 * 被测试挡住；第三方渲染器则会把"表格/图片/链接"这些没人维护的路径一起
 * 带进包里，还可能在设备上渲染出空块。
 *
 * 越界是**可检测**的：tests/markdown.test.cjs 会检查真实文档里没有残留
 * `**`、没有 `|` 表格、没有以 `#` 之外的 markdown 标记开头的行。以后谁往
 * md 里写了不支持的语法，测试会先红，而不是等审核时在设备上看到乱码。
 */

/** 一个行内片段：一段文字，是否加粗。 */
export class MdSpan {
  text: string;
  bold: boolean;

  constructor(text: string, bold: boolean) {
    this.text = text;
    this.bold = bold;
  }
}

/** 一个块级元素。kind 取值是下面导出的 K_* 常量。 */
export class MdBlock {
  kind: string;
  spans: MdSpan[];
  key: string;

  constructor(kind: string, spans: MdSpan[], key: string) {
    this.kind = kind;
    this.spans = spans;
    this.key = key;
  }

  /** 纯文本形式，供测试与无障碍朗读使用。 */
  plain(): string {
    let out: string = '';
    for (let i = 0; i < this.spans.length; i++) {
      out += this.spans[i].text;
    }
    return out;
  }
}

export const K_H1: string = 'h1';
export const K_H2: string = 'h2';
export const K_H3: string = 'h3';
export const K_P: string = 'p';
export const K_LI: string = 'li';
export const K_HR: string = 'hr';

/** 把 `**x**` 拆成普通/加粗片段。奇数下标是加粗段。 */
export function inline(text: string): MdSpan[] {
  const out: MdSpan[] = [];
  const parts: string[] = text.split('**');
  for (let i = 0; i < parts.length; i++) {
    const piece: string = parts[i];
    if (piece.length > 0) {
      out.push(new MdSpan(piece, i % 2 === 1));
    }
  }
  if (out.length === 0) {
    out.push(new MdSpan('', false));
  }
  return out;
}

export class MdParser {
  static parse(md: string): MdBlock[] {
    const blocks: MdBlock[] = [];
    const lines: string[] = md.split('\n');
    let para: string = '';
    let seq: number = 0;

    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();

      if (line.length === 0) {
        if (para.length > 0) {
          blocks.push(new MdBlock(K_P, inline(para), `p${seq++}`));
          para = '';
        }
        continue;
      }
      if (line === '---' || line === '***') {
        if (para.length > 0) {
          blocks.push(new MdBlock(K_P, inline(para), `p${seq++}`));
          para = '';
        }
        blocks.push(new MdBlock(K_HR, [new MdSpan('', false)], `r${seq++}`));
        continue;
      }
      if (line.startsWith('### ')) {
        if (para.length > 0) {
          blocks.push(new MdBlock(K_P, inline(para), `p${seq++}`));
          para = '';
        }
        blocks.push(new MdBlock(K_H3, inline(line.substring(4)), `h3_${seq++}`));
        continue;
      }
      if (line.startsWith('## ')) {
        if (para.length > 0) {
          blocks.push(new MdBlock(K_P, inline(para), `p${seq++}`));
          para = '';
        }
        blocks.push(new MdBlock(K_H2, inline(line.substring(3)), `h2_${seq++}`));
        continue;
      }
      if (line.startsWith('# ')) {
        if (para.length > 0) {
          blocks.push(new MdBlock(K_P, inline(para), `p${seq++}`));
          para = '';
        }
        blocks.push(new MdBlock(K_H1, inline(line.substring(2)), `h1_${seq++}`));
        continue;
      }
      if (line.startsWith('- ')) {
        if (para.length > 0) {
          blocks.push(new MdBlock(K_P, inline(para), `p${seq++}`));
          para = '';
        }
        blocks.push(new MdBlock(K_LI, inline(line.substring(2)), `l${seq++}`));
        continue;
      }
      // 普通行：续接当前段落。四份文档都是单行成段，不需要处理换行合并。
      para += line;
    }
    if (para.length > 0) {
      blocks.push(new MdBlock(K_P, inline(para), `p${seq++}`));
    }
    return blocks;
  }
}
