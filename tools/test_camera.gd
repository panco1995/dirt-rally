extends SceneTree
## 相机门禁：视角切换 / FOV 恒定 / 车身显隐 + 机位距离恒定。
##
## 为什么合成一个：
##   两个门禁是「相机不许随手改」这件事的两面，合在一起才是完整的一套：
##     视角面：切得动、FOV 不随速度变、第一人称藏车身、名字齐全
##     距离面：镜头离车的距离恒等于视角表写死的值
##   分成两个门禁的话，改相机时容易只跑其中一个，漏掉另一半。
##
## 两段用的是**不同的场景**（视角面要真实的主场景，距离面要一马平川的试验场），
## 所以是两段独立测量，不是同一段测两遍。
##
## ── 视角面 ───────────────────────────────────────────────────────
## 为什么要有这个门禁：
##   早先的相机 FOV 是 66°→82° 跟着速度线性涨，高速时整个画面被拉宽，
##   看着像镜头在抖 —— 实际是 FOV 在动。这种问题在游戏里很难一眼看出是 bug，
##   很容易被当成「手感」慢慢改回去，所以在这里钉死：
##   **任何视角下 FOV 都必须等于视角表里写死的那个值。**
##
## 判据：
##   1. V 键能把视角依次轮完，且顺序跟视角表一致
##   2. 车速从 0 涨到高速的过程中，FOV 一动不动
##   3. 第一人称视角分两种：引擎盖**藏**住自己的车身，驾驶座**不藏**
##      （驾驶座就是要看方向盘和内饰的，藏了就只剩一块空地）
##   4. 每个视角都有可读的名字（i18n key 齐全）
##
## ── 距离面 ───────────────────────────────────────────────────────
## 为什么要有这个门禁：
##   早先的 follow 机位是在**世界坐标**里平滑机位
##   （_base_pos.lerp(want_pos, 1 - exp(-6.5·dt))）。
##   直线加速时 want_pos 以车速往前跑，_base_pos 追不上，
##   稳态滞后 = 车速 × 时间常数 = v / 6.5 米：
##     15.6 m/s 时水平距离 5.80 → 8.24 m
##     极速 33 m/s 时是 10.9 m —— 车在画面里小了一半。
##   这种问题看着像「速度感」，很容易被当成手感慢慢改回去，
##   所以在这里钉死：**任何车速下，距离都必须等于视角表里写死的值**。
##
## 判据：
##   1. 平整场地直线全油门（0 → 极速），距离恒等于视角表的值
##   2. 最高速时的距离不比起步时大（直白的「越跑越远」检查）
##   3. 车速真的拉起来了（不然判据 1 是空转）
##   4. 每个视角都要验：follow（追尾）、attached（引擎盖）、cockpit（驾驶座）都得恒定
##   5. 车全程在地面上 —— 掉出试验台的话样本是自由落体测的，结论是假的
##
## 测量用的是 CameraRig 实测的机位变换（focus_distance_h / focus_distance），
## 不是按公式反推的 —— 这样验的是真实行为，不是自己跟自己对答案。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_camera.gd

# --- 视角面 ---
const V_DRIVE_FRAMES := 420      ## 踩油门 7 s，把车速拉起来
const V_SPEED_SAMPLES := 8       ## 采几次速度 + FOV

# --- 距离面 ---
const D_DRIVE_FRAMES := 900      ## 每个视角直线全油门 15 s
const D_SAMPLE_EVERY := 15       ## 每 15 帧采一次
const D_PRINT_EVERY := 4         ## 每 4 个采样打一行（1 s 一行，别刷屏）
const D_TOL := 0.05              ## 允许偏差（米）
const D_MIN_TOP_SPEED := 20.0    ## 车速至少要到这个值，否则判据是空转

var _phase := 0                  ## 0 = 视角面  1 = 距离面
var _bad := 0

