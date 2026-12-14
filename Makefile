# 越野狂飙 Dirt Rally —— 常用命令整合
#
# 用法：make            列出所有目标
#      make help       同上
#
# 约定：
#   * 物理相关的门禁必须带 --fixed-fps 60（物理脚本不锁帧，帧数换算出的秒数全是错的）
#   * Godot 的 quit() 失败时也返回 0，所以「跑完了」不等于「通过了」。
#     每个门禁都要同时看退出码和日志里有没有脚本错误 —— 和 CI 同一套判红逻辑。

# ─────────────────────────────────────────────────────────────
# 配置
# ─────────────────────────────────────────────────────────────

# Godot 可执行文件。优先级：环境变量 GODOT > PATH 上的 godot > macOS 默认安装位置。
# 用 ifeq 而不是 ?=，避免每次引用 $(GODOT) 都重新跑一遍 shell 探测。
ifeq ($(origin GODOT),undefined)
GODOT := $(shell \
	if [ -x "$$HOME/Applications/Godot.app/Contents/MacOS/Godot" ]; then \
		echo "$$HOME/Applications/Godot.app/Contents/MacOS/Godot"; \
	elif [ -x "/Applications/Godot.app/Contents/MacOS/Godot" ]; then \
		echo "/Applications/Godot.app/Contents/MacOS/Godot"; \
	else \
		command -v godot 2>/dev/null || command -v godot4 2>/dev/null || echo godot; \
	fi)
endif

# 门禁日志输出目录（失败时看这里）
LOG_DIR := build/logs

# ─────────────────────────────────────────────────────────────
# 门禁清单
# ─────────────────────────────────────────────────────────────

# 快速门禁：CI 的 gate job 每次 push / PR 都跑其中 20 个，
# 下面这 9 个（test_surface_grip / test_previews / test_minimap /
# test_checkpoints / test_vehicle_tuning / test_ai_rubber_band /
# test_track_enclosure / test_wheel_fit / test_landing）CI 没跑，只有本地跑。
#
# 合并过的门禁（覆盖不减，跑得更快）：
#   test_spawn   = 原 test_spawn_fit + test_countdown_hold（一次世界生成，测两件事）
#   test_track  = 原 test_track + test_maps（菜单图的配置体检并进赛道校验）
#   test_camera = 原 test_camera_views + test_camera_distance（视角面 + 距离面）
GATES := \
	test_spawn \
	test_track \
	test_road_uv \
	test_terrain_cover \
	test_surface_grip \
	test_mesh_winding \
	test_model_map \
	test_jump_ballistic \
	test_stability \
	test_race \
	test_prop_collision \
	test_prop_slope \
	test_wheel_grip \
	test_wheel_fit \
	test_landing \
	test_track_enclosure \
	test_audio \
	test_menu \
	test_menu_flow \
	test_pause_menu \
	test_pause_flow \
	test_teardown_window \
	test_terrain_camera \
	test_i18n \
	test_camera \
	test_previews \
	test_minimap \
	test_checkpoints \
	test_time_trial \
	test_vehicle_tuning \
	test_ai_rubber_band

# 完整门禁：CI 的 gate-full job 跑 test_ai_seeds / test_ai_hard_track / test_ai_safety
# （打 tag 时跑），test_ai_long_run CI 没跑，只有本地跑。
GATES_FULL := \
	test_ai_long_run \
	test_ai_seeds \
	test_ai_hard_track \
	test_ai_safety

# 诊断脚本：只出数据不判红，用来调参 / 定位问题。
DIAGS := \
	bench \
	diag_cars \
	diag_terrain_fit \
	diag_track_bands \
	diag_track_plan \
	diag_track_profile \
	diag_props \
	diag_rubber_band_effect \
	diag_bounce \
	tune_ai_tier

# ─────────────────────────────────────────────────────────────
# 内部实现
# ─────────────────────────────────────────────────────────────

