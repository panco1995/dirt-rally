extends SceneTree
## 落地门禁：车从空中落下来，不许「陷进路面」或者卡死。
##
## 为什么这道门禁必须有：
##   落地 / 撞车会压穿悬挂。GEVP 把轮心**钉在支点高度不再下移**
##   （addons/gevp/scripts/wheel.gd 的 minf(0.0, -spring_current_length)），
##   于是**轮底陷入地面的深度 = 压穿量** —— 实测能到 40 cm 以上。
##
##   沉太深有三重后果，而且全是**静默**的：车照跑、别的门禁照过，
##   只有肉眼看得出「轮子陷进地里」或者「车卡在原地不动」。
##     1) 轮子的射线打空 → 轮胎力消失 → 车失控打滑
##     2) 底盘（离地 0.38 m）压在地面上 → 摩擦把它焊死 → 末态速度 0.00 m/s
##     3) 视觉上轮子整只陷进柏油里
##
## 场景跟真赛道对齐：
##   碰撞面顶面 y = 0        （Terrain3D / Jolt 高度场，轮胎射线打的就是它）
##   可见路面顶面 y = +LIFT  （RoadMesh.LIFT）
##   陷深 = 可见路面 − 轮底
##
## 落差取的是跳板高度那个量级：TrackPath.JUMP_HEIGHT = 1.4 m，
## 从跳板飞出去落地的落差就是 1.4 m 左右。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_landing.gd

## 落差（米）
const DROPS := [0.5, 1.0, 1.5]
## 落地后观察多少帧（60 fps → 3 秒）
const SETTLE := 180
## 落地过程中轮胎相对**可见路面**的最大下沉深度上限（米）
const MAX_SINK := 0.12
## 车身 y 的下限（米）：底盘碰撞盒底面在车体原点上方 0.38 m，
## 沉到 −0.38 就是底盘压在地面上了。这里留一截余量。
const BODY_FLOOR := -0.25
## 稳态陷深上限（米）：车静静停着时轮胎陷进可见路面的深度（= RoadMesh.LIFT）
const MAX_REST_SINK := 0.03
## 落地后的回弹幅度上限（米）：车身从最低点弹起来多少
const MAX_REBOUND := 0.25

var _car: RallyCar
var _wheels: Array = []
var _drop := 0.0
var _phase := 0        ## -1=静置 0=下落 1=记录
var _frame := 0
var _rec: Array = []
var _rest_sink := 0.0
var _settle_frames := 0
var _bad := 0
var _n := 0


func _initialize() -> void:
	print("=== 落地门禁 ===")
	print("  判据: 稳态陷深 ≤ %.0f mm；落地陷深 ≤ %.0f mm；车身不低于 %.0f mm；轮子全程接地；回弹 ≤ %.0f mm" % [
		MAX_REST_SINK * 1000.0, MAX_SINK * 1000.0, -BODY_FLOOR * 1000.0, MAX_REBOUND * 1000.0])
	print("")

	var lib := MaterialLib.new(20260901)
	# 地面碰撞体：顶面 y = 0
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400.0, 4.0, 400.0)
	cs.shape = box
	cs.position = Vector3(0.0, -2.0, 0.0)
	ground.add_child(cs)
	root.add_child(ground)

	_car = CarFactory.build_default(lib, "P")
	root.add_child(_car)
	for w: Variant in [_car.front_left_wheel, _car.front_right_wheel,
			_car.rear_left_wheel, _car.rear_right_wheel]:
		_wheels.append(w)

	_drop = DROPS[0]
	_phase = -1
	_car.reset_to(Vector3(0.0, 0.02, 0.0), 0.0)


