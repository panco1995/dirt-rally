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
##   0. 倒计时期间按 V 也能切视角，而且切完写盘（不然下次开赛又变回去）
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
## ── 鼠标面 ─────────────────────────────────────────────────────────
## 为什么要有这个门禁：
##   视角分**三种**鼠标行为（车外绕车身转 / 驾驶座左右转头 / 引擎盖钉死不动），
##   每一种都容易改错，而且改错了**不会报错** —— 只是「手感不对」，
##   很难联想到是相机逻辑的问题。所以在这里钉死：
##     车外：机位相对车的水平偏移要真的转过鼠标位移对应的角度
##           （原地扭头的话这个角度是 0），而且绕的过程中距离恒定
##     所有视角：纵向位移完全无效（不能上下转）
##     驾驶座：左右顶在 ±90°
##     引擎盖：鼠标完全不管用（机位和朝向一点不变）
##     切视角：偏转清零（各模式的偏转含义不同，带着走会歪）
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

# --- 鼠标面 ---
const L_SETTLE := 26             ## 切视角后等混合结束（0.32 s ≈ 20 帧，留余量）
const L_MEASURE := 4              ## 喂完鼠标后等几帧再量（相机的 _process 要跑过一帧）
const L_TOL := 1.0                ## 角度容差（度）
const L_YAW_LIMIT := 90.0         ## 驾驶座左右上限（度）—— 玩家定的规矩，钉死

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
var _v_ticks := 0                ## 比赛开始之后的帧数（阶段计时不能用帧号）
var _v_sample_no := 0            ## FOV 采样序号（用来轮换视角）
var _v_fov_bad := ""
var _v_body_bad := ""
var _v_saved_view := 0           ## 门禁跑之前玩家选的视角（按 V 会写盘，跑完写回去）
var _v_cd_frame := 0             ## 倒计时期间的帧计数
var _v_cd_before := 0            ## 倒计时里按 V 之前的视角
var _v_cd_bad := ""

# --- 距离面的状态 ---
var _d_frame := 0
var _d_car: RallyCar
var _d_cam: CameraRig
var _d_samples: Array = []
var _d_start := Vector3.ZERO     ## 发车点，用来算跑了多远
var _d_min_y := INF             ## 全程车身的最低高度（掉出试验台会掉下去）

# 鼠标视角面
var _l_frame := 0
var _l_car: RallyCar
var _l_cam: CameraRig
var _l_saved_enabled := 0        ## 测之前玩家自己的设置，测完写回去
var _l_saved_recenter := 0
var _l_snap_before := {}         ## 轨道面：喂鼠标之前的快照
var _l_snap_novp := {}           ## 轨道面：喂了纵向位移之后（应该毫无变化）
var _l_snap_orbit := {}          ## 轨道面：横移 100 px 之后
var _l_snap_limit := {}          ## 轨道面：喂了 5000 px 之后（应该顶到上限）
var _l_snap_switch := {}         ## 切到驾驶座之后（偏转应该清零）
var _l_snap_pitch := {}          ## 驾驶座：喂了纵向位移之后（应该毫无变化）
var _l_snap_yaw := {}            ## 驾驶座：喂了 5000 px 之后（应该顶到 90°）
var _l_snap_back := {}           ## 切回车外之后（偏转应该又清零了）
var _l_snap_hood := {}           ## 切到引擎盖之后（应该完全不动）
var _l_snap_hood2 := {}          ## 引擎盖：喂了 400 px 之后（还是完全不动）


func _initialize() -> void:
	print("=== 相机门禁 ===")
	print("  视角面: 倒计时也能切   视角轮得完   FOV 与速度无关   第一人称藏车身   名字齐全")
	print("  距离面: 任何车速下 镜头离车的距离都等于视角表写死的值")
	# 玩家自己选的视角：门禁里按 V 会写盘，跑完原样写回去
	_v_saved_view = LookSettings.value_of(LookSettings.Opt.VIEW)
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
	if _phase == 1:
		return _run_look()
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

	# 倒计时期间**也要能切视角**（等发车的时候先把视角摆好）：单独验一段。
	# 剩下的阶段要等比赛真的开始。
	var race = _main.get("race")
	if race != null and race.state == RaceManager.State.COUNTDOWN:
		_check_countdown_switch(cam)
		return false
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
		_start_look_phase()
		return false
	return false