.PHONY: help all check gate gate-full gates-list \
        headless run editor import screenshot \
        update_tailslab check_tailslab \
        bench diag diag-list \
        export export-windows export-macos export-linux \
        clean clean-logs distclean help-godot

# 跑一个门禁并判红。
#
# 判红要同时满足两个条件，缺一不可：
#   1) 退出码非 0  —— 脚本自己发现不合格时调 quit(1)
#   2) 日志里没有脚本错误 —— 编译失败时 Godot 直接返回 0，光看退出码会漏
#
# $(1) 脚本名（不含 tools/ 与 .gd），$(2) 额外参数
#
# 注意：shell 变量后面紧跟中文标点时必须写成 ${rc} 而不是 $rc。
# macOS 的 /bin/sh 会把多字节字符的首字节当成变量名的一部分，
# 于是 $rc） 会被解析成一个不存在的变量，退出码直接显示成乱码。
define RUN_GATE
	@mkdir -p $(LOG_DIR)
	@echo "── $(1) ──"
	@$(GODOT) --headless $(2) --path . -s "res://tools/$(1).gd" > $(LOG_DIR)/$(1).log 2>&1; \
		rc=$$?; \
		if grep -qE "SCRIPT ERROR|Parse Error|Failed to load script" $(LOG_DIR)/$(1).log; then \
			echo "✗ $(1)：脚本错误，详见 $(LOG_DIR)/$(1).log"; \
			grep -E "SCRIPT ERROR|Parse Error|Failed to load script" $(LOG_DIR)/$(1).log | head -5; \
			exit 1; \
		fi; \
		if [ $${rc} -ne 0 ]; then \
			echo "✗ $(1)：未通过（退出码 $${rc}），详见 $(LOG_DIR)/$(1).log"; \
			exit $${rc}; \
		fi; \
		echo "✓ $(1)"
endef

# ─────────────────────────────────────────────────────────────
# 主要目标
# ─────────────────────────────────────────────────────────────

help:
	@echo "越野狂飙 Dirt Rally —— 可用命令"
	@echo ""
	@echo "开发："
	@echo "  make run           运行游戏"
	@echo "  make editor        用编辑器打开项目"
	@echo "  make import        导入资源（改了 project.godot / .tscn 后需要）"
	@echo "  make screenshot    出一张行驶中的截图（make screenshot FILE=... DELAY=...）"
	@echo ""
	@echo "门禁（失败会返回非零退出码）："
	@echo "  make check         跑全部门禁（快速 + 完整），相当于本地跑一遍 CI"
	@echo "  make gate          跑快速门禁（30 个；CI 的 gate job 只跑其中 20 个）"
	@echo "  make gate-full     跑完整门禁（多地图 / 硬赛道 / 安全系数 + AI 长跑；CI 不跑 AI 长跑）"
	@echo "  make headless      无头全量运行，检查 0 脚本错误"
	@echo ""
	@echo "  单个门禁（名字见 make gates-list）："
	@echo "    make test_spawn / test_track / test_road_uv / test_terrain_cover"
	@echo "    make test_mesh_winding / test_jump_ballistic / test_stability / test_race / test_prop_collision / test_prop_slope / test_audio"
	@echo "    make test_menu / test_menu_flow"
	@echo "    make test_pause_menu / test_pause_flow / test_teardown_window / test_terrain_camera / test_i18n / test_camera / test_previews"
	@echo "    make test_minimap / test_checkpoints / test_time_trial / test_landing"
	@echo "    make test_ai_long_run / test_ai_seeds / test_ai_hard_track / test_ai_safety"
	@echo ""
	@echo "诊断（只出数据，不判红）："
	@echo "  make bench         操控手感基准（极速 / 加速 / 转向 / 手刹 / 刹车 / 倒车）"
	@echo "  make diag          全部诊断脚本"
	@echo "  make diag-list     列出所有诊断脚本"
	@echo ""
	@echo "打包："
	@echo "  make export        导出三个平台（需要先装导出模板）"
	@echo "  make export-windows / export-macos / export-linux"
	@echo ""
	@echo "清理："
	@echo "  make clean         删掉 build/ 产物"
	@echo "  make clean-logs    只删门禁日志"
	@echo "  make distclean     删掉 build/ 和 .godot/ 导入缓存"
	@echo ""
	@echo "当前 GODOT = $(GODOT)"

