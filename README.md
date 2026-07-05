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

Codex 系统更新或重装会替换 `/Applications/Codex.app/Contents/Resources/app.asar`，导致 Kunkun Chick overlay 尺寸补丁丢失。仓库提供了一个手动一次性修复脚本，不会安装后台进程、不会轮询、不会在 Codex 运行时写入安装包或全局状态。

先检查当前状态：

```bash
./scripts/repair-codex-overlay.sh --check
```

如果报告 `overlay patch status: stock-or-partial` 或 `state patch status: needs-apply`，推荐在 Codex 仍打开时先安排一次性延迟修复：

```bash
./scripts/repair-codex-overlay.sh --defer-apply
```

然后完全退出 Codex。脚本会通过 macOS launchd 提交一个一次性 transient job，默认一直等到下一次 Codex 退出后执行修复，成功后自动重新打开 Codex。它不是常驻服务，不安装 LaunchAgent 文件，不会轮询系统更新。

如果 Codex 已经完全退出，也可以直接执行：

```bash
./scripts/repair-codex-overlay.sh --apply
```

脚本会先备份当前 `app.asar`、`app.asar.unpacked` 和 `~/.codex/.codex-global-state.json` 到：

```bash
~/.codex/kunkun-chick-repair/backups/
```

如需回滚到最近一次备份，同样先退出 Codex，然后执行：

```bash
./scripts/repair-codex-overlay.sh --restore-latest
```

可选环境变量：

```bash
CODEX_APP=/Applications/Codex.app
CODEX_STATE="$HOME/.codex/.codex-global-state.json"
TARGET_MASCOT_WIDTH=40
KEEP_BACKUPS=3
DEFER_TIMEOUT_SECONDS=0
DEFER_POLL_SECONDS=10
REOPEN_CODEX_AFTER_REPAIR=1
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
