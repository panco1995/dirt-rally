extends SceneTree
## 赛道路基挖填校验器：量化「路面高度 vs 自然地形」的偏离量与路肩/路面坡度。
##
## 为什么需要这个工具：
##   赛道生成器把纵向剖面整形到 <= 12% 坡度。整形意味着路面不再严格贴合
##   自然地形 —— 会出现「挖」（路低于地形，切出堑沟）或「填」（路高于地形，堆出
##   路堤）。世界生成是按 lerpf(flat, base, t) 把地形抹到路面高度的，偏离越大，
##   路肩越陡：车会撞上路堑边缘的坎，或者被路堤的斜坡弹飞。
##
## 测量方法：
##   坡度一律用 WorldGen.height_at() 取「真实地形高度」再差分，间距 1 m
##   —— 和世界生成的网格分辨率（world_size + 1，即 1 m 一格）对齐，
##   量到的就是车真正压着的那个面，而不是解析公式的纸面值。
##
## 物理依据
##   路肩过渡带 = ROAD_FEATHER(15 m) - ROAD_HALF_WIDTH(4 m) = 11 m
##   过渡带用 smoothstep，最大斜率出现在 t=0.5 处，峰值 = 平均斜率 × 1.5
##
## 关于路肩坡度的判据：
##   自然地形本身就很陡（三个噪声倍频各自的理论最大坡度都接近 29%，
##   实测「路面完全贴合地形」的零偏差版本路肩就有 50%~93%），
##   所以路肩陡度只作为观测量输出，不作判据；判据落在挖填深度上。
##
## 跑法: godot --headless --path . -s res://tools/test_track_bed.gd

const SEEDS := [20260901, 11111, 22222, 33333, 44444, 55555, 66666, 77777, 88888, 99999]
const RADII := [95.0, 60.0, 45.0, 35.0, 28.0, 22.0]

# --- 可通行性硬约束 ---
const MAX_CUT := 4.0       ## 最大挖方深度（m）：超过就是在切峡谷
const MAX_FILL := 4.0      ## 最大填方高度（m）：超过就是在堆路堤
const MAX_AVG_DEV := 2.0   ## 平均挖填偏离（m）
const MAX_ROAD_GRADE := 0.12 ## 路面（d <= 4 m）实测坡度上限

const OFFS := [4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0, 12.0, 13.0, 14.0, 15.0]  ## 路肩采样距离（m）


func _initialize() -> void:
	print("=== 赛道路基挖填校验 ===")
	print("  约束: 挖深 <= %.1f m   填高 <= %.1f m   平均偏离 <= %.1f m   路面坡度 <= %.0f%%" % [
		MAX_CUT, MAX_FILL, MAX_AVG_DEV, MAX_ROAD_GRADE * 100.0])
	print("")

	var bad := 0
	var total := 0
	print("--- 多种子扫描（基准半径 95 m）---")
	print("  种子        圈长   最大挖深   最大填高   平均偏离   路面坡度   路肩(固有)   判定")
	for seed in SEEDS:
		var r := _analyze(seed, 95.0)
		total += 1
		var fails := _check(r)
		if not fails.is_empty():
			bad += 1
		print("  %-9d %6.1f m %8.2f m %8.2f m %8.2f m %8.2f%% %8.1f%%(%4.1f%%)   %s" % [
			seed, float(r["length"]), float(r["max_cut"]), float(r["max_fill"]),
			float(r["avg_dev"]), float(r["road_grade"]) * 100.0,
			float(r["max_shoulder"]) * 100.0, float(r["base_shoulder"]) * 100.0,
			"通过" if fails.is_empty() else "未达标: " + ", ".join(fails)])

	print("")
	print("--- 基准半径扫描（种子 %d）---" % SEEDS[0])
	print("  半径   圈长   最大挖深   最大填高   平均偏离   路面坡度   路肩(固有)   判定")
	for radius in RADII:
		var r := _analyze(SEEDS[0], radius)
		total += 1
		var fails := _check(r)
		if not fails.is_empty():
			bad += 1
		print("  %4.0f m %6.1f m %8.2f m %8.2f m %8.2f m %8.2f%% %8.1f%%(%4.1f%%)   %s" % [
			radius, float(r["length"]), float(r["max_cut"]), float(r["max_fill"]),
			float(r["avg_dev"]), float(r["road_grade"]) * 100.0,
			float(r["max_shoulder"]) * 100.0, float(r["base_shoulder"]) * 100.0,
			"通过" if fails.is_empty() else "未达标: " + ", ".join(fails)])

	print("")
	print("=== 汇总 ===")
	print("  不合格赛道: %d / %d" % [bad, total])
	# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
	quit(0 if bad == 0 else 1)


