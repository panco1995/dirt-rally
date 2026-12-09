extends SceneTree
## 小地图「跟随窗口（车头朝上）」的投影门禁。
##
## 为什么要有这个门禁：投影错了**不会报任何错** ——
## 地图转反了、车标跑到角落、比例差一倍，画面看着别扭但程序完全正常。
## 这类「只有看图才能发现」的错误必须用断言钉住。
##
## 判据：
##   1) 车头方向永远映射到屏幕上方（车头朝上）；车头右侧永远在屏幕右边
##   2) 北向在四个朝向下都落在正确的一侧（转向时地图跟着转对方向）
##   3) 比例：面板内宽对应 MAP_RANGE 米，边缘点正好落在面板边缘
##   4) 视点中心 = 车 + 前向 × LOOK_AHEAD（车标因此落在面板中心偏下）
##   5) 真实赛道上：车前方 50 m 的路面点落在屏幕上方、且在面板内
##
## 跑法: godot --headless --path . -s res://tools/test_minimap.gd
##
## 注意：断言必须在 _process 里跑（第一帧）——
## `_initialize()` 阶段 root 还没进场景树，节点的 global_transform 读不出来。

const Cases := preload("res://tools/gate_cases.gd")
const TOL := 0.01
const CAR_YAW := 0.7
const CAR_POS := Vector3(12.0, 0.0, -34.0)

var _bad := 0
var _frame := 0
var _car: RallyCar
var _hud: RaceHUD
var _path: TrackPath


## 只给 HUD 提供一个 transform 的替身车，不要物理。
##
## 不能直接用 RallyCar.new()：GEVP 的 Vehicle 在 _ready 里会 initialize()，
## 硬依赖四个轮子（front_left_wheel 等）。没有轮子 → calculate_center_of_gravity
## 读 null 的 position 直接报错。门禁要的是投影数学，不是车辆物理，
## 所以这里覆写 _ready 不调 super，GEVP 就不初始化（is_ready 保持 false，
## GEVP 的 _physics_process 第一行就 return），车体纯粹当坐标架用。
class MapCar extends RallyCar:
	func _ready() -> void:
		pass


func _initialize() -> void:
	_path = Cases.build_path(Cases.menu_case("desert"))
	_car = MapCar.new()
	_car.transform = Transform3D(Basis(Vector3.UP, CAR_YAW), CAR_POS)
	root.add_child(_car)
	_hud = RaceHUD.new()
	_hud.player = _car
	root.add_child(_hud)


func _process(_delta: float) -> bool:
	if _frame > 0:
		return true
	_frame = 1
	# HUD 自己的 _process 可能还没轮到，先手动更新一次视点
	_hud.update_map_view()
	print("=== 小地图（跟随窗口 / 车头朝上）投影校验 ===")
	_test_direction()
	_test_north()
	_test_scale()
	_test_clip()
	_test_no_canvas_transform()
	_test_view_center()
	_test_road_layer_order()
	_test_real_track()
	print("")
	if _bad == 0:
		print(">>> 小地图投影全部通过")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)
	return true


func _ok(cond: bool, title: String, detail: String = "") -> void:
	if cond:
		print("  ✓ %s" % title)
		return
	_bad += 1
	print("  ✗ %s   %s" % [title, detail])


## 1) 车头朝上：车头方向 → 屏幕上方；车头右侧 → 屏幕右边
func _test_direction() -> void:
	for yaw: float in [0.0, PI * 0.5, PI, -PI * 0.5, 2.3]:
		var fwd := Vector2(-sin(yaw), -cos(yaw))
		var v := RaceHUD.map_project(fwd * 50.0, Vector2.ZERO, yaw, 1.0)
		_ok(absf(v.x) < TOL and v.y < -1.0,
			"车头方向落在屏幕上方 (yaw=%.2f)" % yaw, "实际 (%.2f, %.2f)" % [v.x, v.y])
		var right := Vector2(cos(yaw), -sin(yaw))
		var r := RaceHUD.map_project(right * 50.0, Vector2.ZERO, yaw, 1.0)
		_ok(absf(r.y) < TOL and r.x > 1.0,
			"车头右手边落在屏幕右边 (yaw=%.2f)" % yaw, "实际 (%.2f, %.2f)" % [r.x, r.y])


