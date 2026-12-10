extends SceneTree
## 车轮抓地门禁：轮胎必须能咬住跳板。
##
## 缺陷背景：
##   车轮是 RayCast3D，collision_mask 默认只有第 1 层（地形）。
##   跳板是**道具**（第 2 层），轮胎的射线压根看不见它 ——
##   跳板表面离它下面的地形有 1.4 m，射线够不着地形，
##   于是坡上四轮全悬空：车是用底盘「蹭」上去的
##   （实测坡上减速 9.6 m/s²：只有底盘摩擦、没有轮胎力），
##   冲得不够快就停在坡顶下不来（四轮不着地、油门全开也不动），
##   而 AI 的救援又把车放回跳板顶 → 无限循环
##   （实测演示车在沙漠图卡死 40 s 以上，一圈都跑不完）。
##
## 怎么量（不靠眼睛）：
##   1. 四个车轮的 collision_mask 必须同时含地形层和道具层
##   2. 把一台**没人开**的车放到跳板坡面中间让它落稳：
##      必须**有轮胎着地**（grounded），而且车要骑在坡面上（不能掉到坡下 1.4 m 的地形里）。
##      「有没有轮胎着地」正是「轮胎能不能看见跳板」的直接证据 ——
##      看不见跳板时，轮子够不到坡下的地形，四轮全悬空。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_wheel_grip.gd

const TERRAIN_LAYER := 1        ## 地形碰撞层（跟 terrain3d_world.gd 一致）
const SETTLE_FRAMES := 40       ## 落稳要多少帧（0.67 s）
const MAX_SINK := 0.45          ## 车相对坡面的允许下沉（米）

var _main: Node3D
var _started := false
var _bad := 0
var _phase := 0
var _settle := 0
var _ramp_y := 0.0
var _car: RallyCar


func _initialize() -> void:
	print("=== 车轮抓地门禁 ===")
	print("  判据: 轮胎射线要能打到道具层；车在跳板坡面上必须有轮胎着地")
	_main = load("res://scenes/main.tscn").instantiate()
	root.add_child(_main)


func _process(_delta: float) -> bool:
	if not _started:
		if _main.get("player") == null or _main.get("_loading_layer") != null:
			return false
		_started = true
		_check_masks()
		_place_on_ramp()
		return false
	if _phase == 1:
		_settle += 1
		if _settle < SETTLE_FRAMES:
			return false
		_check_on_ramp()
		return true
	return false


## 判据 1：车轮射线要能打到道具层
func _check_masks() -> void:
	var player = _main.get("player")
	for w in player.wheel_array:
		var mask: int = w.collision_mask
		_ok((mask & TERRAIN_LAYER) != 0, "车轮 %s：collision_mask=%d 含地形层" % [w.name, mask])
		_ok((mask & PropFactory.LAYER_PROP) != 0,
			"车轮 %s：collision_mask=%d 含道具层 %d（否则轮胎看不见跳板）" % [
				w.name, mask, PropFactory.LAYER_PROP])


## 把一台**没人开**的车放到跳板坡面中间
## （用射线找坡面的真实高度，射线要能打到道具层）
func _place_on_ramp() -> void:
	var path: TrackPath = _main.get("path")
	var jumps: Array = path.jumps
	if jumps.is_empty():
		_bad += 1
		print("  ✗ 这张图上一个跳板都没有 —— 判据没法做")
		_phase = 2
		return
	var j: Dictionary = jumps[0]
	var xf: Transform3D = path.jump_xform(j)
	var length: float = xf.basis.z.length() * TrackPath.JUMP_LENGTH
	var mid: Vector3 = xf.origin + xf.basis.z.normalized() * (length * 0.5)
	var space := _main.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(
		Vector3(mid.x, xf.origin.y + 5.0, mid.z), Vector3(mid.x, xf.origin.y - 5.0, mid.z))
	q.collision_mask = TERRAIN_LAYER | PropFactory.LAYER_PROP
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		_bad += 1
		print("  ✗ 跳板坡面上打不到任何东西（跳板没摆出来？）")
		_phase = 2
		return
	_ramp_y = float(hit["position"].y)
	# 自造一台车：场上那几台在倒计时里被 AI 锁住（park），落不下去，
	# 测的就不是「轮胎能不能咬住跳板」而是「车有没有被冻住」。
	_car = CarFactory.build_default(_main.get("lib"), "GripTestCar")
	root.add_child(_car)
	var yaw := atan2(-xf.basis.z.x, -xf.basis.z.z)
	_car.place_on_ground(Vector3(mid.x, 0.0, mid.z), _ramp_y + 0.3, yaw, xf.basis.y)
	print("  · 车已放到跳板坡面中间（坡面高度 %.2f m）" % _ramp_y)
	_phase = 1


## 判据 2：坡面上必须有轮胎着地，车还得骑在坡上
func _check_on_ramp() -> void:
	var y: float = _car.global_position.y + RallyCar.REST_SAG
	_ok(_car.grounded, "坡面上有轮胎着地（grounded=%s）" % ("是" if _car.grounded else "否"))
	_ok(absf(y - _ramp_y) <= MAX_SINK, "车骑在坡面上：车底 %.2f m vs 坡面 %.2f m（差 %.2f，期望 ≤ %.2f）" % [
		y, _ramp_y, absf(y - _ramp_y), MAX_SINK])
	print("")
	if _bad == 0:
		print(">>> 车轮抓地门禁通过")
	else:
		print(">>> %d 项未通过" % _bad)
	quit(0 if _bad == 0 else 1)


func _ok(cond: bool, msg: String) -> void:
	if cond:
		print("  ✓ " + msg)
	else:
		_bad += 1
		print("  ✗ " + msg)