func _check(r: Dictionary) -> Array[String]:
	var fails: Array[String] = []
	if float(r["max_cut"]) > MAX_CUT:
		fails.append("挖深 %.1f>%.0f" % [float(r["max_cut"]), MAX_CUT])
	if float(r["max_fill"]) > MAX_FILL:
		fails.append("填高 %.1f>%.0f" % [float(r["max_fill"]), MAX_FILL])
	if float(r["avg_dev"]) > MAX_AVG_DEV:
		fails.append("平均偏离 %.1f>%.0f" % [float(r["avg_dev"]), MAX_AVG_DEV])
	if float(r["road_grade"]) > MAX_ROAD_GRADE:
		fails.append("路面坡度 %.1f%%>%.0f%%" % [float(r["road_grade"]) * 100.0, MAX_ROAD_GRADE * 100.0])
	return fails


## 分析一张赛道的路基形态
func _analyze(seed: int, radius: float) -> Dictionary:
	var field := TerrainField.new(seed)
	var path := TrackPath.generate(field, seed, 420, radius)
	var n := path.sample_count

	# 基准路径：同样的 x/z，但路面高度 = 原始地形高度（改动前的行为，零偏离）
	var base_path := TrackPath.generate(field, seed, 420, radius)
	for i in n:
		var bp := base_path.points[i]
		base_path.points[i] = Vector3(bp.x, field.base_height(bp.x, bp.z), bp.z)

	var max_cut := 0.0        ## 挖方深度（正数）：路面低于自然地形
	var max_fill := 0.0       ## 填方高度（正数）：路面高于自然地形
	var dev_sum := 0.0
	var max_shoulder := 0.0   ## 开挖后的路肩最陡坡度（观测量）
	var base_shoulder := 0.0  ## 地形固有路肩最陡坡度（零偏离基准）
	var road_grade := 0.0     ## 路面实测坡度（d <= 4 m 区域）

	for i in n:
		var p := path.points[i]
		var base := field.base_height(p.x, p.z)
		var dev := p.y - base
		dev_sum += absf(dev)
		if dev < 0.0:
			max_cut = maxf(max_cut, -dev)
		else:
			max_fill = maxf(max_fill, dev)

		var tan := path.tangent_at(i)
		var nrm := Vector3(-tan.z, 0.0, tan.x)
		for side: float in [-1.0, 1.0]:
			var prev_h := 0.0
			var prev_b := 0.0
			var prev_d := 0.0
			for oi in OFFS.size():
				var d: float = OFFS[oi]
				var x: float = p.x + nrm.x * d * side
				var z: float = p.z + nrm.z * d * side
				# 真实地形高度（与车压着的网格同源），间距 1 m 与网格对齐
				var h := WorldGen.height_at(field, path, x, z)
				var hb := WorldGen.height_at(field, base_path, x, z)
				if oi > 0:
					var dd := maxf(d - prev_d, 0.0001)
					max_shoulder = maxf(max_shoulder, absf(h - prev_h) / dd)
					base_shoulder = maxf(base_shoulder, absf(hb - prev_b) / dd)
					# d = 4~5 这一格还在平直区边缘，用它代表路面坡度
					if oi == 1:
						road_grade = maxf(road_grade, absf(h - prev_h) / dd)
				prev_h = h
				prev_b = hb
				prev_d = d

	return {
		"length": path.total_length,
		"max_cut": max_cut,
		"max_fill": max_fill,
		"avg_dev": dev_sum / float(maxi(n, 1)),
		"max_shoulder": max_shoulder,
		"base_shoulder": base_shoulder,
		"road_grade": road_grade,
	}
