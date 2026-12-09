extends SceneTree
## 诊断：把赛道平面走向画成 PNG（主线 + 分叉 + 跳板 + 盆地边界），并打印几何指标。
##
## 只出图和数据，不判红 —— 调生成器参数时用它看「这条赛道长什么样」。
##
## 跑法: godot --headless --path . -s res://tools/diag_track_plan.gd -- <地图 id>
##       godot --headless --path . -s res://tools/diag_track_plan.gd -- <seed> <layout> <basin> <length> [jumps] [forks]
##       （不带参数 = 把菜单里三张图各画一张，就是玩家实际玩的那三张）
## 输出: build/track_plan_<地图 id 或 seed_layout>.png

const OUT_DIR := "res://build"


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		# 不带参数：菜单里三张图各画一张
		for m: Dictionary in GameMenu.MAPS:
			_run(TrackPath.spec_of(m), int(m["seed"]), str(m["layout"]), float(m["basin"]), str(m["id"]))
		quit()
		return
	var spec: Dictionary
	var seed_v := 0
	var layout := "loop"
	var basin := 120.0
	var tag := ""
	if not args[0].is_valid_int():
		# 按地图 id：直接用菜单里那张图的配置（跟实际跑的赛道完全一致）
		var found := {}
		for m: Dictionary in GameMenu.MAPS:
			if str(m["id"]) == args[0]:
				found = m
				break
		if found.is_empty():
			print("没有这张图：%s（可选：%s）" % [args[0], str(GameMenu.MAPS.map(func(x: Dictionary) -> String: return str(x["id"])))])
			quit(1)
			return
		spec = TrackPath.spec_of(found)
		seed_v = int(found["seed"])
		layout = str(found["layout"])
		basin = float(found["basin"])
		tag = args[0]
	else:
		seed_v = int(args[0])
		layout = str(args[1]) if args.size() > 1 else "loop"
		basin = float(args[2]) if args.size() > 2 else 120.0
		var length := float(args[3]) if args.size() > 3 else 900.0
		var jumps := int(args[4]) if args.size() > 4 else 2
		var forks := int(args[5]) if args.size() > 5 else 2
		spec = TrackPath.spec_of({
			"seed": seed_v, "layout": layout, "basin": basin, "length": length,
			"jumps": jumps, "forks": forks,
		})
		tag = "%d_%s" % [seed_v, layout]
	_run(spec, seed_v, layout, basin, tag)
	quit()


## 画一张图 + 打印它的几何指标
func _run(spec: Dictionary, seed_v: int, layout: String, basin: float, tag: String) -> void:
	var t0 := Time.get_ticks_msec()
	var outline := TrackPath.outline_for(spec)
	var t1 := Time.get_ticks_msec()
	var field := TerrainField.new(seed_v, basin + 22.0, 60.0)
	var path := TrackPath.generate(field, spec)
	var t2 := Time.get_ticks_msec()
	var min_r := 1e9
	for r in path.radius_profile:
		min_r = minf(min_r, r)
	var max_g := 0.0
	for g in path.grade_profile:
		max_g = maxf(max_g, absf(g))
	var ys := 1e9
	var ye := -1e9
	for p in path.points:
		ys = minf(ys, p.y)
		ye = maxf(ye, p.y)
	print("seed=%d layout=%s basin=%.0f 目标长=%.0f" % [seed_v, layout, basin, float(spec["length"])])
	print("  平面走向 %d ms（尝试 %d 次）  高度 %d ms" % [t1 - t0, int(outline["attempts"]), t2 - t1])
	print("  主线 %d 点 / %.1f m   最紧弯 R=%.1f m   最大纵坡 %.1f%%   高差 %.1f m" % [
		path.sample_count, path.total_length, min_r, max_g * 100.0, ye - ys])
	# 直道分布：半径 >= 250 m 的连续段。
	# NFS6 式环线的「快」全靠这些直道 —— 跳板也只放得下直道上
	#（要 30 m 引道 + 20~60 m 落地区，且落地区不能偏离起跳方向 3 m）。
	var runs: Array[int] = []
	var run := 0
	for r in path.radius_profile:
		if r >= 250.0:
			run += 1
		else:
			if run > 0:
				runs.append(run)
			run = 0
	if run > 0:
		runs.append(run)
	var long_runs := 0
	for x in runs:
		if float(x) * path.spacing() >= 90.0:
			long_runs += 1
	var longest := 0
	for x in runs:
		longest = maxi(longest, x)
	print("  直道 %d 条（最长 %.0f m，够放跳板的 ≥90 m 的 %d 条）" % [
		runs.size(), float(longest) * path.spacing(), long_runs])
	for b in path.branches.size():
		var e := path.branches[b]
		var br := 1e9
		for r in e.radius:
			br = minf(br, r)
		print("  分叉 %d：主线 %d → %d   %d 点 / %.1f m（主线那段 %.1f m）  最紧弯 R=%.1f m" % [
			b, e.from_idx, e.to_idx, e.points.size(), e.length,
			float(e.to_idx - e.from_idx) * path.spacing(), br])
	for j in path.jumps:
		print("  跳板：边 %d  采样点 %d → %d  长 %.1f m" % [int(j["edge"]), int(j["start"]), int(j["lip"]), path.jump_xform(j).basis.z.length() * TrackPath.JUMP_LENGTH])
	_draw(path, spec, seed_v, tag, basin)