## 倒计时期间按 V：视角要切得动，而且切完要写盘。
##
## 这条容易静默失效：按键处理在 main._handle_input 里，倒计时 / 完赛两个状态是
## 在函数开头直接 return 的 —— 把「切视角」放回那个 return 后面，
## 平时一切正常，只有倒计时那 3 秒按了没反应。
func _check_countdown_switch(cam: CameraRig) -> void:
	_v_cd_frame += 1
	if _v_cd_frame == 5:
		_v_cd_before = cam.view
		_press_key(KEY_V)
	elif _v_cd_frame == 12:
		var want := (_v_cd_before + 1) % CameraRig.VIEWS.size()
		if cam.view != want:
			_v_cd_bad = "倒计时期间按 V 没切视角（还是 %s）" % cam.view_id()
		elif LookSettings.value_of(LookSettings.Opt.VIEW) != cam.view:
			_v_cd_bad = "倒计时期间切了视角但没写盘（盘上是 %d，镜头是 %d）" % [
				LookSettings.value_of(LookSettings.Opt.VIEW), cam.view]


func _report_views() -> void:
	print("")
	# 倒计时期间也能切
	if _v_cd_bad != "":
		_bad += 1
		print("✗ [视角] %s" % _v_cd_bad)
	else:
		print("✓ [视角] 倒计时期间按 V 也能切视角，切完写盘")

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
# 鼠标视角面
# ======================================================================

## 视角面跑完：进「鼠标视角面」，用一辆**静止**的车测镜头对鼠标位移的反应。
##
## 为什么单独一段：距离面里车在直线全油门跑，镜头本来就在动，
## 夹角对不上 —— 「转了 12° 还是 30°」分不清是鼠标转的还是车动的。
##
## 这一面验的是**三种视角模式**：
##   车外（close / far，look = orbit）
##     横向 = 镜头**绕着车身转**，不是原地扭头。
##     判据落在**机位相对车的水平偏移转过的角度**上 ——
##     原地扭头的话这个角度是 0，门禁会报红。
##     同时断言绕的过程中距离恒定（转的是方向，不是远近）。
##   驾驶座（look = yaw_only）
##     原地左右转头，最多 ±90°（正左 / 正右）。
##   引擎盖（look = fixed）
##     鼠标完全不管用，机位和朝向一点不变。
##   所有视角：纵向位移必须**完全无效**（不能上下转）。
##
## 为什么测量期间把「停手回中」关掉：回中会在停手 0.45 s 之后把偏转
## 慢慢拉回 0，测出来的角度会偏小，偏小多少还取决于测量落在哪一帧 ——
## 断言就钉不死了。测完原样写回去（门禁不能改人家改好的设置）。
func _start_look_phase() -> void:
	_phase = 1
	_l_frame = 0
	# 强制打开鼠标视角：玩家把它关掉的时候相机本来就不该动，测了没意义。
	# 测完原样写回去（门禁不能改人家改好的设置）。
	_l_saved_enabled = LookSettings.value_of(LookSettings.Opt.ENABLED)
	_l_saved_recenter = LookSettings.value_of(LookSettings.Opt.RECENTER)
	LookSettings.set_value(LookSettings.Opt.ENABLED, 0)   # 0 = 开
	LookSettings.set_value(LookSettings.Opt.RECENTER, 1)  # 1 = 关（回中）
	LookSettings.refresh()

	var lib := MaterialLib.new(20260901)
	_l_car = CarFactory.build_default(lib, "L")
	_l_car.place_on_ground(Vector3.ZERO, 0.0, 0.0)
	# **冻住**：车一动不动，镜头夹角的变化就只可能来自鼠标。
	# 不冻的话车在自由落体，相机跟着一起掉，夹角测不准。
	_l_car.freeze = true
	root.add_child(_l_car)
	_l_cam = CameraRig.new()
	root.add_child(_l_cam)
	_l_cam.setup(_l_car)

	_check_look_table()


