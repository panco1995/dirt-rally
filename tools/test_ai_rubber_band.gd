extends SceneTree
## AI 橡皮筋门禁：进度差 → 速度系数的映射，以及「不许超过物理上限」。
##
## 为什么要有这个门禁：橡皮筋是**静默出错**的东西。
##   · 系数永远算成 1 → 橡皮筋形同虚设，玩家选越野调教就一路碾压，
##     而 AI 看起来「正常在跑」，肉眼看不出问题。
##   · 系数永远 > 1 → AI 贴着抓地极限跑，一路打滑。
##   · 忘了用物理上限封顶 → AI 为了追玩家超速进弯，直接转出去。
##
## 检查项：
##   1. 玩家领先 → 系数 > 1（提速）；AI 领先 → 系数 < 1（收油）
##   2. 差距在死区内 → 系数 = 1（贴身缠斗时不抖动）
##   3. 系数永远落在 [1-BAND_DOWN, 1+BAND_UP] 里
##   4. 目标速度永远不超过物理上限剖面
##   5. 没有进度提供者时（门禁 / 演示车）系数恒为 1
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_ai_rubber_band.gd

const Cases := preload("res://tools/gate_cases.gd")

var _bad := 0
var _frame := 0
var _phase := 0


func _initialize() -> void:
	print("=== AI 橡皮筋门禁 ===")
	_phase = 1


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame > 600:
		print("  ✗ 门禁超时")
		_finish()
		return true
	if _phase != 1:
		return false
	_phase = 2
	_run_checks()
	_finish()
	return true


func _fail(msg: String) -> void:
	_bad += 1
	print("  ✗ %s" % msg)


func _ok(msg: String) -> void:
	print("  ✓ %s" % msg)


func _finish() -> void:
	print("")
	if _bad == 0:
		print(">>> 橡皮筋映射 / 上限封顶 全部通过")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)


func _run_checks() -> void:
	_check_band_mapping()
	_check_band_bounds()
	_check_no_provider()
	_check_speed_cap()


## 1. 进度差 → 系数的方向
func _check_band_mapping() -> void:
	var drv := AIDriver.new()
	drv.progress_length = 1000.0
	var player_progress := [0.0]
	drv.player_progress_provider = func() -> float: return player_progress[0]

	# 玩家领先 500 m → AI 落后 → 应该提速
	player_progress[0] = 0.5
	drv.update_band()
	var ahead := drv.current_target_speed(0)
	var band_ahead := _band_of(drv)
	if band_ahead <= 1.0:
		_fail("玩家领先 500 m 时系数是 %.3f，应该 > 1（AI 要追上去）" % band_ahead)
		return

	# AI 领先 500 m → 应该收油
	player_progress[0] = -0.5
	drv.update_band()
	var band_behind := _band_of(drv)
	if band_behind >= 1.0:
		_fail("AI 领先 500 m 时系数是 %.3f，应该 < 1（AI 要让玩家追）" % band_behind)
		return

	# 贴身（20 m，死区内）→ 不动
	player_progress[0] = 0.02
	drv.update_band()
	var band_close := _band_of(drv)
	if absf(band_close - 1.0) > 0.0001:
		_fail("差距在死区内时系数是 %.3f，应该正好是 1" % band_close)
		return
	_ok("进度差 → 系数：落后提速 / 超前收油 / 死区内不动")


## 2. 系数的取值范围
func _check_band_bounds() -> void:
	var drv := AIDriver.new()
	drv.progress_length = 1000.0
	var player_progress := [0.0]
	drv.player_progress_provider = func() -> float: return player_progress[0]
	var lo := 1.0 - AIDriver.BAND_DOWN
	var hi := 1.0 + AIDriver.BAND_UP
	for gap in [-100.0, -3.0, -0.5, 0.0, 0.5, 3.0, 100.0]:
		player_progress[0] = gap
		drv.update_band()
		var b := _band_of(drv)
		if b < lo - 0.0001 or b > hi + 0.0001:
			_fail("差距 %.1f m 时系数 %.3f，超出 [%.2f, %.2f]" % [gap * 1000.0, b, lo, hi])
			return
	_ok("系数始终落在 [%.2f, %.2f]" % [lo, hi])


## 3. 没有进度提供者时（门禁 / 演示车）不启用橡皮筋
func _check_no_provider() -> void:
	var drv := AIDriver.new()
	drv.progress_length = 1000.0
	drv.update_band()
	var b := _band_of(drv)
	if absf(b - 1.0) > 0.0001:
		_fail("没有进度提供者时系数是 %.3f，应该恒为 1" % b)
		return
	_ok("没有进度提供者时系数恒为 1（门禁 / 演示车不受橡皮筋影响）")


## 4. 目标速度不许超过物理上限
func _check_speed_cap() -> void:
	# 真实赛道 + 真实车，才能拿到两条剖面
	var lib := MaterialLib.new(20260901)
	var built := Cases.build_world(Cases.menu_case("desert"), lib)
	var path: TrackPath = built["path"]
	var world: Dictionary = built["world"]

	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = world["shape"]
	body.add_child(cs)
	root.add_child(body)

	var car := CarFactory.build_default(lib, "B") as RallyCar
	car.place_on_ground(Vector3.ZERO, 0.0, 0.0)
	root.add_child(car)

	var drv := AIDriver.new()
	drv.setup(car, path.build_route(Cases.take_of({"take_all": true}, path)))
	drv.max_speed = 26.0
	drv.safety_factor = 0.85
	drv.player_progress_provider = func() -> float: return 1.0   # 玩家领先一整圈
	# 剖面在 _ready 里建，这里同步建一次：不用等帧，免得检查函数变成协程
	# （await 会让后面的检查项来不及跑，门禁就「假通过」了）。
	drv._build_speed_profile()
	# 系数是在 _physics_process 里更新的，这里驱动没进场景树，手动刷一次
	drv.update_band()

	var over := 0
	for k in drv.route.sample_count:
		if drv.current_target_speed(k) > drv.limit_speed_at(k) + 0.0001:
			over += 1
	if over > 0:
		_fail("有 %d 个采样点的目标速度超过了物理上限" % over)
		return
	# 橡皮筋拉满时应该明显高于基准剖面（不然橡皮筋根本没起作用）
	var base_sum := 0.0
	var band_sum := 0.0
	for k in drv.route.sample_count:
		base_sum += drv.target_speed_at(k)
		band_sum += drv.current_target_speed(k)
	if band_sum <= base_sum:
		_fail("玩家领先一整圈时，橡皮筋后的目标速度没有比基准高（%.1f ≤ %.1f）" % [
			band_sum, base_sum])
		return
	_ok("目标速度始终不超过物理上限；橡皮筋拉满时确实比基准快")


## 读回橡皮筋系数
func _band_of(drv: AIDriver) -> float:
	return drv.band_factor()