# --- 视角面的状态 ---
var _main: Node3D
var _v_frame := 0
var _v_started := false
var _v_samples: Array = []       ## FOV 采样：{速度: FOV}
var _v_seen: Dictionary = {}     ## 视角循环检查：{id: 是否出现过}
var _v_checked: Dictionary = {}  ## 已经核对过显隐的视角
var _v_throttle_down := false
var _v_ticks := 0                ## 比赛开始之后的帧数（倒计时期间按键不处理，阶段计时不能用帧号）
var _v_sample_no := 0            ## FOV 采样序号（用来轮换视角）
var _v_fov_bad := ""
var _v_body_bad := ""

# --- 距离面的状态 ---
var _d_frame := 0
var _d_car: RallyCar
var _d_cam: CameraRig
var _d_samples: Array = []
var _d_start := Vector3.ZERO     ## 发车点，用来算跑了多远
var _d_min_y := INF             ## 全程车身的最低高度（掉出试验台会掉下去）


func _initialize() -> void:
	print("=== 相机门禁 ===")
	print("  视角面: 视角轮得完   FOV 与速度无关   第一人称藏车身   名字齐全")
	print("  距离面: 任何车速下 镜头离车的距离都等于视角表写死的值")
	_main = load("res://scenes/main.tscn").instantiate()
	root.add_child(_main)


func _press_key(code: int) -> void:
	var down := InputEventKey.new()
	down.keycode = code
	down.physical_keycode = code
	down.pressed = true
	Input.parse_input_event(down)
	var up := InputEventKey.new()
	up.keycode = code
	up.physical_keycode = code
	up.pressed = false
	Input.parse_input_event(up)


## 按住一个键（只发按下，不发抬起）
func _hold_key(code: int) -> void:
	var down := InputEventKey.new()
	down.keycode = code
	down.physical_keycode = code
	down.pressed = true
	Input.parse_input_event(down)


func _process(_delta: float) -> bool:
	if _phase == 0:
		return _run_views()
	return _run_distance()


# ======================================================================
# 视角面
# ======================================================================

func _run_views() -> bool:
	if not _v_started:
		if _main.get("player") == null:
			return false
		_press_key(KEY_SPACE)
		if _main.get("_loading_layer") != null:
			return false
		_v_started = true
		return false

	_v_frame += 1
	var cam: CameraRig = _main.get("camera")
	var player: RallyCar = _main.get("player")
	if cam == null or player == null:
		return false

	# 倒计时期间 _handle_input 直接 return，按键是不处理的 —— 得等比赛真的开始
	var race = _main.get("race")
	if race != null and race.state != RaceManager.State.RACING:
		return false
	_v_ticks += 1

	# ── 阶段 A：用 V 键把两个视角轮一遍，记录都到过了 ──
	# 阶段计时用 _v_ticks（只算比赛开始之后的帧），不用 _v_frame ——
	# 倒计时那 3 s 里按键是不处理的，用帧号的话阶段早就跑完了
	var cycle_frames := 30
	var phase := _v_ticks / cycle_frames
	if phase <= CameraRig.VIEWS.size():
		# 每个阶段只按一次（第 0 阶段是初始视角，不按）
		if phase > 0 and _v_ticks == phase * cycle_frames:
			_press_key(KEY_V)
		# 按键是主场景的 _process 处理的，而本脚本的 _process 先跑 ——
		# 所以要等几帧再记视角，刚按完那帧记到的还是上一个视角
		if _v_ticks == phase * cycle_frames + 10:
			_v_seen[cam.view_id()] = true

	# ── 阶段 B：逐个视角核对车身显隐（直接指定视角，检查状态跟不跟得上）──
	var check_start := CameraRig.VIEWS.size() * cycle_frames
	if _v_ticks >= check_start:
		var idx := (int(_v_ticks - check_start) / 6) % CameraRig.VIEWS.size()
		if _v_ticks == check_start or int((_v_ticks - check_start) / 6) != int((_v_ticks - 1 - check_start) / 6):
			cam.set_view(idx)
		var spec: Dictionary = CameraRig.VIEWS[cam.view]
		var id := str(spec["id"])
		if not _v_checked.has(id):
			_v_checked[id] = true
			# 视角名要能查到（i18n key 齐全），不然 HUD 上会显示 key 本身
			var key := str(spec["name"])
			if not I18n.has(key):
				_v_body_bad += "视角 %s 的名字 key %s 没翻译；" % [id, key]
			# 第一人称要藏车身，其它视角要露出来
			var hidden: bool = not player.is_body_visible()
			var want_hidden := bool(spec.get("hide_body", false))
			if hidden != want_hidden:
				_v_body_bad += "视角 %s 的车身可见性不对（应为%s）；" % [
					id, "隐藏" if want_hidden else "显示"]

	# ── 阶段 C：踩油门，采速度 + FOV ──
	var drive_start := check_start + CameraRig.VIEWS.size() * 6
	if _v_ticks > drive_start:
		if not _v_throttle_down:
			_hold_key(KEY_W)
			_v_throttle_down = true
		if _v_ticks % (V_DRIVE_FRAMES / V_SPEED_SAMPLES) == 0:
			# 采样时轮换视角：两个视角的 FOV 都要验到
			cam.set_view(_v_sample_no % CameraRig.VIEWS.size())
			_v_sample_no += 1
			var want := float(CameraRig.VIEWS[cam.view]["fov"])
			_v_samples.append([player.speed, cam.fov, want, str(cam.view_id())])
			if absf(cam.fov - want) > 0.01 and _v_fov_bad == "":
				_v_fov_bad = "视角 %s 在车速 %.1f m/s 时 FOV 是 %.1f，应为 %.1f" % [
					cam.view_id(), player.speed, cam.fov, want]

	if _v_ticks > drive_start + V_DRIVE_FRAMES:
		_report_views()
		_start_distance_phase()
		return false
	return false


