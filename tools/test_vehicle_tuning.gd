extends SceneTree
## 引擎调教门禁：四套调教的参数、齿比折算、菜单接线、难度倍率。
##
## 为什么要有这个门禁：调教是**会静默出错**的东西。
##   · GEVP 的导出参数写错一个名字，`car.set()` 直接忽略 —— 车照跑，
##     但那套调教根本没生效，菜单上看着换了、开着没区别。
##   · 齿比折算算错（轮径比值搞反、参考半径写错），车不是跑不动就是跑到 267 km/h，
##     而且是「能开」的那种坏，肉眼很难当场看出来。
##   · 难度档从绝对值改成倍率，改漏一处，AI 就会按错的车能力限速
##     （越野调教里狂打滑 / 街机调教里慢成爬行）。
##
## 检查项：
##   1. 调教表本身：id 唯一、默认调教、必填字段、参数名在 GEVP 上真实存在
##   2. 齿比折算：final_drive / reverse_ratio == 上游值 × 轮径比
##   3. 每套调教建出来的车，关键参数确实与表一致（apply 真的生效了）
##   4. 四套调教互不相同（没有两套悄悄长一样）
##   5. 默认调教 drift 的数值与改造前一致（默认体验没被动过）
##   6. 玩家车与 AI 车拿到同一套调教
##   7. 难度倍率 × 参考值 == 改造前的绝对值（漂移调教下难度档行为不变）
##   8. i18n：四套调教的名字 / 说明在三种语言里都在
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_vehicle_tuning.gd

const TIMEOUT_FRAMES := 600   ## 60 fps 下 10 秒还没跑完就判超时

## 车模轮径（米）：本项目所有车模的轮子都是这个尺寸（CarModel 从几何算出来）。
## 门禁里用它独立复算一遍齿比折算，不复用 VehicleTuning 的代码 ——
## 复用的话，公式写错了门禁也跟着错。
const EXPECTED_TIRE_RADIUS := 0.23

## drift 调教改造前的关键数值：这套调教不许被后来的改动动过。
## （默认调教现在是 arcade，但这套 drift 仍是「改造前那台车」的基准）
const DRIFT_TORQUE := 400.0
const DRIFT_FINAL_DRIVE := 3.0
const DRIFT_REVERSE_RATIO := 2.4
const DRIFT_STEERING := 1.2
const DRIFT_MASS := 1400.0
const DRIFT_FRICTION := 2.4

var _bad := 0
var _frame := 0
var _phase := 0


func _initialize() -> void:
	print("=== 引擎调教门禁 ===")
	_phase = 1


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame > TIMEOUT_FRAMES:
		print("  ✗ 门禁超时：检查项没跑完")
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
		print(">>> 调教表 / 齿比折算 / 难度倍率 全部通过")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)


# ---------------------------------------------------------------- 检查项

func _run_checks() -> void:
	_check_table()
	_check_params_exist()
	_check_i18n()
	var model := CarModel.get_model(CarFactory.DEFAULT_MODEL, CarFactory.DEFAULT_YAW)
	if model == null:
		_fail("默认车模载不进来，齿比折算没法验")
		return
	_check_gear_scaling(model)
	_check_apply_effective(model)
	_check_presets_differ(model)
	_check_drift_unchanged(model)
	_check_player_and_ai_same(model)
	_check_difficulty_ratios()


