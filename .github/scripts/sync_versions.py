#!/usr/bin/env python3
"""把两端最新发布的版本与直链写进 README / 首页的标记块。

数据源只有一处：GitHub Releases，而且**平台只看资产，不看 tag**：

    macOS Dev      *.dmg
    HarmonyOS HAP  *.hap

不按 tag 判断端，是因为 tag 说明不了包里装的是什么：

  * 历史上 v1.2.0 一个 release 里同时挂着 HAP 和 DMG；
  * 也可能连着十几个 Harmony-V* 才凑巧带一个 macOS 包，反之亦然。

所以这里扫**全部** release 的**全部**资产，把每个资产归到它的扩展名所属的
平台，版本号优先取资产文件名里的（文件名才是这个包真正的版本），取不到
才回落到 tag。同平台按语义版本取最大，版本相同时取后上传的那个。

Tag 命名约定（2026-12-11 起）：MacOS-V1.32.6 / Harmony-V1.3.0，
标题只写这个版本号，说明放在 release body。旧 tag（macos-1.32.6、v1.2.0）
不重命名 —— tag 是下载 URL 的一部分，改了已发布的链接和 appcast 就全废，
而 release 列表显示的是标题，不是 tag。

只改标记块内部，标记外一个字不动。没有标记就报错跳过，避免脚本把整份
文件当模板重写。
"""
import json
import os
import re
import sys
import urllib.error
import urllib.request
from urllib.parse import quote

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
REPO = os.environ.get("OD_REPO", "mengyuefeitian/opendisplay-harmony")
TOKEN = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""

# 平台定义：扩展名决定归属，patterns 依次尝试，从最具体到最通用。
PLATFORMS = {
    "mac": {
        "ext": ".dmg",
        "patterns": [
            re.compile(r"OpenDisplay-Dev-(\d+\.\d+\.\d+)"),   # OpenDisplay-Dev-1.32.6-arm64.dmg
            re.compile(r"(\d+\.\d+\.\d+)"),
        ],
    },
    "hap": {
        "ext": ".hap",
        "patterns": [
            re.compile(r"OpenDisplay-(\d+\.\d+\.\d+)-\d+"),   # OpenDisplay-1.2.0-100120-unsigned.hap
            re.compile(r"(\d+\.\d+\.\d+)"),
        ],
    },
}

# 兜底用：MacOS-V1.32.6 / macos-1.32.6 / v1.2.0 / Harmony-V1.3.0 都能取出 1.x.y。
# 资产名里的 versionCode（100120）没有点，不会被误认成版本。
TAG_VERSION = re.compile(r"(\d+\.\d+(?:\.\d+)*)")


def api(path):
    headers = {
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "opendisplay-version-sync",
    }
    if TOKEN:
        headers["Authorization"] = "Bearer " + TOKEN
    req = urllib.request.Request("https://api.github.com" + path, headers=headers)
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


def vkey(text):
    return tuple(int(p) for p in text.split("."))


def asset_version(name, patterns):
    for pat in patterns:
        m = pat.search(name)
        if m:
            return m.group(1)
    return None


def tag_version(tag):
    m = TAG_VERSION.search(tag or "")
    return m.group(1) if m else None


def pick(releases, platform):
    """扫全部 release 的全部资产，取该平台语义版本最大的那个。"""
    spec = PLATFORMS[platform]
    best = None
    for rel in releases:
        if rel.get("draft") or rel.get("prerelease"):
            continue
        tag = rel.get("tag_name") or ""
        for asset in rel.get("assets") or []:
            name = asset.get("name") or ""
            if not name.lower().endswith(spec["ext"]):
                continue
            version = asset_version(name, spec["patterns"]) or tag_version(tag)
            if not version:
                continue
            stamp = asset.get("created_at") or rel.get("created_at") or ""
            key = (vkey(version), stamp)
            if best is None or key > best["key"]:
                best = {"key": key, "version": version, "tag": tag, "asset": name}
    if best is None:
        return None
    best["url"] = "https://github.com/%s/releases/download/%s/%s" % (
        REPO, best["tag"], quote(best["asset"]))
    return best


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def replace_block(path, start, end, body, indent=""):
    text = read(path)
    pattern = re.compile(re.escape(start) + r".*?" + re.escape(end), re.S)
    if not pattern.search(text):
        print("!! %s 缺少标记 %s" % (path, start), file=sys.stderr)
        return False
    lines = [indent + line for line in body.strip().splitlines()]
    new = pattern.sub(lambda _: start + "\n" + "\n".join(lines) + "\n" + indent + end, text, count=1)
    if new == text:
        return False
    with open(path, "w", encoding="utf-8") as f:
        f.write(new)
    print("   updated %s" % os.path.relpath(path, ROOT))
    return True


