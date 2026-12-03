extends SceneTree
## 地形贴合诊断：在真实地形上跑一段，测量各轮胎底与车身底相对地面高度，确认没有陷进地形。
##
## 这不是门禁，是**诊断脚本**：只打印数字，没有判据、没有退出码（永远返回 0）。
## 真正会判红的门禁是 tools/test_spawn_fit.gd（同样的量，但有判据）。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/diag_terrain_fit.gd

var _frame := 0
var car: RallyCar
var field: TerrainField
var path: TrackPath
var world: Dictionary = {}
var lib: MaterialLib
var _worst_tire := 0.0
var _worst_body := 0.0
var _samples := 0


func _initialize() -> void:
	lib = MaterialLib.new(20260901)
	field = TerrainField.new(20260901)
	path = TrackPath.generate(field, 20260901, 420, 95.0)
	world = WorldGen.build_terrain(field, path, lib, 320.0)

	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = world["shape"]
	body.add_child(cs)
	root.add_child(body)

	car = CarFactory.build_default(lib, "T")
	var idx := path.sample_count - 8
	var p := path.points[idx]
	var tan := path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state, world["heights"], world["res"], world["world_size"], p.x, p.z)
	car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z), path.surface_normal(idx))
	root.add_child(car)


func _process(delta: float) -> bool:
	_frame += 1
	if _frame < 30:
		return false
	# 简单自动驾驶：朝前方路径点打方向
	car.throttle = 1.0
	car.brake_input = 0.0
	var n := path.sample_count
	var idx := path.nearest_ahead(car.global_position.x, car.global_position.z, 0, 90)
	var aim := path.points[(idx + 16) % n]
	var to_aim := aim - car.global_position
	to_aim.y = 0.0
	var fwd := -car.global_transform.basis.z
	fwd.y = 0.0
	if to_aim.length_squared() > 0.01 and fwd.length_squared() > 0.001:
		var ang := atan2(fwd.cross(to_aim.normalized()).y, fwd.dot(to_aim.normalized()))
		car.steer = clampf(-ang * 2.0, -1.0, 1.0)

	if _frame % 30 == 0:
		_samples += 1
		var heights: PackedFloat32Array = world["heights"]
		var res: int = world["res"]
		var ws: float = world["world_size"]
		# 各轮胎底 vs 该处地面
		for w in car.get_children():
			if w is VehicleWheel3D:
				var mi := w.get_child(0) as MeshInstance3D
				# 用轮子自己的半径：车模每台车的轮子大小不一样
				var tire_bottom := mi.global_position.y - (w as VehicleWheel3D).wheel_radius
				var ground := WorldGen.sample_height(heights, res, ws, mi.global_position.x, mi.global_position.z)
				var sink := ground - tire_bottom
				if sink > _worst_tire:
					_worst_tire = sink
		# 车身四角最低点 vs 地面
		var body_clear := 999.0
		# 碰撞盒底面四角（局部 y=0.38，与可见底盘同高）
		for sx in [-0.9, 0.9]:
			for sz in [-1.95, 1.95]:
				var corner := car.global_position + car.global_transform.basis * Vector3(sx, 0.38, sz)
				var g2 := WorldGen.sample_height(heights, res, ws, corner.x, corner.z)
				body_clear = minf(body_clear, corner.y - g2)
		if body_clear < _worst_body:
			_worst_body = body_clear
		print("  帧%4d 速度%5.1f  轮胎最大陷入=%+.3f  车身离地最小=%+.3f" % [
			_frame, car.speed, _worst_tire, body_clear])

	if _frame > 600:
		print("=== 汇总 ===")
		print("采样点: %d" % _samples)
		print("轮胎最大陷入地面: %+.4f m  (负值=悬空，正值=埋入)" % _worst_tire)
		print("车身离地最小间隙: %+.4f m  (负值=车身穿地)" % _worst_body)
		quit()
		return true
	return false
