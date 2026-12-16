#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""LMI NAS iOS 客户端 —— 一条命令从源码到 IPA。

做的事：组装干净工作树（只含 ios/ 和 workflow）→ 建仓库 → 推送 →
轮询 GitHub Actions 的 macOS 机器编译 → 把 IPA 下载回本地。
编译发生在 GitHub 的 macOS runner 上，本机不需要 Xcode。

用法：
    python ios/ci/make_ipa.py --token ghp_xxxxxxxx
    GITHUB_TOKEN=ghp_xxx python ios/ci/make_ipa.py --repo me/lmi-nas-ios

Token 权限：classic PAT 勾 repo + workflow；fine-grained 需要
Contents(RW) + Actions(RW) + Workflows(RW)。
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

API = "https://api.github.com"
ROOT = Path(__file__).resolve().parents[2]          # 仓库根目录
IOS = ROOT / "ios"
WORKFLOW_REL = "ios-ipa.yml"
WORKFLOW_PATH = ".github/workflows/" + WORKFLOW_REL
WORKFLOW_NAME = "iOS IPA"
ARTIFACT = "LMINAS-unsigned-ipa"
IPA_NAME = "LMINAS-unsigned.ipa"
DEFAULT_REPO = "lmi-nas-ios"


# ---------------------------------------------------------------- 基础工具
_SECRET = {"v": ""}


def log(msg: str = "") -> None:
    s = str(msg)
    if _SECRET["v"]:
        # 任何输出都过一遍脱敏，避免 git 报错时把 token 打印到终端/日志
        s = s.replace(_SECRET["v"], "***")
        s = s.replace(urllib.parse.quote(_SECRET["v"], safe=""), "***")
    print(s, flush=True)


def step(msg: str) -> None:
    log("\n\033[1;34m==> %s\033[0m" % msg)


def warn(msg: str) -> None:
    log("\033[1;33m[!] %s\033[0m" % msg)


def die(msg: str, code: int = 1) -> None:
    log("\033[1;31m[x] %s\033[0m" % msg)
    sys.exit(code)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """不让 urllib 自动跟随 302 —— S3 直链带上 Authorization 会被拒。"""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER_PLAIN = urllib.request.build_opener(NoRedirect)


def api(method: str, path: str, token: str, body=None, raw: bool = False):
    url = path if path.startswith("http") else API + path
    data = None
    headers = {
        "Authorization": "Bearer " + token,
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "lmi-make-ipa",
    }
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            payload = r.read()
            if raw:
                return payload
            return json.loads(payload) if payload else None
    except urllib.error.HTTPError as e:
        text = e.read().decode("utf-8", "replace")
        detail = text
        try:
            detail = json.loads(text).get("message", text)
        except Exception:
            pass
        raise RuntimeError("HTTP %s %s %s -> %s" % (e.code, method, url, detail)) from None


def download(url: str, token: str, out: Path) -> None:
    """先带 token 请求拿 302，再不带 token 下载二进制。"""
    req = urllib.request.Request(url, headers={
        "Authorization": "Bearer " + token,
        "User-Agent": "lmi-make-ipa",
        "Accept": "application/vnd.github+json",
    })
    try:
        resp = OPENER_PLAIN.open(req, timeout=60)
        stream = resp
    except urllib.error.HTTPError as e:
        if e.code in (301, 302, 303, 307, 308):
            loc = e.headers.get("Location")
            if not loc:
                raise RuntimeError("重定向缺少 Location") from None
            stream = urllib.request.urlopen(loc, timeout=180)
        else:
            raise RuntimeError("下载失败 HTTP %s" % e.code) from None
    out.parent.mkdir(parents=True, exist_ok=True)
    with open(out, "wb") as f:
        shutil.copyfileobj(stream, f, 1024 * 256)