def self_test():
    """资产识别的边界情况，改 pick 前先跑这个。"""

    def rel(tag, *assets, draft=False, pre=False, created="2026-12-11T00:00:00Z"):
        return {"tag_name": tag, "draft": draft, "prerelease": pre,
                "created_at": created,
                "assets": [{"name": a, "created_at": created} for a in assets]}

    cases = []
    cases.append((
        "新命名，两端各自一个 release",
        [rel("MacOS-V1.32.6", "OpenDisplay-Dev-1.32.6-arm64.dmg"),
         rel("Harmony-V1.3.0", "OpenDisplay-1.3.0-100130-unsigned.hap")],
        [("mac", "1.32.6", "MacOS-V1.32.6"), ("hap", "1.3.0", "Harmony-V1.3.0")],
    ))
    cases.append((
        "旧命名仍能识别",
        [rel("macos-1.32.6", "OpenDisplay-Dev-1.32.6-arm64.dmg"),
         rel("v1.2.0", "OpenDisplay-1.2.0-100120-unsigned.hap")],
        [("mac", "1.32.6", "macos-1.32.6"), ("hap", "1.2.0", "v1.2.0")],
    ))
    # 用户点名的场景：连着十个鸿蒙版本都没有 macOS 包，第十一个才有。
    ten = [rel("Harmony-V1.%d.0" % i, "OpenDisplay-1.%d.0-1001%02d-unsigned.hap" % (i, i))
           for i in range(10)]
    cases.append((
        "前十版无 DMG，第十一版才出现",
        ten + [rel("Harmony-V1.10.0", "OpenDisplay-1.10.0-100110-unsigned.hap",
                   "OpenDisplay-Dev-1.32.7-arm64.dmg")],
        [("mac", "1.32.7", "Harmony-V1.10.0"), ("hap", "1.10.0", "Harmony-V1.10.0")],
    ))
    cases.append((
        "反向：只有 macOS 版本的 release 里带了 HAP",
        [rel("MacOS-V1.32.7", "OpenDisplay-Dev-1.32.7-arm64.dmg"),
         rel("MacOS-V1.32.8", "OpenDisplay-Dev-1.32.8-arm64.dmg",
             "OpenDisplay-1.4.0-100140-unsigned.hap")],
        [("mac", "1.32.8", "MacOS-V1.32.8"), ("hap", "1.4.0", "MacOS-V1.32.8")],
    ))
    cases.append((
        "一个 release 同时挂两端包（历史上的 v1.2.0）",
        [rel("v1.2.0", "OpenDisplay-1.2.0-100120-unsigned.hap",
             "OpenDisplay-Dev-1.32.3-arm64.dmg")],
        [("mac", "1.32.3", "v1.2.0"), ("hap", "1.2.0", "v1.2.0")],
    ))
    cases.append((
        "资产文件名与 tag 不一致时，以文件名为准",
        [rel("MacOS-V1.32.9", "OpenDisplay-Dev-1.32.8-arm64.dmg")],
        [("mac", "1.32.8", "MacOS-V1.32.9")],
    ))
    cases.append((
        "按数字比较，不是字符串比较（1.32.10 > 1.32.9）",
        [rel("MacOS-V1.32.9", "OpenDisplay-Dev-1.32.9-arm64.dmg"),
         rel("MacOS-V1.32.10", "OpenDisplay-Dev-1.32.10-arm64.dmg")],
        [("mac", "1.32.10", "MacOS-V1.32.10")],
    ))
    cases.append((
        "draft / prerelease 不参与挑选",
        [rel("MacOS-V1.32.6", "OpenDisplay-Dev-1.32.6-arm64.dmg"),
         rel("MacOS-V1.33.0", "OpenDisplay-Dev-1.33.0-arm64.dmg", draft=True),
         rel("MacOS-V1.34.0", "OpenDisplay-Dev-1.34.0-arm64.dmg", pre=True)],
        [("mac", "1.32.6", "MacOS-V1.32.6")],
    ))
    cases.append((
        "补发旧版本不会把版本号写回退",
        [rel("MacOS-V1.32.10", "OpenDisplay-Dev-1.32.10-arm64.dmg", created="2026-12-01T00:00:00Z"),
         rel("MacOS-V1.32.8", "OpenDisplay-Dev-1.32.8-arm64.dmg", created="2026-12-20T00:00:00Z")],
        [("mac", "1.32.10", "MacOS-V1.32.10")],
    ))

    failed = 0
    for title, releases, expected in cases:
        for platform, version, tag in expected:
            got = pick(releases, platform)
            if not got or got["version"] != version or got["tag"] != tag:
                failed += 1
                print("FAIL  %s → %s 期望 %s/%s 实得 %s" % (
                    title, platform, version, tag,
                    got and "%s/%s" % (got["version"], got["tag"])))
            else:
                print("ok    %s → %s %s" % (title, platform, version))
    print("%d 个用例，%d 失败" % (len(cases), failed))
    return 1 if failed else 0