## 2) 北向：地图转 yaw 之后，世界正北（-Z）落在屏幕的 (sin yaw, -cos yaw) 方向
func _test_north() -> void:
	for yaw: float in [0.0, PI * 0.5, PI, -PI * 0.5, 2.3]:
		var n := RaceHUD.map_project(Vector2(0.0, -1.0) * 50.0, Vector2.ZERO, yaw, 1.0)
		var want := Vector2(sin(yaw), -cos(yaw)) * 50.0
		_ok(n.distance_to(want) < 0.05,
			"北向位置正确 (yaw=%.2f)" % yaw,
			"实际 (%.2f, %.2f) 期望 (%.2f, %.2f)" % [n.x, n.y, want.x, want.y])


## 3) 比例：圆的直径对应 MAP_RANGE 米；边缘点正好在圆边上
func _test_scale() -> void:
	var k := RaceHUD.MAP_PANEL / RaceHUD.MAP_RANGE
	_ok(absf(_hud.view_scale() - k) < TOL,
		"比例 = 圆直径 / 范围 (%.3f px/m)" % k, "实际 %.3f" % _hud.view_scale())
	var half_m := RaceHUD.MAP_RANGE * 0.5
	var edge := RaceHUD.map_project(Vector2(half_m, 0.0), Vector2.ZERO, 0.0, k)
	_ok(absf(absf(edge.x) - RaceHUD.MAP_RADIUS) < TOL,
		"范围边缘正好落在圆边上", "实际 %.2f px，期望 %.2f px" % [absf(edge.x), RaceHUD.MAP_RADIUS])


## 4) 圆裁剪：线段要裁在圆里（不裁的话画到圆外的路会挂到 3D 画面上）
func _test_clip() -> void:
	var c := Vector2.ZERO
	var r := 100.0
	# 完全在圆外的线段 → 空
	var out := RaceHUD.clip_to_circle(Vector2(200, 0), Vector2(300, 0), c, r)
	_ok(out.size() == 0, "圆外的线段被裁掉", "实际 %d 个点" % out.size())
	# 横穿圆心的线段 → 保留 [-100, 100]
	var seg := RaceHUD.clip_to_circle(Vector2(-200, 0), Vector2(200, 0), c, r)
	_ok(seg.size() == 2 and absf(seg[0].x + r) < 0.5 and absf(seg[1].x - r) < 0.5,
		"横穿圆心的线段裁成 [-r, r]", "实际 %s" % str(seg))
	# 只有一端在圆内 → 保留圆内那一段
	var half_seg := RaceHUD.clip_to_circle(Vector2(0, 0), Vector2(200, 0), c, r)
	_ok(half_seg.size() == 2 and absf(half_seg[0].x) < 0.5 and absf(half_seg[1].x - r) < 0.5,
		"一端在圆内的线段只留圆内那段", "实际 %s" % str(half_seg))
	# 整段在圆内 → 原样保留
	var inside := RaceHUD.clip_to_circle(Vector2(-10, 0), Vector2(10, 0), c, r)
	_ok(inside.size() == 2 and absf(inside[0].x + 10) < 0.5 and absf(inside[1].x - 10) < 0.5,
		"圆内的线段原样保留", "实际 %s" % str(inside))


## 5) 不许用 draw_set_transform
##
## 它跟当前 transform **相乘**（不是赋值）—— 「先设变换、再设回单位变换」
## 根本重置不掉，transform 会一帧帧累加，结果：
##   - 地形底图被画到错位的地方 → 屏幕上多一个会跟着地图旋转的黑圆
##   - 残留的 transform 还会污染同一帧后面的绘制（小地图黑底也跑偏）
## 这个 bug 出过一次（玩家报「小地图旁边有个黑圆」），所以钉死：
## 小地图一律自己算屏幕坐标，不碰 canvas transform。
func _test_no_canvas_transform() -> void:
	var f := FileAccess.open("res://scripts/hud.gd", FileAccess.READ)
	if f == null:
		_ok(false, "读得到 scripts/hud.gd")
		return
	# 只看代码行（注释里可以写这个名字 —— 注释里正好要解释为什么不用它）
	var hits := 0
	for line in f.get_as_text().split("\n"):
		if line.strip_edges().begins_with("#"):
			continue
		if line.contains("draw_set_transform"):
			hits += 1
	_ok(hits == 0,
		"HUD 里没有 draw_set_transform（它跟当前 transform 相乘，重置不掉）",
		"代码里有 %d 处" % hits)


