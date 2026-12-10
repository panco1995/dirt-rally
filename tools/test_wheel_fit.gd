extends SceneTree
## 车轮贴合门禁：轮子的**视觉位置**必须落在车模的轮眉里，不能穿模到车身。
##
## 背景：车体原点一度压在地面下 9 cm（旧车手工建模时代的下沉量，换 FBX 车模
## 后没跟着改），而轮子按「原 + 半径 + 悬挂压缩量」摆 →
## 轮心比车模的轮眉高 9 cm，轮胎顶部直接戳进车身。
## 悬挂一压缩（重力一作用）错位更明显，所以「有重力的时候」看得最清楚。
##
## 判据（车在平地上沉降 3 秒后）：
##   1. 每个轮子的视觉轮心（车体局部）== 车模的轮心高度（≤ 2 cm）
##      —— 这一条就是「穿模」本身：轮心偏了，轮子就跟轮眉错位
##   2. 胎底落在地面上（± 2 cm）
##   3. 车身最低点在地面之上（≥ -1 cm，不能埋进地里）
##   4. 底盘碰撞盒底面离地 ≥ 0.30 m
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_wheel_fit.gd

const MAX_CENTER_ERR := 0.02    ## 轮心与车模轮心的高度差上限（米）
const MAX_BOTTOM_ERR := 0.02    ## 胎底与地面的高度差上限（米）
const MIN_BODY_CLEAR := -0.01   ## 车身最低点允许低于地面这么多（米）
const MIN_CHASSIS_CLEAR := 0.30 ## 底盘碰撞盒底面离地下限（米）
const SETTLE_FRAMES := 180      ## 沉降帧数（60 fps → 3 秒，让重力把悬挂压到位）


func _initialize() -> void:
	print("=== 车轮贴合门禁（沉降 %d 帧）===" % SETTLE_FRAMES)
	var fails: Array[String] = []

	# 平整地面
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400.0, 4.0, 400.0)
	cs.shape = box
	cs.position = Vector3(0, -2.0, 0)
	ground.add_child(cs)
	root.add_child(ground)

	var lib := MaterialLib.new(20260901)
	var model := CarModel.get_model(CarFactory.DEFAULT_MODEL, CarFactory.DEFAULT_YAW)
	var car := CarFactory.build_car(lib, model, "Car")
	car.place_on_ground(Vector3.ZERO, 0.0, 0.0)
	root.add_child(car)

	for i in SETTLE_FRAMES:
		await process_frame

	# --- 1) 轮心 vs 车模轮心 ---
	# 车模的轮心高（CarModel 的坐标：地面 y=0）
	var model_centers := {}
	for s in model.wheels:
		model_centers[CarFactory._wheel_name(s)] = s.center.y
	print("--- 轮心与车模轮心的差 ---")
	for w in car.wheel_array:
		var vis: Node3D = w.wheel_node
		var local_y: float = w.position.y + vis.position.y
		var want: float = float(model_centers.get(w.name, -999.0))
		var err := absf(local_y - want)
		print("  %-8s 视觉轮心 %.3f  车模轮心 %.3f  差 %+.3f m" % [
			w.name, local_y, want, local_y - want])
		if err > MAX_CENTER_ERR:
			fails.append("%s 的轮心比车模轮眉高/低 %.3f m（上限 %.2f）—— 轮子会穿模到车身" % [
				w.name, local_y - want, MAX_CENTER_ERR])

	# --- 2) 胎底 vs 地面 ---
	print("--- 胎底与地面 ---")
	for w in car.wheel_array:
		var vis: Node3D = w.wheel_node
		var bottom: float = vis.global_position.y - w.tire_radius
		print("  %-8s 胎底 y=%+.3f" % [w.name, bottom])
		if absf(bottom) > MAX_BOTTOM_ERR:
			fails.append("%s 的胎底离地 %+.3f m（上限 ±%.2f）—— 轮子悬空或陷进地里" % [
				w.name, bottom, MAX_BOTTOM_ERR])

	# --- 3) 车身最低点 vs 地面 ---
	var body_node: Node3D = car.get_node_or_null("Body") as Node3D
	if body_node == null:
		fails.append("车上没有 Body 节点")
	else:
		var body_box := AABB()
		var first := true
		for c in body_node.get_children():
			var mi := c as MeshInstance3D
			if mi == null:
				continue
			var wb: AABB = mi.global_transform * mi.mesh.get_aabb()
			if first:
				body_box = wb
				first = false
			else:
				body_box = body_box.merge(wb)
		print("--- 车身 ---")
		print("  车身下沿 y=%+.3f   底盘碰撞盒底面 y=%+.3f" % [
			body_box.position.y, _chassis_bottom(car)])
		if body_box.position.y < MIN_BODY_CLEAR:
			fails.append("车身下沿 %+.3f m 低于地面（允许到 %+.2f）—— 车身埋进地里" % [
				body_box.position.y, MIN_BODY_CLEAR])
		var cb := _chassis_bottom(car)
		if cb < MIN_CHASSIS_CLEAR:
			fails.append("底盘碰撞盒底面离地 %.3f m（下限 %.2f）—— 底盘太贴地" % [
				cb, MIN_CHASSIS_CLEAR])

	print("")
	if fails.is_empty():
		print("=== 通过 ===")
		quit(0)
	else:
		print("=== 未通过（%d 项）===" % fails.size())
		for f in fails:
			print("  - %s" % f)
		quit(1)


## 底盘碰撞盒底面离地高度（世界）
func _chassis_bottom(car: RallyCar) -> float:
	for c in car.get_children():
		var cs := c as CollisionShape3D
		if cs == null:
			continue
		var bx := cs.shape as BoxShape3D
		if bx == null:
			continue
		return car.global_position.y + cs.position.y - bx.size.y * 0.5
	return -999.0
