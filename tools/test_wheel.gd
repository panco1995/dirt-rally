extends SceneTree
## 车轮挂载几何自检：确认 VehicleWheel3D 节点原点的语义，以及车轮网格相对地面的实际高度。

var _frame := 0
var car: RallyCar


func _initialize() -> void:
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(400, 10, 400)
	cs.shape = shape
	cs.position = Vector3(0, -5, 0)
	floor_body.add_child(cs)
	root.add_child(floor_body)

	var lib := MaterialLib.new(2024)
	car = CarFactory.build_car(lib, Color.RED, "T")
	car.reset_to(Vector3(0, 0.2, 0), 0.0)
	root.add_child(car)


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame == 3:
		var ms: Array[String] = []
		for m in ClassDB.class_get_method_list("VehicleWheel3D"):
			ms.append(String(m["name"]))
		ms.sort()
		print("VehicleWheel3D 方法: ", ", ".join(ms))
		return false
	if _frame == 150:
		print("--- 静置 150 帧后（地面 y=0）---")
		print("车身原点 y = %.4f   （负值=车身相对轮胎下沉）" % car.global_position.y)
		for w in car.get_children():
			if w is VehicleWheel3D:
				var wheel := w as VehicleWheel3D
				var mi := wheel.get_child(0) as MeshInstance3D
				var mesh_y := mi.global_position.y
				print("  轮子节点 y=%.4f   网格中心 y=%.4f   胎底 y=%.4f   (胎底应≈0)" % [
					wheel.global_position.y, mesh_y, mesh_y - CarFactory.WHEEL_RADIUS])
		quit()
		return true
	return false