# 所有门禁 + 无头全量 —— 本地跑一遍 CI
check: gate gate-full headless

# 快速门禁
gate:
	@echo "═══ 快速门禁 ═══"
	@$(MAKE) --no-print-directory $(GATES)
	@echo ""
	@echo "✓ 快速门禁全部通过"

# 完整门禁
gate-full:
	@echo "═══ 完整门禁（耗时较长）═══"
	@$(MAKE) --no-print-directory $(GATES_FULL)
	@echo ""
	@echo "✓ 完整门禁全部通过"

gates-list:
	@echo "快速门禁："
	@for t in $(GATES); do echo "  $$t"; done
	@echo "完整门禁："
	@for t in $(GATES_FULL); do echo "  $$t"; done

# 无头全量：跑 600 帧，检查没有脚本错误。
# 用 --nomenu 跳过主菜单，否则程序停在菜单上，世界根本不会生成。
headless:
	@mkdir -p $(LOG_DIR)
	@echo "── 无头全量 ──"
	@$(GODOT) --headless --quit-after 600 --path . --nomenu > $(LOG_DIR)/headless.log 2>&1; \
		if grep -qE "SCRIPT ERROR|Parse Error|Failed to load script" $(LOG_DIR)/headless.log; then \
			echo "✗ 出现脚本错误，详见 $(LOG_DIR)/headless.log"; \
			grep -E "SCRIPT ERROR|Parse Error|Failed to load script" $(LOG_DIR)/headless.log | head -5; \
			exit 1; \
		fi; \
		echo "✓ 无头全量 0 错误"

# ─────────────────────────────────────────────────────────────
# 单个门禁：make test_spawn
# ─────────────────────────────────────────────────────────────

# 出生 + 驻车门禁：车辆放置贴合 + 倒计时期间原地不动（一次世界生成，测两件事）。
test_spawn:
	@$(call RUN_GATE,test_spawn,--fixed-fps 60)

# 赛道校验门禁：菜单图的配置体检 + 几何剖面 / 速度剖面 / 路基形态 / 分叉 / 跳板。
test_track:
	@$(call RUN_GATE,test_track,)

test_road_uv:
	@$(call RUN_GATE,test_road_uv,)

# 地形覆盖门禁：Terrain3D 的 region 必须盖住整个世界和整条赛道。
# 盖不住的话世界边上没有地形（渲染成 y=0 的假平地），路面会浮起来 —— 画面上就是「路不见了」。
test_terrain_cover:
	@$(call RUN_GATE,test_terrain_cover,)

# 路面抓地力门禁：柏油段必须真的比土路更抓地（权重 / 接线 / 轮胎物理三段）。
test_surface_grip:
	@$(call RUN_GATE,test_surface_grip,--fixed-fps 60)

# 网格绕序门禁：MeshBuilder 的绕序必须符合 Godot 的正面剔除约定（顺时针为正面）。
# 绕序写反不是「看着怪」，是背面剔除把近侧半面整片剔掉 —— 跳板的坡面会消失。
test_mesh_winding:
	@$(call RUN_GATE,test_mesh_winding,)

# 模型地图门禁：真实几何体地图（external_model）的路面必须跟中心线严丝合缝。
# 对不齐的后果是硬伤：车出生在路面下方（路不见了），或者路面高度跟
# 抓地力判定用的中心线高度不一致（车在柏油上却按土路算摩擦）。
test_model_map:
	@$(call RUN_GATE,test_model_map,--fixed-fps 60)