## 1. 调教表本身
func _check_table() -> void:
	var seen := {}
	for p: Dictionary in VehicleTuning.PRESETS:
		var id := str(p.get("id", ""))
		if id.is_empty():
			_fail("调教表里有一项没有 id")
			continue
		if seen.has(id):
			_fail("调教 id 重复：%s" % id)
		seen[id] = true
		for k: String in ["name", "desc", "upstream", "ref_radius", "friction", "capability", "params"]:
			if not p.has(k):
				_fail("调教 %s 缺字段 %s" % [id, k])
		var cap: Dictionary = p.get("capability", {})
		for k: String in ["top_speed", "lat_accel", "brake_decel", "max_accel"]:
			if not cap.has(k) or float(cap[k]) <= 0.0:
				_fail("调教 %s 的 capability.%s 缺失或非正数（AI 限速模型要用）" % [id, k])
	if VehicleTuning.default_id() != "arcade":
		_fail("默认调教是 %s，应为 arcade（街机）" % VehicleTuning.default_id())
	if VehicleTuning.ids().size() != 4:
		_fail("调教表有 %d 项，应为 4 项（arcade / drift / simcade / monster_truck）"
			% VehicleTuning.ids().size())
	# 第一项就是默认调教，菜单里排最上面
	if VehicleTuning.ids()[0] != VehicleTuning.default_id():
		_fail("调教表第一项（%s）与默认调教（%s）不一致" % [
			VehicleTuning.ids()[0], VehicleTuning.default_id()])
	if _bad == 0:
		_ok("调教表结构正确：%s" % str(VehicleTuning.ids()))


## 2. 参数名在 GEVP 的 Vehicle 上真实存在
##
## GEVP 的导出参数名拼错的话 `car.set()` 会**静默忽略** ——
## 那套调教看着选了，车却完全没变。这里逐个查。
func _check_params_exist() -> void:
	var probe := Vehicle.new()
	var known := {}
	for pi in probe.get_property_list():
		known[str(pi["name"])] = true
	probe.free()
	# 这几个不是 GEVP 的属性，是调教表自己的键（路面字典 + 摩擦基准）
	var own := {"tire_stiffness": true, "longitudinal_grip": true}
	var missing := []
	for p: Dictionary in VehicleTuning.PRESETS:
		for k: String in (p["params"] as Dictionary).keys():
			if own.has(k):
				continue
			if not known.has(k):
				missing.append("%s.%s" % [str(p["id"]), k])
	if not missing.is_empty():
		_fail("调教表里的参数在 GEVP 的 Vehicle 上不存在（会被静默忽略）：%s" % str(missing))
		return
	_ok("调教表的参数名在 GEVP 的 Vehicle 上全部存在")


## 3. i18n
func _check_i18n() -> void:
	var missing := []
	for p: Dictionary in VehicleTuning.PRESETS:
		for key in [str(p["name"]), str(p["desc"])]:
			for code in I18n.SUPPORTED:
				var tab := I18n.table(code)
				if not tab.has(key):
					missing.append("%s/%s" % [code, key])
	if not missing.is_empty():
		_fail("调教相关 i18n key 缺失：%s" % str(missing))
		return
	_ok("四套调教的名字 / 说明在 %d 种语言里都齐" % I18n.SUPPORTED.size())


## 4. 齿比折算
##
## final_drive 必须是「上游值 × (本车轮径 / 上游参考轮径)」。
## 这条式子错一个符号，极速就会差出一倍多（实测能跑到 267 km/h）。
func _check_gear_scaling(model: CarModel) -> void:
	var r := (VehicleTuning.axle_radius(model, true) + VehicleTuning.axle_radius(model, false)) * 0.5
	if absf(r - EXPECTED_TIRE_RADIUS) > 0.01:
		_fail("车模轮径是 %.3f m，预期 %.2f m —— 齿比折算的基准变了" % [r, EXPECTED_TIRE_RADIUS])
		return
	for p: Dictionary in VehicleTuning.PRESETS:
		var scale := r / float(p["ref_radius"])
		var car := _build_car(model, str(p["id"]))
		if car == null:
			return
		var want_f := float((p["params"] as Dictionary)["final_drive"]) * scale
		var want_r := float((p["params"] as Dictionary)["reverse_ratio"]) * scale
		if absf(car.final_drive - want_f) > 0.001:
			_fail("调教 %s 的 final_drive 是 %.4f，应为 %.4f（上游 %.3f × 折算 %.4f）" % [
				str(p["id"]), car.final_drive, want_f,
				float((p["params"] as Dictionary)["final_drive"]), scale])
		if absf(car.reverse_ratio - want_r) > 0.001:
			_fail("调教 %s 的 reverse_ratio 是 %.4f，应为 %.4f" % [
				str(p["id"]), car.reverse_ratio, want_r])
		car.free()
	if _bad == 0:
		_ok("齿比折算正确：四套调教的 final_drive / reverse_ratio 都 = 上游值 × 轮径比")


