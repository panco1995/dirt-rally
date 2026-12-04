extends Node
class_name RaceManager
## 比赛流程：倒计时（3 秒）-> 逐圈计时 -> 名次统计 -> 完赛。

signal countdown_tick(value: int)
signal countdown_finished()
signal lap_completed(lap: int, lap_time: float)
signal checkpoint_passed(count: int, total: int)
signal race_finished(summary: Dictionary)

enum State { COUNTDOWN, RACING, FINISHED }

var total_laps := 3
var gate_count := 0
## 单圈（点到点）赛道：检查点沿赛道从起点排到终点，按顺序过完最后一个就完赛。
## 没有「圈」的概念 —— 不需要过起跑线，也不需要 total_laps。
var sprint := false
var state: State = State.COUNTDOWN

var race_time := 0.0
var lap_time := 0.0
var best_lap := 0.0
var completed_laps := 0
var next_gate := 0
var checkpoints_hit := 0
var player_rank := 1
var racer_total := 1

var player: RallyCar
var racers: Array = []          ## [{node: Node, progress: float}]
var countdown_value := 3.0

var _countdown := 2.999
var _lap_running := false
var _finished := false


func setup(p_total_laps: int, p_gate_count: int) -> void:
	total_laps = p_total_laps
	gate_count = p_gate_count


func start_countdown() -> void:
	state = State.COUNTDOWN
	_countdown = 2.999


func _process(delta: float) -> void:
	match state:
		State.COUNTDOWN:
			_countdown -= delta
			countdown_value = max(_countdown, 0.0)
			var v := int(ceil(countdown_value))
			countdown_tick.emit(v)
			if _countdown <= 0.0:
				state = State.RACING
				countdown_finished.emit()
		State.RACING:
			race_time += delta
			# 单圈没有「过起跑线才开始计时」这一步：发车就开始算本圈用时
			if _lap_running or sprint:
				lap_time += delta
		State.FINISHED:
			pass


## 玩家进入检查点
func notify_gate(index: int, body: Node) -> void:
	if state != State.RACING or body != player:
		return
	if index != next_gate:
		return
	checkpoints_hit += 1
	if sprint:
		# 单圈：门是沿赛道排好的，最后一个就是终点线
		next_gate = index + 1
		checkpoint_passed.emit(checkpoints_hit, gate_count)
		if next_gate >= gate_count:
			completed_laps = 1
			best_lap = race_time
			lap_completed.emit(1, race_time)
			_finish()
		return
	if next_gate == 0:
		if _lap_running:
			_complete_lap()
		else:
			_lap_running = true
			lap_time = 0.0
	next_gate = (next_gate + 1) % maxi(gate_count, 1)
	checkpoint_passed.emit(checkpoints_hit, gate_count)


func _complete_lap() -> void:
	completed_laps += 1
	var t := lap_time
	lap_time = 0.0
	_lap_running = true
	if best_lap <= 0.0 or t < best_lap:
		best_lap = t
	lap_completed.emit(completed_laps, t)
	if completed_laps >= total_laps:
		_finish()


func _finish() -> void:
	state = State.FINISHED
	_finished = true
	race_finished.emit({
		"total_time": race_time,
		"best_lap": best_lap,
		"laps": completed_laps,
		"rank": player_rank,
	})


## 每帧更新名次：按各车赛道进度排序
func update_rankings() -> int:
	if racers.size() <= 1:
		player_rank = 1
		racer_total = maxi(racers.size(), 1)
		return 1
	var sorted := racers.duplicate()
	sorted.sort_custom(func(a, b): return float(a["progress"]) > float(b["progress"]))
	for i in sorted.size():
		if sorted[i]["node"] == player:
			player_rank = i + 1
			break
	racer_total = racers.size()
	return player_rank


static func format_time(t: float) -> String:
	if t <= 0.0:
		return "--:--.--"
	var m := int(t / 60.0)
	var s := t - float(m) * 60.0
	return "%d:%05.2f" % [m, s]