# 跳板弹道门禁：落点必须和解析解一致（数值解算错不会报错，只会默默放错跳板）。
test_jump_ballistic:
	@$(call RUN_GATE,test_jump_ballistic,)

# 车轮抓地门禁：轮胎射线必须能打到道具层（跳板），坡上必须有轮胎着地。
test_wheel_grip:
	@$(call RUN_GATE,test_wheel_grip,--fixed-fps 60)

# 车轮贴合门禁：轮子的视觉位置必须落在车模的轮眉里。
# 偏了就是「轮胎戳进车身」—— 车体原点跟车模的地面差了一点就会这样。
test_wheel_fit:
	@$(call RUN_GATE,test_wheel_fit,--fixed-fps 60)

# 落地门禁：车从空中落下来不许陷进路面或者卡死。
# 物理相关的门禁必须带 --fixed-fps 60（GEVP 的悬挂按 delta 算，步长会直接影响力）。
test_landing:
	@$(call RUN_GATE,test_landing,--fixed-fps 60)

# 赛道封闭门禁：赛道两边必须全程封闭，护栏不能横进任何一条路。
# 护栏是唯一挡车的东西 —— 墙上有个洞，车就开出去了。
test_track_enclosure:
	@$(call RUN_GATE,test_track_enclosure,)

# 车辆稳定性门禁：手刹漂移角稳得住 / 松手刹救得回来 / 停稳不倒车 / 侧倾不翻车。
test_stability:
	@$(call RUN_GATE,test_stability,--fixed-fps 60)

test_race:
	@$(call RUN_GATE,test_race,--fixed-fps 60)

# 道具碰撞门禁：车撞到障碍物不能穿过去。
test_prop_collision:
	@$(call RUN_GATE,test_prop_collision,--fixed-fps 60)

# 护栏坡度门禁：护栏必须跟着路面坡度走，不能在斜坡上变成一级级台阶。
test_prop_slope:
	@$(call RUN_GATE,test_prop_slope,--fixed-fps 60)

test_audio:
	@$(call RUN_GATE,test_audio,--fixed-fps 60)

test_menu:
	@$(call RUN_GATE,test_menu,--fixed-fps 60)

test_menu_flow:
	@$(call RUN_GATE,test_menu_flow,--fixed-fps 60)

test_pause_menu:
	@$(call RUN_GATE,test_pause_menu,--fixed-fps 60)

test_pause_flow:
	@$(call RUN_GATE,test_pause_flow,--fixed-fps 60)

# 拆卸窗口门禁：比赛中途返回主菜单时，引用已经置空但节点还没释放，
# 这半帧里不许有节点回调到已置空的引用（撞上 null）。
test_teardown_window:
	@$(call RUN_GATE,test_teardown_window,--fixed-fps 60)

# 地形相机门禁：Terrain3D 活着就必须有相机 —— 相机没了它会报
# "Cannot find clipmap target or active camera"。
test_terrain_camera:
	@$(call RUN_GATE,test_terrain_camera,--fixed-fps 60)

test_i18n:
	@$(call RUN_GATE,test_i18n,--fixed-fps 60)

# 相机门禁：视角切得到、FOV 不随速度变、第一人称藏车身 + 机位距离恒定。
test_camera:
	@$(call RUN_GATE,test_camera,--fixed-fps 60)

# 选车预览门禁：预览面板跟着焦点换车。
test_previews:
	@$(call RUN_GATE,test_previews,--fixed-fps 60)

# 小地图投影门禁：车头朝上 + 跟随窗口的方向 / 比例 / 视点偏移。
# 纯数学，不跑物理 —— 投影错了不会报错，只是「看着别扭」，所以必须断言。
test_minimap:
	@$(call RUN_GATE,test_minimap,)