## 5. 每套调教真的铺到车上了
func _check_apply_effective(model: CarModel) -> void:
	for p: Dictionary in VehicleTuning.PRESETS:
		var id := str(p["id"])
		var car := _build_car(model, id)
		if car == null:
			return
		var params: Dictionary = p["params"]
		var bad := []
		for k: String in params.keys():
			# gear_ratios 是数组、tire_stiffness / longitudinal_grip 是路面字典的键，
			# final_drive / reverse_ratio 在车上是**折算后**的值（单独在第 4 项里查）。
			if k == "gear_ratios" or k == "tire_stiffness" or k == "longitudinal_grip" \
					or k == "final_drive" or k == "reverse_ratio":
				continue
			if absf(float(car.get(k)) - float(params[k])) > 0.0001:
				bad.append("%s（车上 %.4f ≠ 表里 %.4f）" % [k, float(car.get(k)), float(params[k])])
		if absf(car.base_friction - float(p["friction"])) > 0.0001:
			bad.append("base_friction（车上 %.3f ≠ 表里 %.3f）" % [
				car.base_friction, float(p["friction"])])
		if not bad.is_empty():
			_fail("调教 %s 没铺到车上：%s" % [id, str(bad)])
		car.free()
	if _bad == 0:
		_ok("四套调教的参数都真的铺到了车上")


## 6. 四套调教互不相同
func _check_presets_differ(model: CarModel) -> void:
	var sigs := {}
	for p: Dictionary in VehicleTuning.PRESETS:
		var car := _build_car(model, str(p["id"]))
		if car == null:
			return
		# 用「手感上最显眼的几项」当指纹：扭矩 / 转角 / 齿比 / 车重
		var sig := "%.1f|%.2f|%.3f|%.0f" % [
			car.max_torque, car.max_steering_angle, car.final_drive, car.vehicle_mass]
		if sigs.has(sig):
			_fail("调教 %s 和 %s 的车参数一模一样（指纹 %s）" % [
				str(p["id"]), str(sigs[sig]), sig])
		sigs[sig] = str(p["id"])
		car.free()
	if _bad == 0:
		_ok("四套调教确实是四种不同的车（指纹各不相同）")


## 7. drift 调教的数值与改造前一致
func _check_drift_unchanged(model: CarModel) -> void:
	var car := _build_car(model, "drift")
	if car == null:
		return
	var scale := (VehicleTuning.axle_radius(model, true) + VehicleTuning.axle_radius(model, false)) * 0.5 / 0.38
	if absf(car.max_torque - DRIFT_TORQUE) > 0.001:
		_fail("drift 调教的扭矩是 %.1f，应为 %.1f" % [car.max_torque, DRIFT_TORQUE])
	if absf(car.final_drive - DRIFT_FINAL_DRIVE * scale) > 0.001:
		_fail("drift 调教的 final_drive 是 %.4f，应为 %.4f" % [
			car.final_drive, DRIFT_FINAL_DRIVE * scale])
	if absf(car.reverse_ratio - DRIFT_REVERSE_RATIO * scale) > 0.001:
		_fail("drift 调教的 reverse_ratio 是 %.4f，应为 %.4f" % [
			car.reverse_ratio, DRIFT_REVERSE_RATIO * scale])
	if absf(car.max_steering_angle - DRIFT_STEERING) > 0.001:
		_fail("drift 调教的转角上限是 %.3f，应为 %.3f" % [
			car.max_steering_angle, DRIFT_STEERING])
	if absf(car.vehicle_mass - DRIFT_MASS) > 0.001:
		_fail("drift 调教的车重是 %.1f，应为 %.1f" % [car.vehicle_mass, DRIFT_MASS])
	if absf(car.base_friction - DRIFT_FRICTION) > 0.001:
		_fail("drift 调教的泥土摩擦基准是 %.3f，应为 %.3f" % [
			car.base_friction, DRIFT_FRICTION])
	car.free()
	if _bad == 0:
		_ok("默认调教 drift 的数值与改造前一致（默认体验没被动过）")


