# Kunkun Chick Codex Pet

这是 Codex 桌面宠物 `Kunkun Chick` 的可分发包。

## 包内容

- `kunkun-chick/pet.json`
- `kunkun-chick/spritesheet.webp`
- `qa/contact-sheet.png`
- `SHA256SUMS`

## 安装

在解压后的目录里执行：

```bash
mkdir -p "$HOME/.codex/pets"
cp -R ./kunkun-chick "$HOME/.codex/pets/"
```

然后退出并重新打开 Codex，在宠物/Avatar 相关入口里选择 `Kunkun Chick`。如果列表里暂时看不到，重启 Codex 后再看一次。

## 系统更新/重装后的尺寸修复

Codex 系统更新或重装会替换宿主应用的 `Contents/Resources/app.asar`，导致 Kunkun Chick overlay 尺寸补丁丢失。当前桌面版宿主路径是 `/Applications/ChatGPT.app`，旧版路径是 `/Applications/Codex.app`；脚本会按这个顺序自动识别。脚本默认把真实 mascot 宽度限制在 `20–35px`，默认值和最大值都是 `35px`，因此设置页滑块默认位于最右端；它同时更新 CSS fallback、设置 schema、滑块百分比公式和全局 state，并清理旧 bounds 缓存。

先检查当前状态：

```bash
./scripts/repair-codex-overlay.sh --check
```

推荐安装自动修复触发器：

```bash
./scripts/repair-codex-overlay.sh --install-agent
```

它会安装用户级 LaunchAgent：

```bash
~/Library/LaunchAgents/com.kunkun-chick.codex-overlay-repair.plist
```

这个 LaunchAgent 不是常驻修复进程。它只在登录、`app.asar` 路径变化、以及低频定时检查时短暂运行；全局 state 漂移会在登录或定时检查时发现，不直接监听这个频繁改写的文件。每次检查解包产生的临时目录无论成功或失败都会删除。如果发现宿主应用正在运行，只会安排一次性延迟修复，等下一次应用完全退出后再写 `app.asar` 和 `~/.codex/.codex-global-state.json`。修复后的 bundle 会把应用原有的 `112px` 默认值、`80px` 最小值和 `224px` 最大值改成 `default=35px`、`min=20px`、`max=35px`。

如果报告 `overlay patch status: stock-or-partial` 或 `state patch status: needs-apply`，推荐在宿主应用仍打开时先安排一次性延迟修复：

```bash
./scripts/repair-codex-overlay.sh --defer-apply
```

然后完全退出 ChatGPT（或旧版 Codex）。脚本会通过 macOS launchd 提交一个一次性 transient job，默认一直等到下一次宿主应用退出后执行修复，成功后自动重新打开应用。

如果宿主应用已经完全退出，也可以直接执行：

```bash
./scripts/repair-codex-overlay.sh --apply
```

脚本会先备份当前 `app.asar`、`app.asar.unpacked` 和 `~/.codex/.codex-global-state.json` 到：

```bash
~/.codex/kunkun-chick-repair/backups/
```

如需回滚到最近一次备份，同样先退出宿主应用，然后执行：

```bash
./scripts/repair-codex-overlay.sh --restore-latest
```

如需关闭自动修复触发器：

```bash
./scripts/repair-codex-overlay.sh --uninstall-agent
```

可选环境变量：

```bash
# 可选；留空时先识别 ChatGPT.app，再识别 Codex.app
CODEX_APP=/Applications/ChatGPT.app
CODEX_STATE="$HOME/.codex/.codex-global-state.json"
TARGET_MASCOT_WIDTH=35
MIN_MASCOT_WIDTH=20
KEEP_BACKUPS=3
DEFER_TIMEOUT_SECONDS=0
DEFER_POLL_SECONDS=1
REOPEN_CODEX_AFTER_REPAIR=1
AGENT_INTERVAL_SECONDS=900
AGENT_LOCK="$HOME/.codex/kunkun-chick-repair/agent.lock"
ASAR_BIN=
```

## 回滚

```bash
rm -rf "$HOME/.codex/pets/kunkun-chick"
```

## 校验摘要

- `id`: `kunkun-chick`
- `displayName`: `Kunkun Chick`
- spritesheet: `1536x1872` WebP
- sprite 内容：半尺寸视觉版，适合未修改 Codex overlay 的默认安装
- 原始 QA: `validation.ok = true`, `review.ok = true`

这个包没有包含导出者本机的 `.codex-global-state.json`，因此不会覆盖接收方的宠物悬浮窗位置、大小、窗口状态或其他本地配置。