## 视角表的自洽性：
##   1. look 只能是三种已知模式
##   2. 第一人称（引擎盖 / 驾驶座）不能是 orbit —— 机位是刚性挂在车上的，
##      绕车转会把相机甩到车外面去
##   3. 引擎盖必须是 fixed —— 玩家要的就是「钉死的取景框」
##
## 标错了不会报错 —— 只是鼠标在驾驶座视角也能绕着车身转，
## 或者引擎盖会跟着鼠标乱晃。两种都是玩家一眼能看出来的 bug，钉死。
func _check_look_table() -> void:
	var bad := ""
	for spec: Dictionary in CameraRig.VIEWS:
		var kind := str(spec["kind"])
		var look := str(spec.get("look", ""))
		if look not in ["orbit", "yaw_only", "fixed"]:
			bad += "视角 %s 的 look 模式 %s 不是已知模式；" % [str(spec["id"]), look]
			continue
		if (kind == "attached" or kind == "cockpit") and look == "orbit":
			bad += "视角 %s（%s）是第一人称，不能用 orbit；" % [str(spec["id"]), kind]
	var hood := ""
	for i in CameraRig.VIEWS.size():
		if str(CameraRig.VIEWS[i]["id"]) == "hood":
			hood = str(CameraRig.VIEWS[i].get("look", ""))
	if hood != "fixed":
		bad += "引擎盖的 look 模式是 %s，应为 fixed（视角钉死不动）；" % hood
	if bad != "":
		_bad += 1
		print("✗ [鼠标] 视角表的鼠标模式标错了：%s" % bad)
	else:
		print("✓ [鼠标] 视角表标对了：车外 orbit（绕车身转）/ 驾驶座 yaw_only（左右转头）/ 引擎盖 fixed（不动）")


## 视角 id 在视角表里的下标
func _index_of(view_id: String) -> int:
	for i in CameraRig.VIEWS.size():
		if str(CameraRig.VIEWS[i]["id"]) == view_id:
			return i
	return 0


## 喂一个合成的鼠标位移。
func _feed_mouse(rel: Vector2) -> void:
	var ev := InputEventMouseMotion.new()
	ev.relative = rel
	_l_cam._unhandled_input(ev)


## 取一份快照：相机的位置 / 朝向 / 基向量 + 车的朝向，用来前后对比
func _snap() -> Dictionary:
	return {
		"pos": _l_cam.global_position,
		"fwd": -_l_cam.global_transform.basis.z,
		"car_fwd": -_l_car.global_transform.basis.z,
		"basis": _l_cam.global_transform.basis,
	}


## 相机相对车的水平偏移（XZ 平面）
func _flat(cam_pos: Vector3, car_pos: Vector3) -> Vector2:
	return Vector2(cam_pos.x - car_pos.x, cam_pos.z - car_pos.z)


## 水平方向上，视线相对车身转了多少度（绝对值）
##
## 用水平投影来量：驾驶座视角的视线本来就有 6.5° 的俯角（pitch_down），
## 直接拿视线跟车头方向比会把俯角也算进去。
func _turn_deg(snap: Dictionary) -> float:
	var f := snap["fwd"] as Vector3
	var c := snap["car_fwd"] as Vector3
	f.y = 0.0
	c.y = 0.0
	if f.length_squared() < 1e-6 or c.length_squared() < 1e-6:
		return 0.0
	return rad_to_deg(f.normalized().angle_to(c.normalized()))


func _run_look() -> bool:
	_l_frame += 1
	var f := _l_frame
	# 每个测量点的帧号：切视角 → 等混合结束 → 喂鼠标 → 等一帧 → 量
	var f_settle := 1 + L_SETTLE
	var f_novp := f_settle + L_MEASURE
	var f_orbit := f_novp + L_MEASURE
	var f_limit := f_orbit + L_MEASURE
	var f_switch := f_limit + L_SETTLE
	var f_pitch := f_switch + L_MEASURE
	var f_yaw := f_pitch + L_MEASURE
	var f_back := f_yaw + L_SETTLE
	var f_hood := f_back + L_SETTLE
	var f_hood2 := f_hood + L_MEASURE

	if f == 1:
		_l_cam.set_view(_index_of("close"))
	elif f == f_settle:
		_l_snap_before = _snap()
		# 先喂纵向位移：车外也不能上下转
		_feed_mouse(Vector2(0, 200))
	elif f == f_novp:
		_l_snap_novp = _snap()
		_check_no_pitch_outside()
		_feed_mouse(Vector2(100, 0))
	elif f == f_orbit:
		_l_snap_orbit = _snap()
		_check_orbit()
		_feed_mouse(Vector2(5000, 0))
	elif f == f_limit:
		_l_snap_limit = _snap()
		_check_orbit_limit()
		_l_cam.set_view(_index_of("cockpit"))
	elif f == f_switch:
		_l_snap_switch = _snap()
		_check_switch_reset()
		_feed_mouse(Vector2(0, 200))
	elif f == f_pitch:
		_l_snap_pitch = _snap()
		_check_no_pitch()
		_feed_mouse(Vector2(5000, 0))
	elif f == f_yaw:
		_l_snap_yaw = _snap()
		_check_yaw_limit()
		_l_cam.set_view(_index_of("close"))
	elif f == f_back:
		_l_snap_back = _snap()
		_check_back_reset()
		_l_cam.set_view(_index_of("hood"))
	elif f == f_hood:
		_l_snap_hood = _snap()
		_feed_mouse(Vector2(400, 0))
	elif f == f_hood2:
		_l_snap_hood2 = _snap()
		_check_hood_fixed()
		_start_distance_phase()
	return false


