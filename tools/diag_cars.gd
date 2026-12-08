extends SceneTree
## 车模体检表：跑一遍 CarModel 的加载 / 拆轮子 / 坐标换算，打印每台车的最终数据。
##
## 这些数字要盯的：
##   轮半径   视觉轮胎半径必须等于 VehicleWheel3D 的 wheel_radius，否则轮子会陷地 / 悬空
##   轮距/轴距 决定 VehicleWheel3D 的挂点位置
##   前后/左右 分类错了，AI 转向就会反
##   车身尺寸  用来生成碰撞盒
##
## 跑法: godot --headless --path . -s res://tools/diag_cars.gd

const CARS := [
	{"model": "res://bk_assets/models/cars/bmw-e30-car/bmw-e30-car_gltf_godot.glb", "yaw": 180.0},
	{"model": "res://bk_assets/models/cars/car-004-pourche-911-3d-model/car-004-pourche-911-3d-model_gltf_godot.glb",
		"yaw": 0.0},
	{"model": "res://bk_assets/models/cars/car-006-audi-rs6-avant-2020/car-006-audi-rs6-avant-2020_gltf_godot.glb",
		"yaw": -90.0},
]


func _initialize() -> void:
	print("=== 车模体检 ===")
	for c in CARS:
		_dump(str(c["model"]), float(c["yaw"]))
	print("=== 完 ===")
	quit()


func _dump(path: String, yaw: float) -> void:
	var t0 := Time.get_ticks_msec()
	var m := CarModel.get_model(path, yaw)
	if m == null:
		print("\n[%s] 载入失败" % path)
		return
	print("\n──────── %s ────────" % path.get_file())
	print("  载入耗时 %d ms" % (Time.get_ticks_msec() - t0))
	print("\n──────── %s ────────" % path.get_file())
	var b := m.body_aabb
	print("  车身 长=%.3f 宽=%.3f 高=%.3f  底=%.3f 顶=%.3f" % [
		b.size.z, b.size.x, b.size.y, b.position.y, b.position.y + b.size.y])
	print("  轮子数=%d" % m.wheels.size())
	var fl := 0.0
	var fr := 0.0
	var rl := 0.0
	var rr := 0.0
	for w in m.wheels:
		var spec := w as CarModel.WheelSpec
		var tag := "前" if spec.front else "后"
		tag += "左" if spec.left else "右"
		print("    %s  中心=(%+.3f, %+.3f, %+.3f)  半径=%.3f 宽=%.3f  三角=%d" % [
			tag, spec.center.x, spec.center.y, spec.center.z,
			spec.radius, spec.width, _tris(spec.mesh)])
		if spec.front and spec.left:
			fl = spec.center.x
		elif spec.front:
			fr = spec.center.x
		elif spec.left:
			rl = spec.center.x
		else:
			rr = spec.center.x
	var front_z := 0.0
	var rear_z := 0.0
	for w in m.wheels:
		var spec := w as CarModel.WheelSpec
		if spec.front:
			front_z = spec.center.z
		else:
			rear_z = spec.center.z
	print("  前轮距=%.3f  后轮距=%.3f  轴距=%.3f  车头在 -Z" % [
		absf(fl - fr), absf(rl - rr), absf(front_z - rear_z)])
	print("  轮半径范围=%.3f~%.3f" % [_min_r(m), _max_r(m)])


func _min_r(m: CarModel) -> float:
	var v := INF
	for w in m.wheels:
		v = minf(v, (w as CarModel.WheelSpec).radius)
	return v


func _max_r(m: CarModel) -> float:
	var v := 0.0
	for w in m.wheels:
		v = maxf(v, (w as CarModel.WheelSpec).radius)
	return v


func _tris(mesh: Mesh) -> int:
	var n := 0
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var idx := arrays[Mesh.ARRAY_INDEX] as PackedInt32Array
		n += idx.size() / 3
	return n