func _report_views() -> void:
	print("")
	# 视角是否轮全了
	var missing := ""
	for spec: Dictionary in CameraRig.VIEWS:
		if not _v_seen.has(str(spec["id"])):
			missing += "%s " % spec["id"]
	if missing != "":
		_bad += 1
		print("✗ [视角] 有视角没被 V 键轮到：%s" % missing)
	else:
		print("✓ [视角] %d 个视角都能用 V 键切到" % CameraRig.VIEWS.size())

	# FOV 与速度无关
	var vmin := 1e9
	var vmax := -1e9
	for s in _v_samples:
		vmin = minf(vmin, s[0])
		vmax = maxf(vmax, s[0])
	if _v_fov_bad != "":
		_bad += 1
		print("✗ [视角] FOV 跟着速度变了：%s" % _v_fov_bad)
	else:
		var seen_views := {}
		for s2 in _v_samples:
			seen_views[s2[3]] = true
		print("✓ [视角] 车速 %.1f~%.1f m/s 过程中，%s 的 FOV 都一动不动" % [
			vmin, vmax, " / ".join(PackedStringArray(seen_views.keys()))])

	# 车身可见性
	if _v_body_bad != "":
		_bad += 1
		print("✗ [视角] %s" % _v_body_bad)
	else:
		print("✓ [视角] 第一人称视角藏车身、其它视角露车身")


# ======================================================================
# 距离面
# ======================================================================

## 视角面跑完：把主场景拆掉，换成平整试验场
func _start_distance_phase() -> void:
	_phase = 1
	_d_frame = 0
	if _main != null and is_instance_valid(_main):
		root.remove_child(_main)
		_main.queue_free()
		_main = null

	var lib := MaterialLib.new(20260901)
	# 平整试验场：车要直线跑好几公里，场地必须够大。
	#
	# 场地边缘离出发点 15000 m（半宽），全程跑 3600 帧（60 s），
	# 实测车跑了 3000 m 出头 —— 余量够，不会开出边缘掉下去。
	#
	# ⚠️ 之前这里是 3000×3000（半宽 1500 m），跑 1800 帧时刚好够
	# （车跑约 1050 m）。视角从 2 个加到 4 个之后总时长翻倍到 60 s，
	# 车跑到 1500 m 就**开出边缘掉下去了** —— 后半段样本全是自由落体
	# 测出来的：速度飙到 154 m/s，镜头距离跟着乱抖。
	# 门禁失败先查是不是这种「测试环境撑不住」的问题，别急着改判据。
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(30000.0, 4.0, 30000.0)
	cs.shape = box
	cs.position = Vector3(0, -2.0, 0)
	ground.add_child(cs)
	root.add_child(ground)

	_d_car = CarFactory.build_default(lib, "H")
	_d_car.place_on_ground(Vector3.ZERO, 0.0, 0.0)
	root.add_child(_d_car)
	_d_start = _d_car.global_position

	_d_cam = CameraRig.new()
	root.add_child(_d_cam)
	_d_cam.setup(_d_car)