## 车外视角：纵向鼠标位移必须无效
##
## 车外本来是「绕着车身转」，但上下也不能转 ——
## 赛道上抬头低头会把画面掀到天上或者埋进地里，没法判断车头朝向。
func _check_no_pitch_outside() -> void:
	var b0 := _l_snap_before["basis"] as Basis
	var b1 := _l_snap_novp["basis"] as Basis
	var p0 := _l_snap_before["pos"] as Vector3
	var p1 := _l_snap_novp["pos"] as Vector3
	var d_basis := (b0.x - b1.x).length() + (b0.y - b1.y).length() + (b0.z - b1.z).length()
	var d_pos := p0.distance_to(p1)
	if d_basis > 0.0005 or d_pos > 0.0005:
		_bad += 1
		print("✗ [鼠标] 车外视角里纵向位移生效了（基向量差 %.5f，位置差 %.4f m）—— 车外也不能上下转" % [
			d_basis, d_pos])
	else:
		print("✓ [鼠标] 车外视角里纵向位移完全无效（机位和朝向一点没变）")


## 引擎盖：鼠标完全不管用
##
## 引擎盖是「透过车头看路」的固定取景框，喂多少鼠标位移都不该动。
func _check_hood_fixed() -> void:
	var b0 := _l_snap_hood["basis"] as Basis
	var b1 := _l_snap_hood2["basis"] as Basis
	var p0 := _l_snap_hood["pos"] as Vector3
	var p1 := _l_snap_hood2["pos"] as Vector3
	var d_basis := (b0.x - b1.x).length() + (b0.y - b1.y).length() + (b0.z - b1.z).length()
	var d_pos := p0.distance_to(p1)
	if d_basis > 0.0005 or d_pos > 0.0005:
		_bad += 1
		print("✗ [鼠标] 引擎盖视角跟着鼠标动了（基向量差 %.5f，位置差 %.4f m）—— 引擎盖应该钉死不动" % [
			d_basis, d_pos])
	else:
		print("✓ [鼠标] 引擎盖视角钉死不动（喂了 400 px 横移，机位和朝向一点没变）")


## 机位绕车身转过的角度（度，取**大小**）
##
## 用大小而不是带符号的角度：正好 180° 时 `angle_to` 返回 +180 还是 -180
## 取决于绕的方向，判据不该卡在这个符号上（上限就是 180°，符号没有意义）。
func _orbit_deg(a: Vector2, b: Vector2) -> float:
	return rad_to_deg(absf(a.angle_to(b)))


