#!/usr/bin/env python3
"""把两端最新发布的版本与直链写进 README / 首页的标记块。

数据源只有一处：GitHub Releases。
  macOS Dev      tag 前缀 macos-，资产 *.dmg
  HarmonyOS HAP  tag 形如 v1.2.0，资产 *.hap

只改标记块内部，标记外一个字不动。没有标记就跳过并报错，
避免脚本把整份文件当模板重写。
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

MAC_TAG = re.compile(r"^macos-(\d+(?:\.\d+)*)$")
HAP_TAG = re.compile(r"^v(\d+(?:\.\d+)*)$")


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


def pick(releases, tag_re, ext):
    """按语义版本取最大，而不是按发布时间 —— 补发旧版本不会把版本号写回去。"""
    best = None
    for rel in releases:
        if rel.get("draft") or rel.get("prerelease"):
            continue
        m = tag_re.match(rel.get("tag_name", ""))
        if not m:
            continue
        asset = next(
            (a for a in rel.get("assets", []) if a["name"].lower().endswith(ext)),
            None,
        )
        if not asset:
            continue
        cand = (vkey(m.group(1)), rel["tag_name"], asset["name"])
        if best is None or cand[0] > best[0]:
            best = cand
    if not best:
        return None
    version, tag, asset = best
    url = "https://github.com/%s/releases/download/%s/%s" % (REPO, tag, quote(asset))
    return {"version": ".".join(str(p) for p in version), "tag": tag,
            "asset": asset, "url": url}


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


def main():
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

    mac = pick(releases, MAC_TAG, ".dmg")
    hap = pick(releases, HAP_TAG, ".hap")
    if not mac or not hap:
        print("找不到两端的最新发布（macOS=%s, HAP=%s）" % (mac, hap), file=sys.stderr)
        return 1

    print("macOS Dev v%s  %s" % (mac["version"], mac["asset"]))
    print("HarmonyOS HAP v%s  %s" % (hap["version"], hap["asset"]))

    readme_block = """<a href="{dmg}"><img alt="macOS Dev v{mac}" src="https://img.shields.io/badge/macOS_Dev-v{mac}-2ea44f?style=for-the-badge&logo=apple&logoColor=white"></a>
<a href="{hap_url}"><img alt="HarmonyOS HAP v{hap_v}" src="https://img.shields.io/badge/HarmonyOS_HAP-v{hap_v}-0A59F7?style=for-the-badge"></a>""".format(
        dmg=mac["url"], hap_url=hap["url"], mac=mac["version"], hap_v=hap["version"])

    hero_block = """<a class="btn primary" href="{dmg}">下载 macOS Dev v{mac}</a>
<a class="btn ghost" href="{hap_url}">下载鸿蒙 HAP v{hap_v}</a>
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