## 这个视角写死的机位到车的距离（水平 / 空间），单位米
##
## cockpit 的机位**逐车不同**（座舱位置不一样，见 CarModel.DRIVER_EYE），
## 所以期望值要从车自己身上取，不能从视角表里反推。
func _expected(spec: Dictionary, car: RallyCar) -> Vector2:
	var kind := str(spec["kind"])
	if kind == "follow":
		var d := float(spec["distance"])
		var h := float(spec["height"])
		return Vector2(d, sqrt(d * d + h * h))
	var off: Vector3 = spec.get("offset", Vector3.ZERO)
	if kind == "cockpit":
		off = car.driver_eye
		if off == Vector3.ZERO:
			off = CameraRig.DRIVER_EYE_DEFAULT
	return Vector2(Vector2(off.x, off.z).length(), off.length())


func _run_distance() -> bool:
	_d_frame += 1
	if _d_frame < 10:
		return false

	# 直线全油门：不打方向，车一路往前跑
	_d_car.throttle_input = 1.0
	_d_car.brake_input = 0.0
	_d_car.steering_input = 0.0
	_d_car.handbrake_input = 0.0

	# 记一下车有没有离地：掉出试验台的话后面的样本全是自由落体测的，
	# 必须在报告里说出来，不然会拿着坏数据去判相机对错。
	_d_min_y = minf(_d_min_y, _d_car.global_position.y)

	# 一个视角跑 D_DRIVE_FRAMES 帧，然后切下一个
	var total := CameraRig.VIEWS.size() * D_DRIVE_FRAMES
	if _d_frame > 1 and (_d_frame - 1) % D_DRIVE_FRAMES == 0:
		_d_cam.set_view((_d_frame - 1) / D_DRIVE_FRAMES)

	if _d_frame % D_SAMPLE_EVERY == 0 and _d_frame <= total:
		var idx := _d_cam.focus_view()
		var spec: Dictionary = CameraRig.VIEWS[idx]
		var want := _expected(spec, _d_car)
		_d_samples.append({
			"speed": _d_car.speed,
			"dist_h": _d_cam.focus_distance_h(),
			"dist_3d": _d_cam.focus_distance(),
			"want_h": want.x,
			"want_3d": want.y,
			"clean": _d_cam.focus_clean(),
			"view": str(spec["id"]),
		})

	if _d_frame > total:
		_report_distance()
		return true
	return false


