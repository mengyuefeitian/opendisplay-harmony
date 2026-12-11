// Offline tests for the legal-document markdown parser.
//
// Runs against the REAL parser compiled out of
// harmony/entry/src/main/ets/common/Markdown.ets (see tests/run.sh), and against
// the REAL documents shipped in resources/rawfile/legal/.
//
// The point of the document half is a syntax gate: the parser understands five
// constructs (heading, paragraph, bullet, rule, bold). Anything else — a table,
// a link, a stray ** — would render as raw punctuation on the device, where
// nobody looks until a reviewer does. Here it fails the build instead.
'use strict';

const fs = require('fs');
const path = require('path');

const build = process.env.OD_TS_BUILD;
const root = process.env.OD_ROOT;
if (!build || !root) {
  console.error('OD_TS_BUILD / OD_ROOT not set');
  process.exit(2);
}

const M = require(path.join(build, 'Markdown.js'));
const { MdParser, K_H1, K_H2, K_H3, K_P, K_LI, K_HR } = M;

const LEGAL = path.join(root, 'harmony/entry/src/main/resources/rawfile/legal');
const DOCS = ['privacy_zh', 'privacy_en', 'terms_zh', 'terms_en'];

let pass = 0;
let fail = 0;

function ok(name, cond, detail) {
  if (cond) {
    pass++;
    return;
  }
  fail++;
  console.error(`FAIL  ${name}${detail === undefined ? '' : `  (${detail})`}`);
}

function count(blocks, kind) {
  return blocks.filter((b) => b.kind === kind).length;
}

function plain(blocks) {
  return blocks.map((b) => b.plain()).join('\n');
}

// ---------------------------------------------------------------- syntax units

{
  const blocks = MdParser.parse('# T\n\n## S\n\n### s\n\npara\n\n- a\n- b\n\n---\n');
  ok('unit: 顺序与类型', JSON.stringify(blocks.map((b) => b.kind)) ===
    JSON.stringify([K_H1, K_H2, K_H3, K_P, K_LI, K_LI, K_HR]));
  ok('unit: 标题文本去掉标记', blocks[0].plain() === 'T' && blocks[1].plain() === 'S');
  ok('unit: 列表项去掉连字符', blocks[4].plain() === 'a' && blocks[5].plain() === 'b');
}

{
  const spans = MdParser.parse('a **bold** c')[0].spans;
  ok('unit: 粗体拆三段', spans.length === 3, JSON.stringify(spans.map((s) => s.text)));
  ok('unit: 只有中间段加粗', spans[0].bold === false && spans[1].bold === true &&
    spans[2].bold === false);
  ok('unit: 粗体文本正确', spans[1].text === 'bold');
}

{
  const blocks = MdParser.parse('line1\nline2');
  ok('unit: 续行并入同一段', blocks.length === 1 && blocks[0].kind === K_P);
  ok('unit: 续行拼接无标记残留', blocks[0].plain() === 'line1line2');
}

{
  ok('unit: 空输入无块', MdParser.parse('').length === 0);
  ok('unit: 纯空白无块', MdParser.parse('\n\n   \n').length === 0);
}

{
  // 段落紧贴标题时必须先被冲刷，否则标题文字会粘进上一段。
  const blocks = MdParser.parse('para\n## H\n');
  ok('unit: 标题前冲刷段落', blocks.length === 2 && blocks[1].kind === K_H2);
}

// --------------------------------------------------------------- real payload

for (const name of DOCS) {
  const file = path.join(LEGAL, `${name}.md`);
  if (!fs.existsSync(file)) {
    ok(`${name}: 文件存在`, false, file);
    continue;
  }
  const md = fs.readFileSync(file, 'utf8');
  const blocks = MdParser.parse(md);

  ok(`${name}: 解析出内容`, blocks.length >= 20, `${blocks.length} blocks`);
  ok(`${name}: 首块是标题`, blocks[0].kind === K_H1);
  ok(`${name}: 有多个二级标题`, count(blocks, K_H2) >= 8, `${count(blocks, K_H2)}`);
  // 隐私政策把"本地处理的信息"和"权限"做成了三级小节；用户协议只有二级
  // 标题加列表，不要求它有不存在的层级。
  const wantH3 = name.startsWith('privacy') ? 3 : 0;
  ok(`${name}: 三级标题数量`, count(blocks, K_H3) >= wantH3, `${count(blocks, K_H3)}`);
  ok(`${name}: 有列表项`, count(blocks, K_LI) >= 5, `${count(blocks, K_LI)}`);

  // ForEach 的 key 必须唯一，否则 ArkUI 复用节点会串行。
  const keys = blocks.map((b) => b.key);
  ok(`${name}: key 唯一`, new Set(keys).size === keys.length);

  const text = plain(blocks);
  ok(`${name}: 无未解析的 **`, !text.includes('**'));
  ok(`${name}: 无表格语法`, !text.includes('|'));
  ok(`${name}: 无链接语法`, !text.includes('](') && !text.includes('!['));
  ok(`${name}: 无残留的 # 标记`, !/(^|\n)#/.test(text));

  // 每块都必须有可读文本，除了分隔线。
  const empty = blocks.filter((b) => b.kind !== K_HR && b.plain().length === 0);
  ok(`${name}: 无空块`, empty.length === 0, `${empty.length} empty`);
}

// 关键条款必须在正文里，否则等于换了内容却没人发现。
{
  const privacy = plain(MdParser.parse(
    fs.readFileSync(path.join(LEGAL, 'privacy_zh.md'), 'utf8')));
  for (const must of ['mengyuefeitian@live.cn', 'xiaoanhome925', '安卫宁',
    '不会上传', 'ohos.permission.INTERNET', '未成年人']) {
    ok(`privacy_zh: 含「${must}」`, privacy.includes(must));
  }
}

{
  const terms = plain(MdParser.parse(
    fs.readFileSync(path.join(LEGAL, 'terms_zh.md'), 'utf8')));
  for (const must of ['GPL-3.0', '免责', '中华人民共和国法律', 'mengyuefeitian@live.cn']) {
    ok(`terms_zh: 含「${must}」`, terms.includes(must));
  }
}

console.log(`\nmarkdown: ${pass} passed, ${fail} failed`);
process.exit(fail === 0 ? 0 : 1);
