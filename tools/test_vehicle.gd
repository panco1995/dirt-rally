extends SceneTree
## 车辆物理自检：油门是否生效、转向符号约定、刹车距离。
## 运行: godot --headless --path . -s res://tools/test_vehicle.gd

var _frame := 0
var car: RallyCar
var _yaw0 := 0.0
var _fwd0 := Vector3.ZERO
var _pos0 := Vector3.ZERO


func _initialize() -> void:
	var floor_body := StaticBody3D.new()
	floor_body.name = "Floor"
	var cs := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(600, 10, 600)
	cs.shape = shape
	cs.position = Vector3(0, -5, 0)
	floor_body.add_child(cs)
	root.add_child(floor_body)

	var lib := MaterialLib.new(4321)
	car = CarFactory.build_car(lib, Color(0.9, 0.2, 0.1), "TestCar")
	car.reset_to(Vector3(0, 0.15, 0), 0.0)
	root.add_child(car)


func _process(_delta: float) -> bool:
	_frame += 1
	match _frame:
		5:
			car.throttle = 1.0
			print("== 第5帧：踩油门 ==")
		140:
			print("== 135帧后 ==  速度=%.2f m/s (%.0f km/h)  位置=%v  离地高度=%.3f" % [
				car.speed, car.speed * 3.6, car.global_position, car.global_position.y])
			_yaw0 = car.global_rotation.y
			_fwd0 = -car.global_transform.basis.z
			_pos0 = car.global_position
			car.steer = 1.0
			print("== 第140帧：向右打方向（steer=+1）==")
		260:
			var yaw1 := car.global_rotation.y
			var fwd1 := -car.global_transform.basis.z
			print("== 转向结果 ==  yaw 变化=%.3f   前向量 %v -> %v" % [yaw1 - _yaw0, _fwd0, fwd1])
			if fwd1.x > _fwd0.x:
				print(">>> 结论：steer=+1 车辆向右转（Godot 转向角正方向=右）")
			else:
				print(">>> 结论：steer=+1 车辆向左转（Godot 转向角正方向=左）")
			car.steer = 0.0
			car.throttle = 0.0
			car.brake_input = 1.0
			_pos0 = car.global_position
			print("== 第260帧：全力刹车 ==")
		420:
			var d := car.global_position.distance_to(_pos0)
			print("== 刹车 160 帧后 ==  速度=%.2f  滑行距离=%.2f m" % [car.speed, d])
			quit()
			return true
	return false