func _process(_delta: float) -> bool:
	if _car == null:
		return true
	_frame += 1
	var touching := 0
	var deepest := -INF
	for w: Wheel in _wheels:
		if w.last_collider != null:
			touching += 1
		var bottom := w.wheel_node.global_position.y - w.tire_radius
		deepest = maxf(deepest, RoadMesh.LIFT - bottom)

	if _phase == -1:
		# 先让车自然落到静止，量稳态陷深
		if touching > 0 and _car.linear_velocity.length() < 0.05:
			# 再等 30 帧：Godot 的节点 _process 在 SceneTree._process **之后**才跑，
			# 第一帧读到的是上一帧的轮子位置（会误判成「轮子浮空 7.5 cm」）
			if _settle_frames < 30:
				_settle_frames += 1
				return false
			_rest_sink = deepest
			_check_rest()
			_start_drop()
		elif _frame > 600:
			_rest_sink = deepest
			_check_rest()
			_start_drop()
		return false

	if _phase == 0:
		if touching > 0:
			_phase = 1
			_frame = 0
		elif _frame > 900:
			_fail("落差 %.1f m：车根本没落地" % _drop)
			_next_drop()
		return false

	if _phase == 1:
		_rec.append({
			"y": _car.global_position.y,
			"touch": touching,
			"deep": deepest,
		})
		if _frame >= SETTLE:
			_check_drop()
			_next_drop()
	return false


## 稳态：车静静停着，轮胎陷进可见路面的深度 = RoadMesh.LIFT
func _check_rest() -> void:
	_n += 1
	if _rest_sink > MAX_REST_SINK:
		_bad += 1
		print("  ✗ 稳态陷深 %.3f m（上限 %.3f m）—— 路面抬太高，轮胎一直陷在柏油里" % [
			_rest_sink, MAX_REST_SINK])
	else:
		print("  ✓ 稳态陷深 %.3f m（= RoadMesh.LIFT %.3f，轮胎贴的是碰撞面）" % [
			_rest_sink, RoadMesh.LIFT])


func _check_drop() -> void:
	var max_sink := 0.0
	var min_y := INF
	var max_y := -INF
	var air_frames := 0
	for r: Dictionary in _rec:
		max_sink = maxf(max_sink, r["deep"])
		min_y = minf(min_y, r["y"])
		max_y = maxf(max_y, r["y"])
		if int(r["touch"]) == 0:
			air_frames += 1
	var end_y: float = _rec[_rec.size() - 1]["y"]
	var end_v := _car.linear_velocity.length()
	var rebound := max_y - min_y

	_n += 1
	var bad := false
	if max_sink > MAX_SINK:
		_bad += 1
		bad = true
		print("  ✗ 落差 %.1f m：陷深 %.3f m（上限 %.3f m）" % [_drop, max_sink, MAX_SINK])
	if min_y < BODY_FLOOR:
		_bad += 1
		bad = true
		print("  ✗ 落差 %.1f m：车身沉到 %.3f m（底盘离地只有 0.38 m，撞地了）" % [
			_drop, min_y])
	if air_frames > 0:
		_bad += 1
		bad = true
		print("  ✗ 落差 %.1f m：有 %d 帧四个轮子的射线全打空（轮胎力消失，车会失控）" % [
			_drop, air_frames])
	if rebound > MAX_REBOUND:
		_bad += 1
		bad = true
		print("  ✗ 落差 %.1f m：回弹 %.3f m（上限 %.3f m）—— 车被弹飞了" % [
			_drop, rebound, MAX_REBOUND])
	print("     落差 %.1f m：陷深 %.3f  最低车身 %.3f  回弹 %.3f  末态车身 %.3f  末态速度 %.3f%s" % [
		_drop, max_sink, min_y, rebound, end_y, end_v,
		"   ← 不合格" if bad else ""])


func _start_drop() -> void:
	_rec.clear()
	_frame = 0
	_phase = 0
	_car.reset_to(Vector3(0.0, _drop, 0.0), 0.0)
	_car.linear_velocity = Vector3.ZERO
	_car.angular_velocity = Vector3.ZERO


func _next_drop() -> void:
	var idx := DROPS.find(_drop)
	if idx < 0 or idx + 1 >= DROPS.size():
		print("")
		print("=== 汇总 ===")
		print("  不合格: %d / %d" % [_bad, _n])
		quit(0 if _bad == 0 else 1)
		return
	_drop = DROPS[idx + 1]
	_start_drop()


func _fail(msg: String) -> void:
	_n += 1
	_bad += 1
	print("  ✗ %s" % msg)