## 轨道面判据：机位绕着车身转了期望的角度，距离恒定，方向是「鼠标右移 = 看右」
func _check_orbit() -> void:
	var expect := LookSettings.sensitivity_deg() * 100.0
	var car_pos := _l_car.global_position
	var ob := _flat(_l_snap_before["pos"] as Vector3, car_pos)
	var oa := _flat(_l_snap_orbit["pos"] as Vector3, car_pos)
	# 机位绕车身转过的角度 —— 原地扭头的话这里是 0
	var orb := _orbit_deg(ob, oa)
	if absf(orb - expect) > L_TOL:
		_bad += 1
		print("✗ [鼠标] 车外横移 100 px，机位只绕车身转了 %.2f°，应为 %.2f° —— 机位没绕着车身转" % [
			orb, expect])
	else:
		print("✓ [鼠标] 车外横移 100 px，机位绕着车身转了 %.2f°（= 灵敏度 %.3f 度/像素 × 100）" % [
			orb, LookSettings.sensitivity_deg()])

	# 距离恒定：绕的是方向，不是远近
	var want_d := float(CameraRig.VIEWS[_index_of("close")]["distance"])
	if absf(ob.length() - want_d) > 0.01 or absf(oa.length() - want_d) > 0.01:
		_bad += 1
		print("✗ [鼠标] 绕车时距离变了：%.3f m → %.3f m（应恒为 %.2f m）" % [
			ob.length(), oa.length(), want_d])
	else:
		print("✓ [鼠标] 绕着车身转的时候距离恒为 %.2f m（%.3f → %.3f）" % [
			want_d, ob.length(), oa.length()])

	# 方向不能反：鼠标右移 = 视线往右（forward.x 变大）。
	# 反了的话玩家会觉得「鼠标和视角对着干」，比转不动还莫名其妙。
	var f0 := _l_snap_before["fwd"] as Vector3
	var f1 := _l_snap_orbit["fwd"] as Vector3
	if f1.x <= f0.x:
		_bad += 1
		print("✗ [鼠标] 鼠标右移之后视线没有往右偏（forward.x 从 %.3f 变成 %.3f）" % [
			f0.x, f1.x])
	else:
		print("✓ [鼠标] 鼠标右移 = 视线往右（forward.x %.3f → %.3f）" % [f0.x, f1.x])


## 轨道面上限：喂一大笔横向位移，转角应该顶在轨道上限上，距离仍然恒定
func _check_orbit_limit() -> void:
	var car_pos := _l_car.global_position
	var ob := _flat(_l_snap_before["pos"] as Vector3, car_pos)
	var oa := _flat(_l_snap_limit["pos"] as Vector3, car_pos)
	var orb := _orbit_deg(ob, oa)
	var lim := CameraRig.LOOK_ORBIT_LIMIT
	if absf(orb - lim) > L_TOL:
		_bad += 1
		print("✗ [鼠标] 车外喂 5000 px，机位绕车身转了 %.2f°，应顶在 %.0f° 的上限" % [orb, lim])
	else:
		print("✓ [鼠标] 车外喂 5000 px，机位绕车身转 %.2f°（顶在上限 %.0f°）" % [orb, lim])
	var want_d := float(CameraRig.VIEWS[_index_of("close")]["distance"])
	if absf(oa.length() - want_d) > 0.01:
		_bad += 1
		print("✗ [鼠标] 顶到上限时距离变了：%.3f m（应 %.2f m）" % [oa.length(), want_d])
	else:
		print("✓ [鼠标] 顶到上限时距离仍是 %.2f m" % want_d)


## 切到车内视角时偏转要清零
##
## 不清的话：车外攒下的 120° 会被带进驾驶座，驾驶座歪在 120°，
## 而车内只允许 ±90° —— 看着就是 bug（回中的延迟里它一直歪着）。
## 上下偏转同理：切回车外视角时会突然冒出来。
##
## 判据：切完之后驾驶座的视线必须**正好**是「车头方向按 pitch_down 压下去」，
## 多一点偏转都不行。
func _check_switch_reset() -> void:
	var turn := _turn_deg(_l_snap_switch)
	var want := _cockpit_expect_forward()
	var got := (_l_snap_switch["fwd"] as Vector3).normalized()
	if turn > L_TOL or got.distance_to(want) > 0.01:
		_bad += 1
		print("✗ [鼠标] 切进驾驶座时偏转没有清零（视线歪着 %.2f°，与正前方差 %.4f）" % [
			turn, got.distance_to(want)])
	else:
		print("✓ [鼠标] 切进驾驶座时偏转清零了（视线回到正前方，偏差 %.2f°）" % turn)


