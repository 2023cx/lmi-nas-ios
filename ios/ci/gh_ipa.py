#!/usr/bin/env python3
"""一条龙：把 ios/ 推到 GitHub → 触发 iOS IPA 工作流 → 等构建 → 下载产物。

只做 iOS 部分，不传 device-backup/out 这些大目录（README「备选一」那套的最小集合）。

用法：
    py ios/ci/gh_ipa.py --pat-file D:/path/pat.txt --repo <账号>/<仓库名>
    py ios/ci/gh_ipa.py --pat <token> --repo <账号>/<仓库名> --private

注意：
  * PAT 只需要 repo 作用域（要新建仓库还需要 "Administration: read/write"，或先在网页建好空仓库）。
  * token 只在命令行参数里出现一次，不写进 .git/config（remote 存干净 URL）。
"""

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
API = "https://api.github.com"
WF = "ios-ipa.yml"
ARTIFACT = "LMINAS-unsigned-ipa"


def die(msg):
    print("✗ " + msg)
    sys.exit(1)


def run(args, cwd=ROOT, env=None, check=True):
    p = subprocess.run(args, cwd=str(cwd), env=env, capture_output=True, text=True)
    if check and p.returncode != 0:
        die("命令失败：%s\n%s\n%s" % (" ".join(args), p.stdout[-1500:], p.stderr[-1500:]))
    return p


def api(path, token, method="GET", body=None, accept="application/vnd.github+json"):
    req = urllib.request.Request(API + path, method=method)
    req.add_header("Authorization", "Bearer " + token)
    req.add_header("Accept", accept)
    req.add_header("X-GitHub-Api-Version", "2022-11-28")
    req.add_header("User-Agent", "lmi-ipa-builder")
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, data, timeout=60) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw and accept.endswith("json") else raw)
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            payload = json.loads(raw)
        except Exception:
            payload = {"message": raw[:300].decode("utf-8", "replace")}
        return e.code, payload


def ensure_repo(pat, owner, name, private):
    code, me = api("/user", pat)
    if code != 200:
        die("PAT 无效（%s）：%s" % (code, me.get("message")))
    login = me.get("login")
    print("· 账号：%s" % login)
    if owner != login:
        print("  提示：仓库在别的账号/组织下，需要该 PAT 对 %s 有写权限" % owner)
    code, repo = api("/repos/%s/%s" % (owner, name), pat)
    if code == 200:
        print("· 仓库已存在：%s（默认分支 %s）" % (repo["full_name"], repo.get("default_branch")))
        return repo
    if code != 404:
        die("查询仓库失败 %s：%s" % (code, repo.get("message")))
    print("· 仓库不存在，尝试创建…")
    code, repo = api("/user/repos", pat, "POST", {
        "name": name, "private": private, "auto_init": False,
        "description": "LMI NAS（K30 Pro 双系统）+ iOS 客户端",
    })
    if code not in (200, 201):
        die("创建仓库失败 %s：%s\n（可先在网页建一个空仓库再重跑）" % (code, repo.get("message")))
    print("  已创建：%s" % repo["full_name"])
    return repo


def commit_and_push(pat, owner, name, branch):
    if not (ROOT / ".git").exists():
        run(["git", "init"])
        run(["git", "checkout", "-B", branch])
    else:
        run(["git", "checkout", "-B", branch], check=False)

    # 只提交 iOS 与工作流，避免把设备备份推上去
    paths = ["ios", ".github/workflows/ios-ipa.yml", ".gitignore"]
    run(["git", "add", "-A"] + paths)
    st = run(["git", "status", "--porcelain"]).stdout.strip()
    if st:
        run(["git", "commit", "-m", "ios: AI 助手 + IPA 工作流"])
        print("· 已提交：\n" + "\n".join("  " + l for l in st.splitlines()[:12]))
    else:
        print("· 没有改动需要提交")

    url = "https://x-access-token:%s@github.com/%s/%s.git" % (pat, owner, name)
    print("· 推送中（不会把 token 写进 .git/config）…")
    run(["git", "push", "--force", url, "HEAD:refs/heads/%s" % branch])
    run(["git", "remote", "remove", "origin"], check=False)
    run(["git", "remote", "add", "origin",
         "https://github.com/%s/%s.git" % (owner, name)])
    print("· 已推送 → https://github.com/%s/%s" % (owner, name))


def dispatch(pat, owner, name, branch):
    code, body = api("/repos/%s/%s/actions/workflows/%s/dispatches" % (owner, name, WF),
                     pat, "POST", {"ref": branch})
    if code not in (204, 201):
        die("触发工作流失败 %s：%s" % (code, body.get("message") if isinstance(body, dict) else body))
    print("· 已触发工作流 %s" % WF)