func _report_distance() -> void:
	print("")
	print("%-8s %-10s %-10s %-10s %-10s %s" % [
		"车速m/s", "水平距离", "空间距离", "期望水平", "期望空间", "视角"])
	var i := 0
	for s in _d_samples:
		if not bool(s["clean"]):
			continue
		if i % D_PRINT_EVERY == 0:
			print("%-8.1f %-10.2f %-10.2f %-10.2f %-10.2f %s" % [
				s["speed"], s["dist_h"], s["dist_3d"], s["want_h"], s["want_3d"], s["view"]])
		i += 1
	print("")

	# 每个视角的统计：首个 / 末个采样、样本数、偏差最大值
	var stats := {}      ## {视角 id: {"first":…, "last":…, "n":…, "worst":…, "speed0":…, "speed1":…}}
	var max_speed := 0.0
	var min_speed := 1e9
	var worst_msg := ""
	var worst_dev := 0.0
	for s in _d_samples:
		if not bool(s["clean"]):
			continue
		var id := str(s["view"])
		var speed := float(s["speed"])
		var dh := absf(float(s["dist_h"]) - float(s["want_h"]))
		var d3 := absf(float(s["dist_3d"]) - float(s["want_3d"]))
		var dev := maxf(dh, d3)
		max_speed = maxf(max_speed, speed)
		min_speed = minf(min_speed, speed)
		if not stats.has(id):
			stats[id] = {
				"first": float(s["dist_h"]), "last": float(s["dist_h"]),
				"n": 0, "speed0": speed, "speed1": speed,
			}
		var st: Dictionary = stats[id]
		st["last"] = float(s["dist_h"])
		st["speed1"] = speed
		st["n"] = int(st["n"]) + 1
		# 只有超出容差才算不合格；偏差本身再记下来，用来报告最大偏差
		if dev > D_TOL and worst_msg == "":
			worst_msg = "视角 %s 在车速 %.1f m/s 时水平距离 %.2f m（应 %.2f m）、空间距离 %.2f m（应 %.2f m）" % [
				id, speed, s["dist_h"], s["want_h"], s["dist_3d"], s["want_3d"]]
		if dev > worst_dev:
			worst_dev = dev

	# 判据 4：每个视角都验到了
	if stats.size() != CameraRig.VIEWS.size():
		_bad += 1
		print("✗ [距离] 只验到 %d 个视角（应 %d 个）" % [stats.size(), CameraRig.VIEWS.size()])
	else:
		print("✓ [距离] %d 个视角都测到了" % stats.size())

	# 判据 5：车必须一直在地上（试验场够大）。
	# 掉出边缘的话后半段全是自由落体测出来的 —— 速度虚高、镜头距离乱抖，
	# 拿着这种样本去判相机对错，判出来的结论是假的。
	var travel := Vector2(_d_car.global_position.x - _d_start.x,
		_d_car.global_position.z - _d_start.z).length()
	if _d_min_y < -5.0:
		_bad += 1
		print("✗ [距离] 车掉出试验台了（最低高度 %.1f m，跑了 %.0f m）—— 场地不够大，样本不可信" % [
			_d_min_y, travel])
	else:
		print("✓ [距离] 车全程在地面上（最低高度 %.2f m，跑了 %.0f m，场地半宽 15000 m）" % [
			_d_min_y, travel])

	# 判据 3：车速真的拉起来了
	if max_speed < D_MIN_TOP_SPEED:
		_bad += 1
		print("✗ [距离] 最高速只有 %.1f m/s（应 ≥ %.1f），距离判据是空转" % [max_speed, D_MIN_TOP_SPEED])
	else:
		print("✓ [距离] 车速 %.1f → %.1f m/s（%.0f km/h），判据不是空转" % [
			min_speed, max_speed, max_speed * 3.6])

	# 判据 1：距离恒等于视角表写死的值
	if worst_msg != "":
		_bad += 1
		print("✗ [距离] 距离不恒定：%s（最大偏差 %.3f m，容差 %.2f m）" % [worst_msg, worst_dev, D_TOL])
	else:
		print("✓ [距离] 全程距离都等于视角表写死的值（最大偏差 %.3f m，容差 %.2f m）" % [worst_dev, D_TOL])

	# 判据 2：最高速时的距离不比起步时大
	var grew := ""
	for id in stats.keys():
		var st2: Dictionary = stats[id]
		var d := float(st2["last"]) - float(st2["first"])
		if d > D_TOL:
			grew += "视角 %s 从 %.2f m 涨到 %.2f m（车速 %.1f → %.1f m/s）；" % [
				id, st2["first"], st2["last"], st2["speed0"], st2["speed1"]]
	if grew != "":
		_bad += 1
		print("✗ [距离] 镜头越跑越远：%s" % grew)
	else:
		var detail := ""
		for id2 in stats.keys():
			var st3: Dictionary = stats[id2]
			detail += "%s %.2f→%.2f m；" % [id2, st3["first"], st3["last"]]
		print("✓ [距离] 镜头没有越跑越远：%s" % detail)

	print("")
	if _bad == 0:
		print(">>> 相机门禁通过")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)