def main():
    if "--self-test" in sys.argv:
        return self_test()

    releases = []
    page = 1
    while page <= 3:
        batch = api("/repos/%s/releases?per_page=100&page=%d" % (REPO, page))
        if not batch:
            break
        releases.extend(batch)
        if len(batch) < 100:
            break
        page += 1

    mac = pick(releases, "mac")
    hap = pick(releases, "hap")
    if not mac or not hap:
        print("找不到两端的最新发布（macOS=%s, HAP=%s）" % (mac, hap), file=sys.stderr)
        return 1

    print("macOS Dev v%s  %s  (release %s)" % (mac["version"], mac["asset"], mac["tag"]))
    print("HarmonyOS HAP v%s  %s  (release %s)" % (hap["version"], hap["asset"], hap["tag"]))

    readme_block = """<a href="{dmg}"><img alt="macOS Dev v{mac}" src="https://img.shields.io/badge/macOS_Dev-v{mac}-2ea44f?style=for-the-badge&logo=apple&logoColor=white"></a>
<a href="{hap_url}"><img alt="HarmonyOS HAP v{hap_v}" src="https://img.shields.io/badge/HarmonyOS_HAP-v{hap_v}-0A59F7?style=for-the-badge"></a>""".format(
        dmg=mac["url"], hap_url=hap["url"], mac=mac["version"], hap_v=hap["version"])

    hero_block = """<a class="btn primary" href="{dmg}">下载 macOS Dev v{mac}</a>
<a class="btn primary" href="{hap_url}">下载鸿蒙 HAP v{hap_v}</a>
<a class="btn ghost" href="https://github.com/{repo}">查看 GitHub 源码 \u2197</a>""".format(
        dmg=mac["url"], hap_url=hap["url"], mac=mac["version"], hap_v=hap["version"], repo=REPO)

    install_block = """<div class="step2"><div><b>macOS 发送端 DMG \u00b7 v{mac}</b><p>Apple Silicon\uff08arm64\uff09\u3001macOS 14+\u3002ad-hoc / \u672c\u5730\u81ea\u7b7e\uff0c\u9996\u6b21\u8fd0\u884c\u9700\u5728\u300c\u7cfb\u7edf\u8bbe\u7f6e \u2192 \u9690\u79c1\u4e0e\u5b89\u5168\u6027 \u2192 \u5c4f\u5e55\u5f55\u5236\u300d\u52fe\u9009\u5e76\u91cd\u542f App\uff1b\u4e4b\u540e\u7531 Sparkle \u81ea\u52a8\u68c0\u67e5\u4e0e\u4e0b\u8f7d\u3002 <a href="{dmg}">\u76f4\u63a5\u4e0b\u8f7d \u2197</a></p></div></div>
<div class="step2"><div><b>\u9e3f\u8499\u63a5\u6536\u7aef HAP \u00b7 v{hap_v}</b><p>API 26+ / arm64-v8a\u3002\u53d1\u5e03\u7684\u662f\u672a\u7b7e\u540d HAP\uff0c\u9700\u7528\u7ed1\u5b9a\u4f60\u8bbe\u5907 UDID \u7684\u8c03\u8bd5\u7b7e\u540d\u6863\u81ea\u7b7e\u540e\u5b89\u88c5\uff1b\u6700\u7701\u4e8b\u7684\u65b9\u5f0f\u662f\u514b\u9686\u4ed3\u5e93\u7528 DevEco\u300c\u81ea\u52a8\u751f\u6210\u7b7e\u540d\u300d\u6784\u5efa\u3002 <a href="{hap_url}">\u76f4\u63a5\u4e0b\u8f7d \u2197</a></p></div></div>""".format(
        dmg=mac["url"], hap_url=hap["url"], mac=mac["version"], hap_v=hap["version"])

    changed = False
    changed |= replace_block(os.path.join(ROOT, "README.md"),
                             "<!-- versions:start -->", "<!-- versions:end -->",
                             readme_block)
    changed |= replace_block(os.path.join(ROOT, "docs", "index.html"),
                             "<!-- versions:start -->", "<!-- versions:end -->",
                             hero_block, indent=" " * 10)
    changed |= replace_block(os.path.join(ROOT, "docs", "index.html"),
                             "<!-- installs:start -->", "<!-- installs:end -->",
                             install_block, indent=" " * 8)

    print("changed" if changed else "no change")
    return 0


if __name__ == "__main__":
    sys.exit(main())