func _draw(path: TrackPath, _spec: Dictionary, _seed_v: int, tag: String, basin: float) -> void:
	var size := 900
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	img.fill(Color(0.16, 0.15, 0.13))
	var half := basin + 30.0
	var sc := float(size) * 0.5 / half
	for py in size:
		for px in size:
			var wx := (float(px) - float(size) * 0.5) / sc
			var wz := (float(py) - float(size) * 0.5) / sc
			if wx * wx + wz * wz > basin * basin:
				img.set_pixel(px, py, Color(0.30, 0.24, 0.18))
	_dot(img, Vector2.ZERO, 3.0, Color(0.5, 0.5, 0.5), sc, size)
	for b in path.branches.size():
		for p in path.branches[b].points:
			_dot(img, Vector2(p.x, p.z), 1.6, Color(0.45, 0.75, 1.0), sc, size)
	for p in path.points:
		_dot(img, Vector2(p.x, p.z), 1.8, Color(0.95, 0.80, 0.45), sc, size)
	for j in path.jumps:
		var xf := path.jump_xform(j)
		var a := xf.origin
		var b := xf.origin + xf.basis.z * TrackPath.JUMP_LENGTH
		for k in 12:
			_dot(img, Vector2(lerpf(a.x, b.x, float(k) / 11.0), lerpf(a.z, b.z, float(k) / 11.0)), 2.6, Color(1.0, 0.35, 0.2), sc, size)
	var sp := path.points[path.start_index]
	_dot(img, Vector2(sp.x, sp.z), 4.0, Color(0.3, 1.0, 0.4), sc, size)
	var lp := path.points[path.line_index]
	_dot(img, Vector2(lp.x, lp.z), 4.0, Color(1.0, 1.0, 1.0), sc, size)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	var out := "%s/track_plan_%s.png" % [OUT_DIR, tag]
	img.save_png(out)
	print("  图: %s" % out)


func _dot(img: Image, w: Vector2, r: float, c: Color, sc: float, size: int) -> void:
	var cx := int(w.x * sc + float(size) * 0.5)
	var cy := int(w.y * sc + float(size) * 0.5)
	var ri := int(ceil(r))
	for dy in range(-ri, ri + 1):
		for dx in range(-ri, ri + 1):
			if dx * dx + dy * dy > r * r:
				continue
			var x := cx + dx
			var y := cy + dy
			if x >= 0 and y >= 0 and x < size and y < size:
				img.set_pixel(x, y, c)
