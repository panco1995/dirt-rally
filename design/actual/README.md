# 实装效果

菜单 GUI 重做后的实际截图（1280×720，引擎里跑出来的，不是手绘图）。

- `../mockup/` —— 动手前的设计稿（也是引擎渲染的，布局几乎照着它搬的）
- 这里 —— 搬进 `scripts/ui/game_menu.gd` 之后的实际效果

## 重新出图

```bash
# 主菜单（语言跟着设置走，截图用的是中文）
godot --path . --shot design/actual/main.png 5 --menu --menupage main

# 选车 / 选地图 / 图形 / 音频 / 控制
godot --path . --shot design/actual/car.png 5 --menu --menupage car

# 暂停菜单（要等世界建起来，所以延迟给足）
godot --path . --shot design/actual/pause.png 14 --pause
```

`--menupage` 支持：main / mode / car / map / settings / controls / difficulty /
graphics / camera / audio / language / pause / result。