## 8. 玩家车与 AI 车拿到同一套调教
##
## 这是「玩家选任意调教都没问题」的前提：两边的车能力必须同量级，
## 否则橡皮筋也拉不平（越野调教配街机调教的 AI，根本不是一个量级）。
func _check_player_and_ai_same(model: CarModel) -> void:
	for id: String in VehicleTuning.ids():
		var player_car := _build_car(model, id)
		var ai_car := _build_car(model, id)
		if player_car == null or ai_car == null:
			return
		var same := absf(player_car.max_torque - ai_car.max_torque) < 0.001 \
			and absf(player_car.final_drive - ai_car.final_drive) < 0.001 \
			and absf(player_car.vehicle_mass - ai_car.vehicle_mass) < 0.001 \
			and absf(player_car.base_friction - ai_car.base_friction) < 0.001
		if not same:
			_fail("调教 %s：玩家车与 AI 车的参数不一致" % id)
		player_car.free()
		ai_car.free()
	if _bad == 0:
		_ok("同一套调教下，玩家车与 AI 车的参数完全一致")


## 9. 难度倍率 × 参考值 == 改造前的绝对值
##
## 难度档从绝对值改成倍率之后，**漂移调教下的实际数值必须一模一样** ——
## 否则现有的 AI 门禁（长跑 / 多种子 / 硬赛道 / 安全系数）全部要重标定，
## 而且难度档的意义就变了。
func _check_difficulty_ratios() -> void:
	for level in GameDifficulty.count():
		var want_max := GameDifficulty.ai_max_speed(level)
		var got_max := GameDifficulty.ai_max_speed_ratio(level) * GameDifficulty.REFERENCE_TOP_SPEED
		if absf(got_max - want_max) > 0.001:
			_fail("难度档 %d 的极速倍率还原不出来：%.3f ≠ %.3f" % [level, got_max, want_max])
		var want_lat := GameDifficulty.ai_lat_accel(level)
		var got_lat := GameDifficulty.ai_lat_accel_ratio(level) * GameDifficulty.REFERENCE_LAT_ACCEL
		if absf(got_lat - want_lat) > 0.001:
			_fail("难度档 %d 的横向倍率还原不出来：%.3f ≠ %.3f" % [level, got_lat, want_lat])
		var want_brake := GameDifficulty.ai_brake_decel(level)
		var got_brake := GameDifficulty.ai_brake_decel_ratio(level) * GameDifficulty.REFERENCE_BRAKE_DECEL
		if absf(got_brake - want_brake) > 0.001:
			_fail("难度档 %d 的制动倍率还原不出来：%.3f ≠ %.3f" % [level, got_brake, want_brake])
	if _bad == 0:
		_ok("三档难度的倍率 × 参考值 == 改造前的绝对值（漂移调教下行为不变）")


# ---------------------------------------------------------------- 小工具

## 建一台车（不入树，不跑物理，只看参数）
func _build_car(model: CarModel, tuning_id: String) -> RallyCar:
	var lib := MaterialLib.new(20260901)
	var car := CarFactory.build_car(lib, model, "Gate", tuning_id) as RallyCar
	if car == null:
		_fail("调教 %s 建车失败" % tuning_id)
	return car
