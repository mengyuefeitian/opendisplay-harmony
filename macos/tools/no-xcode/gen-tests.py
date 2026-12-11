#!/usr/bin/env python3
"""本地开发专用：扫描 MacTests/*.swift，生成测试清单 ODGeneratedTests.all。

真 XCTest 靠运行时反射发现 test* 方法；命令行工具链没有 XCTest，只能静态生成。
不参与上游提交（见 macos/.git/info/exclude）。

用法：gen-tests.py <MacTests 目录> <输出 .swift 路径>
"""
import re
import sys
from pathlib import Path

CLASS_RE = re.compile(r'^\s*(?:@\w+\s+)*(?:final\s+)?class\s+([A-Za-z_]\w*)\s*:\s*XCTestCase\b', re.M)
FUNC_RE = re.compile(r'^\s*func\s+(test\w*)\s*\(\s*\)\s*(throws)?', re.M)

def scan(path: Path):
    text = path.read_text(encoding='utf-8')
    out = []
    matches = list(CLASS_RE.finditer(text))
    for i, m in enumerate(matches):
        cls = m.group(1)
        body_start = m.end()
        body_end = matches[i + 1].start() if i + 1 < len(matches) else len(text)
        body = text[body_start:body_end]
        for fm in FUNC_RE.finditer(body):
            out.append((cls, fm.group(1), bool(fm.group(2))))
    return out

def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    tests_dir, output = Path(sys.argv[1]), Path(sys.argv[2])
    suites = []
    for path in sorted(tests_dir.glob('*.swift')):
        suites.extend(scan(path))
    if not suites:
        print(f'没扫到任何 XCTestCase 测试：{tests_dir}', file=sys.stderr)
        return 1

    lines = [
        '// 自动生成，不要手改（由 tools/no-xcode/gen-tests.py 产出，仅本地用）',
        'struct ODGeneratedTest {',
        '    let suite: String',
        '    let name: String',
        '    let body: () throws -> Void',
        '}',
        '',
        'enum ODGeneratedTests {',
        '    static let all: [ODGeneratedTest] = [',
    ]
    seen_classes = set()
    for cls, func, throws in suites:
        lines.append(f'        ODGeneratedTest(suite: "{cls}", name: "{func}", body: {{')
        lines.append(f'            let t = {cls}()')
        lines.append('            try t.od_setUp()')
        lines.append('            defer { try? t.od_tearDown() }')
        lines.append(f'            {"try " if throws else ""}t.{func}()')
        lines.append('        }),')
        seen_classes.add(cls)
    lines += ['    ]', '}', '']
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text('\n'.join(lines), encoding='utf-8')
    print(f'生成 {len(suites)} 个测试 / {len(seen_classes)} 个类 -> {output}')
    return 0

if __name__ == '__main__':
    sys.exit(main())