# 检查点门禁：门位布局（漏检查点是静默失败，必须钉住）
test_checkpoints:
	@$(call RUN_GATE,test_checkpoints,)

# 时间赛门禁：只有玩家一辆车、无对手、不排名次、计时正常。
test_time_trial:
	@$(call RUN_GATE,test_time_trial,--fixed-fps 60)

# 引擎调教门禁：四套调教的参数、齿比折算、难度倍率、菜单接线。
test_vehicle_tuning:
	@$(call RUN_GATE,test_vehicle_tuning,--fixed-fps 60)

# AI 橡皮筋门禁：进度差 → 速度系数的映射 + 物理上限封顶。
test_ai_rubber_band:
	@$(call RUN_GATE,test_ai_rubber_band,--fixed-fps 60)

# AI 长跑门禁：整场 200 秒不能有车永久卡死。
# 短跑门禁抓不到「多圈后车头横在赛道上」那类死锁，见脚本头部说明。
test_ai_long_run:
	@$(call RUN_GATE,test_ai_long_run,--fixed-fps 60)

test_ai_seeds:
	@$(call RUN_GATE,test_ai_seeds,--fixed-fps 60)

test_ai_hard_track:
	@$(call RUN_GATE,test_ai_hard_track,--fixed-fps 60)

test_ai_safety:
	@$(call RUN_GATE,test_ai_safety,--fixed-fps 60)

# ─────────────────────────────────────────────────────────────
# 诊断脚本：只打印，不判红
# ─────────────────────────────────────────────────────────────

bench:
	@mkdir -p $(LOG_DIR)
	@echo "── 操控手感基准 ──"
	@$(GODOT) --headless --fixed-fps 60 --path . -s res://tools/bench_handling.gd 2>&1 | tee $(LOG_DIR)/bench_handling.log

diag:
	@$(MAKE) --no-print-directory $(DIAGS)

diag-list:
	@for t in $(DIAGS); do echo "  $$t"; done

diag_cars:
	@$(GODOT) --headless --path . -s res://tools/diag_cars.gd 2>&1 | tee $(LOG_DIR)/diag_cars.log

diag_terrain_fit:
	@mkdir -p $(LOG_DIR)
	@$(GODOT) --headless --fixed-fps 60 --path . -s res://tools/diag_terrain_fit.gd 2>&1 | tee $(LOG_DIR)/diag_terrain_fit.log

diag_track_bands:
	@mkdir -p $(LOG_DIR)
	@$(GODOT) --headless --path . -s res://tools/diag_track_bands.gd 2>&1 | tee $(LOG_DIR)/diag_track_bands.log

diag_track_profile:
	@mkdir -p $(LOG_DIR)
	@$(GODOT) --headless --path . -s res://tools/diag_track_profile.gd 2>&1 | tee $(LOG_DIR)/diag_track_profile.log

# 赛道平面走向图：把菜单里三张图各画一张 PNG（主线 + 分叉 + 跳板 + 盆地边界），
# 并打印几何指标（长度 / 最紧弯 / 最大纵坡 / 高差）。
# 调生成器参数时先跑这个看「这条赛道长什么样」。
diag_track_plan:
	@mkdir -p $(LOG_DIR)
	@$(GODOT) --headless --path . -s res://tools/diag_track_plan.gd 2>&1 | tee $(LOG_DIR)/diag_track_plan.log

# 道具布点诊断：每类生成多少 / 离赛道多远 / 有没有互相穿插 / 有没有悬空。
# 碰撞门禁只验「撞得到」，验不了「摆得对不对」，这个脚本补上那一半。
diag_props:
	@mkdir -p $(LOG_DIR)
	@$(GODOT) --headless --fixed-fps 60 --path . -s res://tools/diag_props.gd 2>&1 | tee $(LOG_DIR)/diag_props.log

