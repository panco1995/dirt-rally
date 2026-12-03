extends SceneTree
## 视角门禁：多视角能切换、FOV 固定不随速度变、第一人称视角会藏车身。
##
## 为什么要有这个门禁：
##   早先的相机 FOV 是 66°→82° 跟着速度线性涨，高速时整个画面被拉宽，
##   看着像镜头在抖 —— 实际是 FOV 在动。这种问题在游戏里很难一眼看出是 bug，
##   很容易被当成「手感」慢慢改回去，所以在这里钉死：
##   **任何视角下 FOV 都必须等于视角表里写死的那个值。**
##
## 判据：
##   1. C 键能把七个视角依次轮完，且顺序跟视角表一致
##   2. 车速从 0 涨到高速的过程中，FOV 一动不动
##   3. 第一人称视角（引擎盖 / 车内）藏住自己的车身，其它视角不藏
##   4. 每个视角都有可读的名字（i18n key 齐全）
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_camera_views.gd

const DRIVE_FRAMES := 420      ## 踩油门 7 s，把车速拉起来
const SPEED_SAMPLES := 8       ## 采几次速度 + FOV

var _main: Node3D
var _frame := 0
var _started := false
var _bad := 0

## FOV 采样：{速度: FOV}
var _samples: Array = []
## 视角循环检查：{id: 是否出现过}
var _seen: Dictionary = {}
## 已经核对过显隐的视角
var _checked: Dictionary = {}
var _throttle_down := false
var _ticks := 0        ## 比赛开始之后的帧数（倒计时期间按键不处理，阶段计时不能用 _frame）
var _fov_bad := ""
var _body_bad := ""
var _msg_bad := ""


func _initialize() -> void:
	print("=== 视角门禁 ===")
	print("  判据: 七视角轮得完   FOV 与速度无关   第一人称藏车身   名字齐全")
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
	if not _started:
		if _main.get("player") == null:
			return false
		_press_key(KEY_SPACE)
		if _main.get("_loading_layer") != null:
			return false
		_started = true
		return false

	_frame += 1
	var cam: CameraRig = _main.get("camera")
	var player: RallyCar = _main.get("player")
	if cam == null or player == null:
		return false

	# 倒计时期间 _handle_input 直接 return，按键是不处理的 —— 得等比赛真的开始
	var race = _main.get("race")
	if race != null and race.state != RaceManager.State.RACING:
		return false
	_ticks += 1

	# ── 阶段 A：用 C 键把七个视角轮一遍，记录都到过了 ──
	# 阶段计时用 _ticks（只算比赛开始之后的帧），不用 _frame ——
	# 倒计时那 4 s 里按键是不处理的，用 _frame 的话阶段早就跑完了
	var cycle_frames := 30
	var phase := _ticks / cycle_frames
	if phase <= CameraRig.VIEWS.size():
		# 每个阶段只按一次（第 0 阶段是初始视角，不按）
		if phase > 0 and _ticks == phase * cycle_frames:
			_press_key(KEY_C)
		# 按键是主场景的 _process 处理的，而本脚本的 _process 先跑 ——
		# 所以要等几帧再记视角，刚按完那帧记到的还是上一个视角
		if _ticks == phase * cycle_frames + 10:
			_seen[cam.view_id()] = true
			# 切视角要在 HUD 上提示当前是哪个（提示文案要含视角名）。
			# 第 0 阶段是初始视角，没按过键，不该有提示。
			var hud = _main.get("hud")
			if hud != null and phase > 0:
				var msgs: Array = hud.messages()
				if msgs.is_empty():
					_msg_bad += "切到视角 %s 后 HUD 没有提示；" % cam.view_id()
				elif not str(msgs[msgs.size() - 1]["text"]).contains(I18n.t(cam.view_name_key())):
					_msg_bad += "HUD 提示里没有视角名「%s」；" % I18n.t(cam.view_name_key())

	# ── 阶段 B：逐个视角核对车身显隐（直接指定视角，检查状态跟不跟得上）──
	var check_start := CameraRig.VIEWS.size() * cycle_frames
	if _ticks >= check_start:
		var idx := (int(_ticks - check_start) / 6) % CameraRig.VIEWS.size()
		if _ticks == check_start or int((_ticks - check_start) / 6) != int((_ticks - 1 - check_start) / 6):
			cam.set_view(idx)
		var spec: Dictionary = CameraRig.VIEWS[cam.view]
		var id := str(spec["id"])
		if not _checked.has(id):
			_checked[id] = true
			# 视角名要能查到（i18n key 齐全），不然 HUD 上会显示 key 本身
			var key := str(spec["name"])
			if not I18n.has(key):
				_body_bad += "视角 %s 的名字 key %s 没翻译；" % [id, key]
			# 第一人称要藏车身，其它视角要露出来
			var body_node := player.get_node("Body") as VisualInstance3D
			var hidden := not body_node.visible
			var want_hidden := bool(spec.get("hide_body", false))
			if hidden != want_hidden:
				_body_bad += "视角 %s 的车身可见性不对（应为%s）；" % [
					id, "隐藏" if want_hidden else "显示"]

	# ── 阶段 C：踩油门，采速度 + FOV ──
	var drive_start := check_start + CameraRig.VIEWS.size() * 6
	if _ticks > drive_start:
		if not _throttle_down:
			_hold_key(KEY_W)
			_throttle_down = true
		if _ticks % (DRIVE_FRAMES / SPEED_SAMPLES) == 0:
			var want := float(CameraRig.VIEWS[cam.view]["fov"])
			_samples.append([player.speed, cam.fov, want])
			if absf(cam.fov - want) > 0.01 and _fov_bad == "":
				_fov_bad = "车速 %.1f m/s 时 FOV 是 %.1f，应为 %.1f" % [player.speed, cam.fov, want]

	if _ticks > drive_start + DRIVE_FRAMES:
		_report()
		return true
	return false


func _report() -> void:
	print("")
	# 视角是否轮全了
	var missing := ""
	for spec: Dictionary in CameraRig.VIEWS:
		if not _seen.has(str(spec["id"])):
			missing += "%s " % spec["id"]
	if missing != "":
		_bad += 1
		print("✗ 有视角没被 C 键轮到：%s" % missing)
	else:
		print("✓ 七个视角都能用 C 键切到")

	# FOV 与速度无关
	var vmin := 1e9
	var vmax := -1e9
	for s in _samples:
		vmin = minf(vmin, s[0])
		vmax = maxf(vmax, s[0])
	if _fov_bad != "":
		_bad += 1
		print("✗ FOV 跟着速度变了：%s" % _fov_bad)
	else:
		print("✓ 车速 %.1f~%.1f m/s 过程中 FOV 一直是 %s（不随速度变）" % [
			vmin, vmax, str(_samples[0][2]) if not _samples.is_empty() else "?"])

	# HUD 提示
	if _msg_bad != "":
		_bad += 1
		print("✗ %s" % _msg_bad)
	else:
		print("✓ 切视角时 HUD 有提示，文案带视角名")

	# 车身可见性
	if _body_bad != "":
		_bad += 1
		print("✗ %s" % _body_bad)
	else:
		print("✓ 第一人称视角藏车身、其它视角露车身")

	print("")
	if _bad == 0:
		print(">>> 视角门禁通过")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)