def run_git(args, cwd: Path, quiet: bool = False) -> str:
    cmd = ["git", "-c", "credential.helper=", "-c", "core.autocrlf=false",
           "-c", "core.safecrlf=false"] + args
    p = subprocess.run(cmd, cwd=str(cwd), capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    if p.returncode != 0 and not quiet:
        die("git %s 失败：\n%s\n%s" % (" ".join(args[:3]), p.stdout, p.stderr))
    return (p.stdout or "") + (p.stderr or "")


def run_git_rc(args, cwd: Path) -> "subprocess.CompletedProcess":
    """同 run_git，但把退出码交给调用方判断（推送要靠它重试，不能静默吞掉）。"""
    cmd = ["git", "-c", "credential.helper=", "-c", "core.autocrlf=false",
           "-c", "core.safecrlf=false"] + args
    return subprocess.run(cmd, cwd=str(cwd), capture_output=True, text=True,
                          encoding="utf-8", errors="replace")


def push_via_api(work: Path, owner: str, repo: str, branch: str, token: str) -> str:
    """git over HTTPS 走不通时（本机代理对 github.com 回 502 等），用 Git Data API 建提交。
    只上传内容有变化的文件，没变的 blob 直接复用远端的。返回新 commit 的 sha。"""
    import base64
    import hashlib
    ref = api("GET", "/repos/%s/%s/git/ref/heads/%s" % (owner, repo, branch), token)
    parent = ref["object"]["sha"]
    base = api("GET", "/repos/%s/%s/git/commits/%s" % (owner, repo, parent), token)
    tree = api("GET", "/repos/%s/%s/git/trees/%s?recursive=1"
               % (owner, repo, base["tree"]["sha"]), token)
    old = {t["path"]: t["sha"] for t in tree.get("tree", []) if t.get("type") == "blob"}

    items, uploaded = [], 0
    for p in sorted(work.rglob("*")):
        if not p.is_file() or ".git" in p.relative_to(work).parts:
            continue
        rel = p.relative_to(work).as_posix()
        data = p.read_bytes()
        sha = hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()
        if old.get(rel) != sha:
            b = api("POST", "/repos/%s/%s/git/blobs" % (owner, repo), token,
                    {"content": base64.b64encode(data).decode("ascii"), "encoding": "base64"})
            sha = b["sha"]
            uploaded += 1
        items.append({"path": rel, "mode": "100644", "type": "blob", "sha": sha})
    new_tree = api("POST", "/repos/%s/%s/git/trees" % (owner, repo), token,
                   {"base_tree": base["tree"]["sha"], "tree": items})
    commit = api("POST", "/repos/%s/%s/git/commits" % (owner, repo), token,
                 {"message": "build iOS client (auto)", "tree": new_tree["sha"],
                  "parents": [parent]})
    api("PATCH", "/repos/%s/%s/git/refs/heads/%s" % (owner, repo, branch), token,
        {"sha": commit["sha"], "force": True})
    log("    API 推送完成：上传 %d 个变化的文件，commit %s" % (uploaded, commit["sha"][:10]))
    return commit["sha"]


# ---------------------------------------------------------------- 准备
def check(rel: Path) -> None:
    if not rel.exists():
        die("缺少文件：%s" % rel)


def parse_args():
    ap = argparse.ArgumentParser(description="用 GitHub Actions 编译 LMINAS 并取回 IPA")
    ap.add_argument("--token", default=os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN"),
                    help="GitHub PAT（也可用环境变量 GITHUB_TOKEN）")
    ap.add_argument("--repo", default="", help="复用已有仓库 owner/name；不填则新建 " + DEFAULT_REPO)
    ap.add_argument("--private", dest="private", action="store_true", default=True,
                    help="新建私有仓库（默认）")
    ap.add_argument("--public", dest="private", action="store_false", help="新建公开仓库")
    ap.add_argument("--timeout", type=int, default=35, help="等待编译的分钟数，默认 35")
    ap.add_argument("--branch", default="main")
    return ap.parse_args()


def assemble(dst: Path) -> None:
    """只复制编译需要的文件，绝不把 600M 的备份目录推上去。"""
    if dst.exists():
        shutil.rmtree(dst)
    dst.mkdir(parents=True)
    ignore = shutil.ignore_patterns("build", "DerivedData", "*.xcodeproj",
                                    "__pycache__", "*.pyc", ".DS_Store")
    shutil.copytree(IOS, dst / "ios", ignore=ignore)
    wf = dst / WORKFLOW_PATH
    wf.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(ROOT / WORKFLOW_PATH, wf)
    (dst / ".gitignore").write_text(
        "ios/build/\nios/*.xcodeproj/\n*.ipa\n.DS_Store\n", encoding="utf-8")


# ---------------------------------------------------------------- 主流程
def main() -> None:
    args = parse_args()
    token = (args.token or "").strip()
    if not token:
        die("没有 token。先生成 GitHub PAT，然后：\n"
            "    python ios/ci/make_ipa.py --token ghp_xxx\n"
            "或设置环境变量 GITHUB_TOKEN。")
    if not re.match(r"^(gh[pousr]_|github_pat_)", token):
        warn("token 前缀不像 GitHub PAT，仍尝试继续")
    _SECRET["v"] = token

    for rel in ["ios/project.yml", "ios/Config/Info.plist", WORKFLOW_PATH]:
        check(ROOT / rel)

    step("1/7 校验 token")
    try:
        me = api("GET", "/user", token)
    except RuntimeError as e:
        die("token 无效或网络不通：%s" % e)
    owner = me["login"]
    log("    已登录：%s" % owner)

    step("2/7 准备仓库")
    if args.repo:
        owner, repo = args.repo.split("/")
        try:
            info = api("GET", "/repos/%s/%s" % (owner, repo), token)
            log("    复用仓库：%s" % info["full_name"])
        except RuntimeError:
            die("仓库 %s 不存在或无权访问" % args.repo)
    else:
        repo = DEFAULT_REPO
        try:
            info = api("GET", "/repos/%s/%s" % (owner, repo), token)
            log("    仓库已存在，直接复用：%s" % info["full_name"])
        except RuntimeError:
            log("    创建仓库 %s/%s（%s）" % (owner, repo, "私有" if args.private else "公开"))
            info = api("POST", "/user/repos", token, {
                "name": repo,
                "private": args.private,
                "description": "LMI NAS iOS 客户端（自动编译产出 IPA）",
                "has_issues": False, "has_wiki": False, "auto_init": False,
            })
            log("    已创建：%s" % info["html_url"])

    step("3/7 组装干净工作树")
    tmp = Path(tempfile.mkdtemp(prefix="lmi-ios-"))
    work = tmp / "repo"
    assemble(work)
    count = sum(1 for _ in work.rglob("*") if _.is_file())
    size = sum(f.stat().st_size for f in work.rglob("*") if f.is_file())
    log("    %d 个文件，%.1f KB（不含备份目录）" % (count, size / 1024))

    step("4/7 提交并推送")
    run_git(["init", "-q", "-b", args.branch], work)
    run_git(["config", "user.name", owner], work)
    run_git(["config", "user.email", "%s@users.noreply.github.com" % owner], work)
    run_git(["add", "-A"], work)
    run_git(["commit", "-q", "-m", "build iOS client (auto)"], work)
    sha = run_git(["rev-parse", "HEAD"], work).strip()
    log("    commit %s" % sha[:10])

    remote = "https://x-access-token:%s@github.com/%s/%s.git" % (
        urllib.parse.quote(token, safe=""), owner, repo)
    # 推送失败绝不能静默跳过：否则后面派发的构建跑的是远端旧代码，
    # 脚本还会对着旧 commit 报「编译成功」，拿回来的是旧包（2026-12-15 踩过）。
    pushed = False
    for attempt in range(1, 4):
        pr = run_git_rc(["push", "--force", remote, "%s:%s" % (args.branch, args.branch)], work)
        push = ((pr.stdout or "") + (pr.stderr or "")).replace(token, "***")
        if pr.returncode == 0 and "rejected" not in push and "error" not in push.lower():
            pushed = True
            break
        warn("推送失败（第 %d/3 次）：%s" % (attempt, " ".join(push.split())[-240:]))
    if pushed:
        log("    已推送 → %s/%s" % (owner, repo))
    else:
        log("    git 通道不通，改用 GitHub API 推送")
        sha = push_via_api(work, owner, repo, args.branch, token)

    step("5/7 等待 macOS 编译（最长 %d 分钟）" % args.timeout)
    deadline = time.time() + args.timeout * 60
    run_id = None
    dispatched = False
    last_state = ""
    while time.time() < deadline:
        try:
            runs = api("GET", "/repos/%s/%s/actions/runs?head_sha=%s&per_page=10"
                       % (owner, repo, sha), token)
        except RuntimeError as e:
            warn("查询运行状态失败，重试：%s" % e)
            time.sleep(10)
            continue
        items = [r for r in runs.get("workflow_runs", []) if r.get("head_sha") == sha]
        if not items:
            if not dispatched and time.time() > deadline - args.timeout * 60 + 25:
                log("    没检测到自动触发，手动派发一次")
                try:
                    api("POST", "/repos/%s/%s/actions/workflows/%s/dispatches"
                        % (owner, repo, WORKFLOW_REL), token,
                        {"ref": args.branch})
                except RuntimeError as e:
                    warn("派发失败（稍后自动重试）：%s" % e)
                dispatched = True
            time.sleep(8)
            continue
        r = items[0]
        run_id = r["id"]
        state = "%s/%s" % (r.get("status"), r.get("conclusion"))
        if state != last_state:
            log("    状态：%s" % state)
            last_state = state
        if r.get("status") == "completed":
            if r.get("conclusion") == "success":
                break
            return show_logs(owner, repo, run_id, token)
        time.sleep(10)
    else:
        die("等待超时。去 %s/actions 看进度，或加 --timeout 60" % info["html_url"])

    step("6/7 下载产物")
    # 只认本次 run 的产物：历史 run 用的是同名 artifact，全局搜索会抓到旧包
    arts = api("GET", "/repos/%s/%s/actions/runs/%s/artifacts?per_page=50"
               % (owner, repo, run_id), token)
    cand = [a for a in arts.get("artifacts", []) if a["name"] == ARTIFACT]
    if not cand:
        die("编译成功但没找到 artifact %s" % ARTIFACT)
    art = max(cand, key=lambda a: a["id"])
    log("    产物 %s  %.2f MB" % (art["name"], art["size_in_bytes"] / 1048576.0))
    zpath = tmp / "artifact.zip"
    download("%s/repos/%s/%s/actions/artifacts/%s/zip" % (API, owner, repo, art["id"]),
             token, zpath)
    out_dir = IOS / "build"
    out_dir.mkdir(parents=True, exist_ok=True)
    ipa = None
    with zipfile.ZipFile(zpath) as z:
        for n in z.namelist():
            if n.lower().endswith(".ipa"):
                with z.open(n) as src, open(out_dir / IPA_NAME, "wb") as dst:
                    shutil.copyfileobj(src, dst)
                ipa = out_dir / IPA_NAME
                break
    if not ipa:
        die("压缩包里没有 .ipa（内容：%s）" % ", ".join(z.namelist()[:10]))

    step("7/7 完成")
    import hashlib
    h = hashlib.sha256(ipa.read_bytes()).hexdigest()
    log("    IPA ：%s" % ipa)
    log("    大小：%.1f MB" % (ipa.stat().st_size / 1024 / 1024))
    log("    SHA256：%s" % h)
    log("    仓库：%s" % info["html_url"])
    log("\n下一步：Sideloadly / 爱思助手 拖入这个 IPA，填 Apple ID 签名安装。")
    log("免费账号：7 天过期、最多 3 个 App；首次运行要去 设置→通用→VPN与设备管理 信任证书。")
    log("首次连接 NAS 会弹「本地网络」权限，必须允许。")


def show_logs(owner: str, repo: str, run_id: int, token: str) -> None:
    warn("编译失败，下面是诊断信息")
    try:
        jobs = api("GET", "/repos/%s/%s/actions/runs/%s/jobs" % (owner, repo, run_id), token)
        for j in jobs.get("jobs", []):
            log("\n  job: %s -> %s" % (j.get("name"), j.get("conclusion")))
            for s in j.get("steps", []):
                mark = {"success": "ok", "failure": "FAIL", "skipped": "--"}.get(
                    s.get("conclusion") or "", "...")
                log("    [%4s] %s" % (mark, s.get("name")))
    except RuntimeError as e:
        warn("取作业列表失败：%s" % e)
    try:
        tmp = Path(tempfile.mkdtemp(prefix="lmi-log-"))
        z = tmp / "logs.zip"
        download("%s/repos/%s/%s/actions/runs/%s/logs" % (API, owner, repo, run_id),
                 token, z)
        with zipfile.ZipFile(z) as zf:
            for n in zf.namelist():
                if not n.endswith(".txt"):
                    continue
                text = zf.read(n).decode("utf-8", "replace")
                hits = [ln for ln in text.splitlines()
                        if "error:" in ln or "error :" in ln or "** ARCHIVE FAILED **" in ln
                        or "The following build commands failed" in ln]
                if hits:
                    log("\n  ---- %s ----" % n)
                    for ln in hits[-40:]:
                        log("  " + ln.strip()[:300])
    except Exception as e:
        warn("日志下载失败：%s" % e)
        log("请打开 %s/%s/actions 查看" % (owner, repo))
    sys.exit(2)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        die("已取消", 130)