## 切回车外视角时偏转同样要清零
##
## 这一条专门盯「攒着的上下偏转突然冒出来」：
## 纵向位移在车内视角是不该生效的，但如果实现只是把它记下来、
## 切回车外时才用上去，玩家会看到镜头莫名一歪。
##
## 判据：切回车外之后的视线，必须跟一开始（还没喂过鼠标时）**完全一致** ——
## 同一个视角、同一辆车、偏转清零，那就该一模一样。
func _check_back_reset() -> void:
	var want := (_l_snap_before["fwd"] as Vector3).normalized()
	var got := (_l_snap_back["fwd"] as Vector3).normalized()
	var turn := _turn_deg(_l_snap_back)
	if got.distance_to(want) > 0.001 or turn > L_TOL:
		_bad += 1
		print("✗ [鼠标] 切回车外视角时偏转没有清零（视线歪着 %.2f°，与起始差 %.4f）" % [
			turn, got.distance_to(want)])
	else:
		print("✓ [鼠标] 切回车外视角时偏转也清零了（视线跟起始完全一致）")


## 驾驶座视角的预期视线方向（偏转清零时的样子）
##
## 跟 CameraRig 里 cockpit 分支同一个公式：车身基向量 × pitch_down 俯角。
func _cockpit_expect_forward() -> Vector3:
	var tb := _l_car.global_transform.basis
	var pd := deg_to_rad(-float(CameraRig.VIEWS[_index_of("cockpit")].get("pitch_down", 0.0)))
	return (tb * Basis(Vector3.RIGHT, pd) * Vector3(0.0, 0.0, -1.0)).normalized()


## 车内视角：纵向鼠标位移必须**完全无效**
##
## 判据是「相机变换一点都没变」—— 机位是刚性挂在车上的，
## 视线又只能左右转，纵向位移要是生效了，基向量一定会变。
func _check_no_pitch() -> void:
	var b0 := _l_snap_switch["basis"] as Basis
	var b1 := _l_snap_pitch["basis"] as Basis
	var p0 := _l_snap_switch["pos"] as Vector3
	var p1 := _l_snap_pitch["pos"] as Vector3
	var d_basis := (b0.x - b1.x).length() + (b0.y - b1.y).length() + (b0.z - b1.z).length()
	var d_pos := p0.distance_to(p1)
	if d_basis > 0.0005 or d_pos > 0.0005:
		_bad += 1
		print("✗ [鼠标] 驾驶座视角里纵向位移生效了（基向量差 %.5f，位置差 %.4f m）—— 车内不能上下转" % [
			d_basis, d_pos])
	else:
		print("✓ [鼠标] 驾驶座视角里纵向位移完全无效（机位和朝向一点没变）")


## 车内视角：横向偏移顶在 ±90°（正左 / 正右）
func _check_yaw_limit() -> void:
	var turn := _turn_deg(_l_snap_yaw)
	if absf(turn - L_YAW_LIMIT) > L_TOL:
		_bad += 1
		print("✗ [鼠标] 驾驶座喂 5000 px，视线只转了 %.2f°，应顶在 %.0f°" % [turn, L_YAW_LIMIT])
	else:
		print("✓ [鼠标] 驾驶座喂 5000 px，视线转了 %.2f°（顶在上限 %.0f°，正右）" % [
			turn, L_YAW_LIMIT])


# ======================================================================
# 距离面
# ======================================================================

## 视角面跑完：把主场景拆掉，换成平整试验场
func _start_distance_phase() -> void:
	_phase = 2
	# 鼠标面测完了：把玩家自己的「鼠标视角开/关」「停手回中」写回去
	# （门禁不能改人家改好的设置）。
	LookSettings.set_value(LookSettings.Opt.ENABLED, _l_saved_enabled)
	LookSettings.set_value(LookSettings.Opt.RECENTER, _l_saved_recenter)
	LookSettings.set_value(LookSettings.Opt.VIEW, _v_saved_view)
	LookSettings.refresh()
	# 鼠标面那辆车冻在原点，不清掉的话距离面的车起步就被它挡着。
	# 相机也要一起清：它还在树里就会继续 _process，
	# 读 target.global_transform 时报 "!is_inside_tree()"（车已经出树了）。
	if _l_car != null and is_instance_valid(_l_car):
		root.remove_child(_l_car)
		_l_car.queue_free()
		_l_car = null
	if _l_cam != null and is_instance_valid(_l_cam):
		_l_cam.target = null
		root.remove_child(_l_cam)
		_l_cam.queue_free()
		_l_cam = null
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
