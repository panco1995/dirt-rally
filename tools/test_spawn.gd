extends SceneTree
## 起跑位置自检：对比路径点高度、真实地形高度、路面带高度与车身/轮胎高度。

var _frame := 0
var car: RallyCar
var field: TerrainField
var path: TrackPath
var world: Dictionary = {}
var heights: PackedFloat32Array
var res: int
var ws: float
var start_pos := Vector3.ZERO


func _initialize() -> void:
	var lib := MaterialLib.new(20260901)
	field = TerrainField.new(20260901)
	path = TrackPath.generate(field, 20260901, 420, 95.0)
	world = WorldGen.build_terrain(field, path, lib, 320.0)
	heights = world["heights"]
	res = world["res"]
	ws = world["world_size"]

	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = world["shape"]
	body.add_child(cs)
	root.add_child(body)

	# 与 main.gd 完全一致的放置方式（贴地放置）
	var start_idx := path.sample_count - 8
	var sp := path.points[start_idx]
	var stan := path.tangent_at(start_idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state, heights, res, ws, sp.x, sp.z)
	start_pos = Vector3(sp.x, gy - RallyCar.REST_SAG, sp.z)
	car = CarFactory.build_car(lib, Color(0.9, 0.2, 0.1), "T")
	car.place_on_ground(Vector3(sp.x, 0, sp.z), gy, atan2(-stan.x, -stan.z), path.surface_normal(start_idx))
	root.add_child(car)

	var ground := WorldGen.place_height(root.get_world_3d().direct_space_state, heights, res, ws, sp.x, sp.z)
	print("=== 起跑点高度关系 ===")
	print("路径点 Y            = %.4f" % sp.y)
	print("真实地形 Y(碰撞面)   = %.4f   差值=%+.4f" % [ground, sp.y - ground])
	print("路面=地形同面, Y     = %.4f" % ground)
	print("车身初始原点 Y       = %.4f  (地面 - REST_SAG)" % start_pos.y)
	print("车身碰撞盒底(局部0.38)初始 = %.4f" % (start_pos.y + 0.38))


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame % 15 != 0:
		return false
	var ground := WorldGen.sample_height(heights, res, ws, car.global_position.x, car.global_position.z)
	# 胎底要与"轮子正下方"的地面比，而不是车中心处的地面（路面本身有坡度）
	var tire_sink := -999.0
	for w in car.get_children():
		if w is VehicleWheel3D:
			var mi := w.get_child(0) as MeshInstance3D
			var g := WorldGen.sample_height(heights, res, ws, mi.global_position.x, mi.global_position.z)
			tire_sink = maxf(tire_sink, g - (mi.global_position.y - RallyCar.WHEEL_RADIUS))
	var body_bottom := car.global_position.y + 0.38
	print("帧%3d  原点Y=%+.4f  胎底陷入=%+.4f  车身底离地=%+.4f  速度=%.1f" % [
		_frame, car.global_position.y, tire_sink, body_bottom - ground, car.speed])
	if _frame >= 90:
		quit()
		return true
	return false
