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
