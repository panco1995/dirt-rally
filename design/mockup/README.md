# 菜单 GUI 设计稿

用**真实引擎**渲染的设计稿（不是手绘的图），所以确认之后能直接搬进
`scripts/ui/game_menu.gd`，组件本身不用重画。

## 出图

```bash
godot --path . res://design/mockup/mockup.tscn
# 出图在 design/mockup/shots/（1280×720）
```

改完 `mockup.gd` 里的布局，重跑一次就出新图。

## 文件

| 文件 | 作用 |
|---|---|
| `mockup.gd` | 各屏的搭建代码（一屏一个函数） |
| `race_palette.gd` | 「赛事琥珀」配色：把 gohud 默认深色主题重映射成赛车配色 |
| `shots/` | 渲染出来的设计图 |

## 三套风格

| 图 | 风格 | 说明 |
|---|---|---|
| `01_主菜单_赛事琥珀.png` | 赛事琥珀（推荐） | 默认深色主题重映射：炭黑底 + 琥珀金强调色 + 小圆角。跟游戏原来的橙色一脉相承，仪表盘感最重 |
| `02_主菜单_科幻.png` | 科幻（scifi_dark） | gohud 原生预设：切角 + 青色霓虹。科技感强，但青色跟游戏原本的暖色跑道有点冲 |
| `03_主菜单_街机.png` | 街机（arcade_dark） | gohud 原生预设：涂装按键 + 渐变。最活泼，但跟越野这个题材不太搭 |

「赛事琥珀」是**代码里做出来的**（`race_palette.gd`），不是 gohud 自带的预设：
它把 gohud 默认深色主题里写死的颜色按表整体换掉，再压小圆角、换上中文字体。
所以这套配色可以原样搬到游戏里。

## 踩过的坑

- **gohud 的主题把调色板烘进了 .tres**：StyleBoxFlat 里的 `bg_color` 是写死的，
  只改 `GoUi.color()` 的 token 没用 —— 得按颜色表整体重映射（`RacePalette.remap_theme`）。
- **改主题要深拷贝**：`theme.duplicate(true)` 再改，别去改 `addons/` 里那份共享资源，
  否则切回别的预设时颜色已经被改脏了。
- **中文字体必须自己塞**：gohud 自带的 Roboto / Cinzel 只有拉丁字形，中文会变方块。
- **卡片里别塞绝对定位的容器**：普通 Control 当父节点时，子容器不会被排版，
  几个按钮会叠在同一个位置。卡片内容要用 VBox / HBox。
- **ProgressBar 的最小高度压不下去**（主题给的），属性条改成两个 ColorRect 自绘。

## 下一步

确认风格后，把 `mockup.gd` 里各屏的布局搬进 `scripts/ui/game_menu.gd`，
`MenuTheme` 换成 gohud 主题，13 个页面统一走这套组件。