## 6) 视点：中心 = 车 + 前向 × LOOK_AHEAD；车标落在面板中心偏下
func _test_view_center() -> void:
	_hud.update_map_view()
	var fwd := Vector2(-sin(CAR_YAW), -cos(CAR_YAW))
	var want := Vector2(CAR_POS.x, CAR_POS.z) + fwd * RaceHUD.MAP_LOOK_AHEAD
	_ok(_hud.view_center().distance_to(want) < 0.01,
		"视点中心 = 车 + 前向 × %.0f m" % RaceHUD.MAP_LOOK_AHEAD,
		"实际 %s 期望 %s" % [str(_hud.view_center()), str(want)])
	_ok(absf(_hud.view_yaw() - CAR_YAW) < 0.001,
		"视点旋转角 = 车的 yaw", "实际 %.3f 期望 %.3f" % [_hud.view_yaw(), CAR_YAW])
	# 车标相对面板中心：往下偏 LOOK_AHEAD × k（前方因此看得更多）
	var k := _hud.view_scale()
	var off := RaceHUD.map_project(Vector2(CAR_POS.x, CAR_POS.z), _hud.view_center(), _hud.view_yaw(), k)
	_ok(off.x > -TOL and absf(off.y - RaceHUD.MAP_LOOK_AHEAD * k) < 0.1,
		"车标落在面板中心偏下 %.0f px" % (RaceHUD.MAP_LOOK_AHEAD * k),
		"实际 (%.2f, %.2f)" % [off.x, off.y])


## 7) 路口不能横着冒出「一条线」
##
## 路肩（11 px）比路面（8 px）宽一圈。两条路在岔口是重叠的，
## 如果一条边一层地画（分叉画完再画主线），后画的那层路肩会切在前一条的路面上，
## 在分叉路口留下一条横穿道路的深色细线 —— 玩家以为前面被什么东西挡住了。
##
## 正确顺序：所有边的路肩先画，所有边的路面后画（见 RaceHUD.map_draw_order）。
## 这个 bug 不报任何错，只看图才能发现，所以钉死。
func _test_road_layer_order() -> void:
	var order := RaceHUD.map_draw_order(3)
	_ok(order.size() == 6, "3 条边 → 画 6 次（每边一次路肩 + 一次路面）",
		"实际 %d 次" % order.size())
	# 前一半必须全是路肩，后一半必须全是路面
	var half := order.size() / 2
	var first_all_shoulder := true
	var second_all_surface := true
	for i in half:
		if not bool(order[i]["wide"]):
			first_all_shoulder = false
	for i in range(half, order.size()):
		if bool(order[i]["wide"]):
			second_all_surface = false
	_ok(first_all_shoulder, "前半段全是深色路肩", "有路肩排到了后面")
	_ok(second_all_surface, "后半段全是浅色路面", "有路面排到了前面")
	# 每条边各出现两次：一次路肩一次路面
	var seen := {}
	var pair_ok := true
	for item in order:
		var e := int(item["edge"])
		if not seen.has(e):
			seen[e] = [false, false]
		seen[e][0 if bool(item["wide"]) else 1] = true
	for e in seen.keys():
		if not (seen[e][0] and seen[e][1]):
			pair_ok = false
	_ok(pair_ok and seen.size() == 3, "每条边都画了路肩和路面各一次",
		"实际 %s" % str(seen))


## 8) 真实赛道上：车前方 50 m 的路面点落在屏幕上方、且在面板内
func _test_real_track() -> void:
	var idx := 100
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var fwd := Vector2(tan.x, tan.z).normalized()
	var yaw := atan2(-fwd.x, -fwd.y)     ## 车头方向 = (-sin yaw, -cos yaw)
	var car_xz := Vector2(p.x, p.z)
	var k := _hud.view_scale()
	# 视点中心 = 车 + 前向 × LOOK_AHEAD
	var center := car_xz + fwd * RaceHUD.MAP_LOOK_AHEAD
	var ahead := car_xz + fwd * 50.0
	var off := RaceHUD.map_project(ahead, center, yaw, k)
	_ok(off.y < 0.0, "前方 50 m 的路面点在屏幕上方", "实际 (%.1f, %.1f)" % [off.x, off.y])
	_ok(absf(off.x) <= RaceHUD.MAP_RADIUS and absf(off.y) <= RaceHUD.MAP_RADIUS,
		"前方 50 m 的路面点在圆内",
		"实际 (%.1f, %.1f) 圆半径 %.1f" % [off.x, off.y, RaceHUD.MAP_RADIUS])
