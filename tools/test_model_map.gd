extends SceneTree
## 模型地图门禁：真实几何体地图（external_model）必须跟路线严丝合缝。
##
## 为什么单独写一个门禁
## ------------------
## 现有门禁测的都是「程序化地图」那条路：地形是高度场、路面是沿中心线铺的 ribbon。
## 模型地图走的是完全另一条路：
##   · 地面是模型的三角网格（不是高度场）
##   · 路面是模型自带的（不是程序化 ribbon）
##   · 路线是**从同一个模型里反推出来的**（tools/import_nfs5_geometry.mjs）
##
## 所以「路线和模型对不对得上」这件事，别的门禁一条都测不到。
## 而它对不齐的后果是硬伤：车出生在路面下方（路不见了），
## 或者路面高度跟抓地力判定用的中心线高度不一致（车在柏油上却按土路算摩擦）。
##
## 判据
## ----
##   1) 模型能加载（三角数 / 材质数不为零）
##   2) 碰撞体在树里、射线能打到它
##   3) 沿全线抽样：**贴着路面**打的射线必须命中，且命中高度与路线高程一致（±1.5 m）
##   4) 出生点同理 —— 车必须正好落在路面上
##
## ⚠️ 为什么用「贴着路面打的窄窗口射线」而不是「从天上打下来」
##   模型里有回头弯：上一层赛道的路面就在下一层**正上方**约 9 m。
##   从天上打下来的射线会先撞到上面那层 —— 测到的不是本层的路面。
##   （实测：从上往下打 ±40 m，命中点系统性比路线高 8.85 m；贴着路面打则完全吻合。）
##   所以射线窗口取「路线高程 ± 3 m」，只测本层路面。
##
## ⚠️ 为什么全程写文件日志而不是 print
##   headless 下 stdout 是块缓冲的，管道里看不到进度 ——
##   脚本卡在哪一步都看不出来，只能看到进程在那儿空转。
##   写文件 + flush，每一步都能立刻看到。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_model_map.gd

## 抽样步长（路线点）：太密没必要，太疏会漏掉叠层路段。
const SAMPLE_STEP := 20
## 路面高度容差（米）：模型路面跟中心线的高程差。
## 1.5 m 是「路面不平 + 中心线取中点」的量级；再大就说明两边根本不是同一条路。
const HEIGHT_TOL := 1.5
## 射线窗口（米）：以路线点高程为中心上下各取多少。
## 3 m 足以覆盖路面本身的起伏，又不会碰到上一层赛道（隔了约 9 m）。
const RAY_HALF := 3.0

## 物理帧要等碰撞体进物理空间：加进树后的前两帧物理服务器才认。
const WARMUP_FRAMES := 3

var _log: FileAccess = null
var _state := 0
var _frame := 0
var _model: Node3D = null
var _path: TrackPath = null
var _fails: Array[String] = []
var _hits := 0
var _checked := 0
var _worst := 0.0
var _worst_at := 0


func _initialize() -> void:
	_log = FileAccess.open("res://build/logs/test_model_map.log", FileAccess.WRITE)
	_logln("=== 模型地图门禁 ===")
	for m: MapDef in MapLibrary.all():
		if str(m.external_model).is_empty():
			continue
		_logln("--- %s：模型 %s" % [str(m.id), str(m.external_model)])
		_path = TrackPath.generate(m.spec())
		var res: Dictionary = ModelMap.load(str(m.external_model))
		if not bool(res.get("ok", false)):
			_fails.append("%s：模型加载失败：%s" % [str(m.id), str(res.get("error", ""))])
			return
		_logln("    三角 %d，材质 %d" % [int(res["triangles"]), int(res["materials"])])
		if int(res["triangles"]) < 1000:
			_fails.append("%s：模型三角数只有 %d —— 不像是一张完整赛道" % [str(m.id), int(res["triangles"])])
		if int(res["materials"]) <= 0:
			_fails.append("%s：模型没有材质" % str(m.id))
		_model = res["node"] as Node3D
		if _model == null:
			_fails.append("%s：模型节点是空的" % str(m.id))
			return
		root.add_child(_model)
		_state = 1


func _logln(s: String) -> void:
	if _log == null:
		return
	_log.store_line(s)
	_log.flush()


## 不用 await —— SceneTree._process 的返回值契约是 bool，
## 里面挂 await 会把「跑完了」的信号弄丢（脚本就永远空转下去）。
func _process(_delta: float) -> bool:
	_frame += 1
	if _state != 1:
		return false
	if _frame < WARMUP_FRAMES:
		return false
	_state = 2
	var space := root.get_world_3d().direct_space_state
	if space == null:
		_fails.append("拿不到物理空间")
		_finish()
		return true
	_check_route(space)
	_finish()
	return true


## 沿路线抽样：模型路面（射线命中）的高度必须跟路线点的高程一致。
func _check_route(space: PhysicsDirectSpaceState3D) -> void:
	var pts := _path.points
	for i in range(0, pts.size(), SAMPLE_STEP):
		var p := pts[i]
		var q := PhysicsRayQueryParameters3D.create(
			Vector3(p.x, p.y + RAY_HALF, p.z), Vector3(p.x, p.y - RAY_HALF, p.z))
		var hit := space.intersect_ray(q)
		_checked += 1
		if hit.is_empty():
			_fails.append("路线第 %d 点 (%.0f, %.0f, %.0f) 下面没有模型路面 —— 路在这儿断了" % [
				i, p.x, p.y, p.z])
			continue
		var hy := float(hit["position"].y)
		var d := absf(hy - p.y)
		if d > _worst:
			_worst = d
			_worst_at = i
		if d > HEIGHT_TOL:
			_fails.append("路线第 %d 点高程 %.2f m，模型路面在 %.2f m —— 差 %.2f m（模型和路线对不上）" % [
				i, p.y, hy, d])
		else:
			_hits += 1
	# 出生点单独查：车必须正好落在路面上
	var si := _path.start_index
	var sp := pts[si]
	var q2 := PhysicsRayQueryParameters3D.create(
		Vector3(sp.x, sp.y + RAY_HALF, sp.z), Vector3(sp.x, sp.y - RAY_HALF, sp.z))
	var hit2 := space.intersect_ray(q2)
	if hit2.is_empty():
		_fails.append("出生点下面是空的 —— 车会掉进虚空")
	else:
		var hy2 := float(hit2["position"].y)
		_logln("    出生点：路线 %.2f m，模型路面 %.2f m，差 %.2f m" % [sp.y, hy2, absf(hy2 - sp.y)])
		if absf(hy2 - sp.y) > HEIGHT_TOL:
			_fails.append("出生点高差 %.2f m —— 车出生时不是贴在路面上" % absf(hy2 - sp.y))
	_logln("    抽样 %d 点：命中 %d，最大高差 %.2f m（第 %d 点）" % [_checked, _hits, _worst, _worst_at])


func _finish() -> void:
	_logln("")
	if _fails.is_empty():
		_logln("=== 全部通过 ===")
		quit(0)
	else:
		_logln("=== 未通过（%d 项）===" % _fails.size())
		for f in _fails:
			_logln("  - %s" % f)
		quit(1)