# 橡皮筋端到端效果：AI 在「玩家领先」与「玩家同步」两种设定下差多少。
diag_rubber_band_effect:
	@mkdir -p $(LOG_DIR)
	@$(GODOT) --headless --fixed-fps 60 --path . -s res://tools/diag_rubber_band_effect.gd 2>&1 | tee $(LOG_DIR)/diag_rubber_band_effect.log

# 落地抖动诊断：车从高处落地时的逐帧数据（回弹 / 弹跳次数 / 俯仰侧倾 / 底盘蹭地），
# 外加「换车重 / 换落地姿态」的对比 —— 用来分清是重量问题还是悬挂问题。
# 只出数据，不判红（判红的是 test_landing）。
diag_bounce:
	@mkdir -p $(LOG_DIR)
	@$(GODOT) --headless --fixed-fps 60 --path . -s res://tools/diag_bounce.gd 2>&1 | tee $(LOG_DIR)/diag_bounce.log

# AI 难度档位调参：扫 (安全系数 × 轮胎 grip)，输出圈速 / 峰值侧滑角 / 救援次数。
# 改 scripts/game_difficulty.gd 的档位表之前先跑这个扫表。
tune_ai_tier:
	@mkdir -p $(LOG_DIR)
	@$(GODOT) --headless --fixed-fps 60 --path . -s res://tools/tune_ai_tier.gd 2>&1 | tee $(LOG_DIR)/tune_ai_tier.log

# ─────────────────────────────────────────────────────────────
# 开发
# ─────────────────────────────────────────────────────────────

run:
	$(GODOT) --path .

editor:
	$(GODOT) --editor --path .

import:
	$(GODOT) --headless --import --path .

# 更新 TailsLab（tools/tailslab 的 submodule）并重放本地补丁。
# 上游有 10 处 Python 2 的 except 语法残留，不打补丁连 import 都过不去。
update_tailslab:
	@tools/update_tailslab.sh

# 只看上游有没有更新，不动工作区
check_tailslab:
	@tools/update_tailslab.sh --check

# 出一张行驶中的截图。FILE 与 DELAY 可覆盖：
#   make screenshot FILE=/tmp/play.png DELAY=26
FILE ?= /tmp/play.png
DELAY ?= 26
screenshot:
	$(GODOT) --path . --shot $(FILE) $(DELAY) --autodrive
	@echo "✓ 截图已保存到 $(FILE)"

# ─────────────────────────────────────────────────────────────
# 打包
# ─────────────────────────────────────────────────────────────

# 导出模板不在仓库里，需要单独装：
#   编辑器 → 编辑器 → 管理导出模板 → 下载并安装
# 对应版本：4.7.2.stable
export: export-windows export-macos export-linux
	@echo ""
	@echo "✓ 三个平台导出完成，产物在 build/"

export-windows:
	@mkdir -p build/windows
	$(GODOT) --headless --path . --export-release "Windows Desktop" build/windows/DirtRally.exe

export-macos:
	@mkdir -p build/macos
	$(GODOT) --headless --path . --export-release "macOS" build/macos/DirtRally.zip

export-linux:
	@mkdir -p build/linux
	$(GODOT) --headless --path . --export-release "Linux" build/linux/DirtRally.x86_64

# ─────────────────────────────────────────────────────────────
# 清理
# ─────────────────────────────────────────────────────────────

clean:
	rm -rf build
	@echo "✓ 已清理 build/"

clean-logs:
	rm -rf $(LOG_DIR)
	@echo "✓ 已清理门禁日志"

# distclean 会删掉 .godot/ 导入缓存 —— 下次要重新导入资源才能跑。
distclean: clean
	rm -rf .godot
	@echo "✓ 已清理 .godot/ 导入缓存（下次运行前先 make import）"

# 看看 Makefile 认到的是哪个 Godot
help-godot:
	@echo "GODOT = $(GODOT)"
	@$(GODOT) --version 2>&1 | tail -1