def wait_run(pat, owner, name, branch="main", timeout_s=2400):
    """push 本身就会触发（paths: ios/**），先等一会儿看有没有；没有才手动 dispatch，
    避免一次提交跑两遍。"""
    start = time.time()
    seen = None
    dispatched = False
    while time.time() - start < timeout_s:
        time.sleep(12)
        code, data = api("/repos/%s/%s/actions/runs?per_page=5" % (owner, name), pat)
        if code != 200:
            print("  查询运行状态失败 %s，继续等…" % code)
            continue
        runs = [r for r in data.get("workflow_runs", [])
                if (r.get("path") or "").endswith(WF) or r.get("name") == "iOS IPA"]
        if not runs:
            if not dispatched and time.time() - start > 40:
                print("  没有自动触发，手动 dispatch 一次")
                dispatch(pat, owner, name, branch)
                dispatched = True
                continue
            print("  还没有运行记录，继续等…")
            continue
        r = runs[0]
        if seen != r["id"]:
            seen = r["id"]
            print("· 运行 #%s：%s" % (r["run_number"], r["html_url"]))
        if r.get("status") != "completed":
            print("  %4ds 状态 %s" % (time.time() - start, r.get("status")))
            continue
        print("· 构建结束：%s" % r.get("conclusion"))
        return r
    die("等待构建超时（40 分钟）")


def show_jobs(pat, owner, name, run_id):
    code, data = api("/repos/%s/%s/actions/runs/%s/jobs" % (owner, name, run_id), pat)
    if code != 200:
        return
    for job in data.get("jobs", []):
        print("  作业 %s：%s" % (job["name"], job.get("conclusion")))
        for st in job.get("steps", []):
            mark = "✓" if st.get("conclusion") == "success" else "✗"
            if st.get("conclusion") == "success":
                continue
            print("    %s %s" % (mark, st.get("name")))


def download_artifact(pat, owner, name, run_id):
    code, data = api("/repos/%s/%s/actions/runs/%s/artifacts" % (owner, name, run_id), pat)
    if code != 200:
        die("列产物失败 %s" % code)
    arts = [a for a in data.get("artifacts", []) if a.get("name") == ARTIFACT]
    if not arts:
        die("没有找到产物 %s" % ARTIFACT)
    art = arts[0]
    print("· 产物 %s（%.1f MB）" % (art["name"], art["size_in_bytes"] / 1048576))

    out_dir = ROOT / "ios" / "build"
    out_dir.mkdir(parents=True, exist_ok=True)
    zip_path = out_dir / "LMINAS-unsigned-ipa.zip"

    req = urllib.request.Request(API + "/repos/%s/%s/actions/artifacts/%s/zip" % (owner, name, art["id"]))
    req.add_header("Authorization", "Bearer " + pat)
    req.add_header("Accept", "application/vnd.github+json")
    req.add_header("User-Agent", "lmi-ipa-builder")
    print("· 下载中…")
    with urllib.request.urlopen(req, timeout=600) as r, open(zip_path, "wb") as f:
        while True:
            chunk = r.read(1 << 16)
            if not chunk:
                break
            f.write(chunk)

    with zipfile.ZipFile(zip_path) as z:
        names = z.namelist()
        z.extractall(out_dir)
    ipa = next((p for p in out_dir.rglob("*.ipa")), None)
    print("· 压缩包内文件：%s" % ", ".join(names[:6]))
    if ipa:
        print("✓ IPA 就绪：%s（%.1f MB）" % (ipa, ipa.stat().st_size / 1048576))
        return ipa
    die("压缩包里没找到 .ipa")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pat")
    ap.add_argument("--pat-file")
    ap.add_argument("--repo", required=True, help="owner/name")
    ap.add_argument("--branch", default="main")
    ap.add_argument("--private", action="store_true", default=True)
    a = ap.parse_args()

    pat = a.pat
    if not pat and a.pat_file:
        raw = Path(a.pat_file).read_text(encoding="utf-8", errors="ignore").strip()
        # 兼容 “GITHUB_TOKEN=ghp_xxx” 或纯 token
        pat = raw.splitlines()[0]
        if "=" in pat:
            pat = pat.split("=", 1)[1]
        pat = pat.strip().strip('"').strip("'")
    if not pat:
        die("缺少 PAT：用 --pat 或 --pat-file")

    if "/" not in a.repo:
        die("--repo 要写成 账号/仓库名")
    owner, name = a.repo.split("/", 1)

    ensure_repo(pat, owner, name, a.private)
    commit_and_push(pat, owner, name, a.branch)
    r = wait_run(pat, owner, name, a.branch)
    if r.get("conclusion") != "success":
        show_jobs(pat, owner, name, r["id"])
        die("构建失败，看上面的失败步骤；日志：%s" % r["html_url"])
    download_artifact(pat, owner, name, r["id"])


if __name__ == "__main__":
    main()
