extends SceneTree
## 比赛状态机自检：3 圈后应进入 FINISHED，并给出总时间/最佳圈。
## 运行: godot --headless --path . -s res://tools/test_race.gd

var _frame := 0
var race: RaceManager
var car: RallyCar


func _initialize() -> void:
	race = RaceManager.new()
	root.add_child(race)
	race.total_laps = 3
	race.gate_count = 10
	var lib := MaterialLib.new(77)
	car = CarFactory.build_car(lib, Color.RED, "P")
	root.add_child(car)
	race.player = car
	race.racers.append({"node": car, "progress": 0.0})
	race.start_countdown()


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame == 260:
		race.state = RaceManager.State.RACING
		print("倒计时结束，state=", race.state)
	# 依次通过 10 个检查点，共 3 圈
	if _frame > 260 and _frame % 20 == 0:
		var g := (race.next_gate)
		race.notify_gate(g, car)
		var lines := []
		for i in race.completed_laps:
			lines.append(race.best_lap)
		print("  gate=%d -> next=%d  完成圈数=%d  state=%d (2=完赛)  best=%.2f  total=%.2f" % [
			g, race.next_gate, race.completed_laps, race.state, race.best_lap, race.race_time])
		if race.state == RaceManager.State.FINISHED:
			print(">>> 完赛流程正常：state=FINISHED")
			print(">>> 汇总: 总时间=%.1fs 最佳圈=%.2fs 圈数=%d" % [race.race_time, race.best_lap, race.completed_laps])
			# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
			quit(0)
			return true
		if _frame > 260 + 40 * 40:
			print(">>> 异常：未进入完赛状态")
			quit(1)
			return true
	return false
