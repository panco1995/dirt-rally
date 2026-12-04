extends SceneTree
## AI 长跑门禁：整场比赛必须能跑完，不能有车永久卡死。
##
## 为什么需要它（现有门禁抓不到的问题）：
##   test_ai_seeds 每张图只跑 55 秒、只看 1 圈。而实际比赛的卡死发生在
##   **多圈之后**：AI 冲出赛道 → 车头横在赛道上（与赛道切线夹角 78°）→
##   对着侧方的目标点满舵 + 全油门 → 前轮转角不够，原地僵住。
##   实测这段逻辑下 ai2 在 200 秒里跑了 0 圈、target_index 永远停在 353，
##   速度 0.03 m/s，而 55 秒的门禁完全看不出来。
##
## 判据不是「跑完 3 圈」（那还要看 AI 快不快），而是：
##   **在足够长的时间里，没有哪台车的赛道进度停滞不动**。
## 停滞 = 连续 STALL_LIMIT 秒内 target_index 前进不超过 STALL_PROGRESS 个采样点。
## 这比看圈数稳：圈数受速度影响，进度停滞是纯粹的死锁特征。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_ai_long_run.gd

const SECONDS := 200.0          ## 跑多久（60 fps）
const STALL_LIMIT := 45.0       ## 连续这么多秒进度不前进就算停滞
const STALL_PROGRESS := 12      ## 前进超过这么多采样点就不算停滞
const MIN_LAPS := 2             ## 每台 AI 至少要跑完的圈数（200 s 内）

var _main: Node3D
var _started := false
var _frame := 0
var _done := false

## 每台车的停滞追踪：{name: {"mark": 已经过的总进度, "sec": 停滞秒数, "worst": 最长停滞}}
var _track := {}
var _bad := 0


func _initialize() -> void:
	print("=== AI 长跑门禁（%d 秒）===" % int(SECONDS))
	_main = load("res://scenes/main.tscn").instantiate()
	root.add_child(_main)


func _press_start_key() -> void:
	var down := InputEventKey.new()
	down.keycode = KEY_SPACE
	down.physical_keycode = KEY_SPACE
	down.pressed = true
	Input.parse_input_event(down)
	var up := InputEventKey.new()
	up.keycode = KEY_SPACE
	up.physical_keycode = KEY_SPACE
	up.pressed = false
	Input.parse_input_event(up)


func _process(_delta: float) -> bool:
	if not _started:
		if _main.get("player") == null:
			return false
		_press_start_key()
		if _main.get("_loading_layer") != null:
			return false
		_started = true
		return false

	_frame += 1
	if _frame < 120:
		return false

	# 每 0.5 秒采样一次
	if _frame % 30 == 0:
		_sample()

	if _frame >= int(SECONDS * 60.0) and not _done:
		_done = true
		_report()
		quit(0 if _bad == 0 else 1)
		return true
	return false


## 累计进度用「圈数 × 路线采样点数 + 当前路线索引」，这样跨圈也能单调比较。
## 注意分母是**路线**的采样点数（走分叉的路线比主线短、点数少），不是主线的。
func _total_progress(drv: AIDriver) -> int:
	return drv.laps_done * drv.route.sample_count + drv.target_index


func _sample() -> void:
	var ais: Array = _main.get("ai_cars")
	var drv: Array = _main.get("ai_drivers")
	for i in ais.size():
		if i >= drv.size():
			continue
		var d: AIDriver = drv[i]
		var car = ais[i]
		if car == null or not is_instance_valid(car):
			continue
		var key := "ai%d" % i
		var prog := _total_progress(d)
		var rec: Dictionary = _track.get(key, {"mark": prog, "sec": 0.0, "worst": 0.0, "at": 0})
		# 用「圈数 × n + 索引」，跨圈时不会因为索引回绕而误判为倒退
		if prog - int(rec["mark"]) > STALL_PROGRESS:
			rec["mark"] = prog
			rec["sec"] = 0.0
		else:
			rec["sec"] = float(rec["sec"]) + 0.5
			if float(rec["sec"]) > float(rec["worst"]):
				rec["worst"] = rec["sec"]
				rec["at"] = d.target_index
		_track[key] = rec


func _report() -> void:
	print("")
	var ais: Array = _main.get("ai_cars")
	var drv: Array = _main.get("ai_drivers")
	print("  %-6s %6s %8s %10s %8s  %s" % ["车", "圈数", "进度", "最长停滞", "救援", "判定"])
	for i in ais.size():
		if i >= drv.size():
			continue
		var d: AIDriver = drv[i]
		var key := "ai%d" % i
		var worst := float(_track.get(key, {}).get("worst", 0.0))
		var at := int(_track.get(key, {}).get("at", -1))
		var ok := true
		var why := ""
		if worst >= STALL_LIMIT:
			ok = false
			why = "停滞 %.0f s @ 索引 %d" % [worst, at]
		elif d.route.closed and d.laps_done < MIN_LAPS:
			ok = false
			why = "只跑了 %d 圈（至少 %d）" % [d.laps_done, MIN_LAPS]
		elif not d.route.closed and d.target_index < d.route.sample_count - 4:
			ok = false
			why = "单圈赛道没开到终点（索引 %d / %d）" % [d.target_index, d.route.sample_count]
		if not ok:
			_bad += 1
		print("  %-6s %6d %8.2f %8.1f s %8d  %s" % [
			key, d.laps_done, d.progress(), worst, d.recoveries,
			("✓" if ok else "✗ " + why)])

	print("")
	if _bad == 0:
		print(">>> %d 台 AI 在 %d 秒内都没有停滞，且各跑完 ≥%d 圈" % [
			ais.size(), int(SECONDS), MIN_LAPS])
	else:
		print(">>> %d 台 AI 不合格（停滞 / 圈数不足）" % _bad)
