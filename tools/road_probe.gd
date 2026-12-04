extends Node3D
## 路面材质探针：在固定的赛道位置上渲染并测量路面外观。
##
## 为什么不用 SceneTree 脚本（extends SceneTree）取帧：那种模式下
## get_viewport().get_texture().get_image() 拿到的帧不会真正刷新，
## 实测各变体的帧校验和完全相同（见 git 历史里的 diag_road_ab）。
## 本探针是一个正常场景节点，走完整渲染管线，取帧可靠。
##
## 用法：
##   godot --path . res://tools/road_probe.tscn [--out 前缀] [--no-sun] [--no-fog] [--no-shadow] [--mipmap]
##
## 输出：
##   每个位置的路面颜色、细节颗粒度、纹理主方向相对路面方向的夹角
##   纹理方向角随赛道位置的变化，就是「材质随位置变化」的量化指标

const Cases := preload("res://tools/gate_cases.gd")
const SEED := 20260901
const TRACK_INDICES: Array[int] = [30, 100, 170, 240, 310, 380]
const PATCH := 22          ## 采样块边长（像素）
const LOOKAHEAD := 15     ## 采样点在前方的采样点数（约 20 m）

var path: TrackPath
var mi: MeshInstance3D
var cam: Camera3D
var sun: DirectionalLight3D
var env: Environment
var lib: MaterialLib
var out_prefix := "res://shots/probe"
var track_indices: Array[int] = []


func _ready() -> void:
	_parse_args()
	_build()
	call_deferred("_run")


func _parse_args() -> void:
	var args := OS.get_cmdline_args()
	for i in args.size():
		var a := args[i]
		if a == "--out" and i + 1 < args.size():
			out_prefix = args[i + 1]
		elif a == "--idx" and i + 1 < args.size():
			track_indices.clear()
			for part in args[i + 1].split(",", false):
				track_indices.append(int(part))
		elif a == "--no-sun":
			set_meta("no_sun", true)
		elif a == "--no-fog":
			set_meta("no_fog", true)
		elif a == "--no-shadow":
			set_meta("no_shadow", true)
	if track_indices.is_empty():
		track_indices = TRACK_INDICES.duplicate()


func _build() -> void:
	lib = MaterialLib.new(SEED)
	var built := Cases.build_world(Cases.menu_case("desert"), lib)
	path = built["path"]
	var world: Dictionary = built["world"]

	var body := StaticBody3D.new()
	var col := CollisionShape3D.new()
	col.shape = world["shape"]
	body.add_child(col)
	mi = MeshInstance3D.new()
	mi.mesh = world["mesh"]
	body.add_child(mi)
	add_child(body)

	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.22, 0.40, 0.72)
	sky_mat.sky_horizon_color = Color(0.88, 0.78, 0.60)
	sky_mat.sky_curve = 0.15
	sky_mat.ground_horizon_color = Color(0.84, 0.72, 0.54)
	sky_mat.ground_bottom_color = Color(0.38, 0.31, 0.24)
	var sky := Sky.new()
	sky.sky_material = sky_mat
	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 1.1
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.fog_enabled = not has_meta("no_fog")
	env.fog_light_color = Color(0.87, 0.79, 0.64)
	env.fog_density = 0.0022
	env.fog_sun_scatter = 0.4
	env.fog_sky_affect = 0.0
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	sun = DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-46, -128, 0)
	sun.light_color = Color(1.0, 0.95, 0.86)
	sun.light_energy = 0.0 if has_meta("no_sun") else 1.15
	sun.shadow_enabled = not has_meta("no_shadow")
	sun.directional_shadow_max_distance = 150.0
	add_child(sun)

	cam = Camera3D.new()
	cam.fov = 66.0
	cam.near = 0.15
	cam.far = 900.0
	add_child(cam)


func _run() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://shots"))
	print("[probe] === 路面外观沿赛道测量 ===")
	print("[probe] 位置    均色 RGB              亮度     颗粒度   纹理方向偏差(度)")
	var lums: Array = []
	var grans: Array = []
	var skews: Array = []
	for idx in track_indices:
		_place_chase(idx)
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		var img := get_viewport().get_texture().get_image()
		var s := _sample_road(img, idx)
		if s.is_empty():
			print("[probe] idx %3d  无有效采样" % idx)
			continue
		lums.append(s["lum"])
		grans.append(s["gran"])
		skews.append(s["skew"])
		img.save_png(ProjectSettings.globalize_path("%s_%03d.png" % [out_prefix, idx]))
		print("[probe] %3d    (%.3f,%.3f,%.3f)  %.4f   %.4f   %+7.2f" % [
			idx, s["r"], s["g"], s["b"], s["lum"], s["gran"], s["skew"]])
	_stat("亮度    ", lums)
	_stat("颗粒度  ", grans)
	_stat("方向偏差", skews)
	print("[probe] 完成")
	get_tree().quit()


## 把相机放到赛道 idx 处，朝向前方
func _place_chase(idx: int) -> void:
	var tp := path.points[idx]
	var ahead := path.points[(idx + 14) % path.sample_count]
	var fwd := ahead - tp
	fwd.y = 0.0
	fwd = fwd.normalized()
	cam.global_position = tp - fwd * 9.6 + Vector3.UP * 4.3
	cam.look_at(ahead + Vector3.UP * 1.15, Vector3.UP)


## 在前方固定距离的赛道点采样路面
func _sample_road(img: Image, car_idx: int) -> Dictionary:
	var n := path.sample_count
	var idx := (car_idx + LOOKAHEAD) % n
	var p := path.points[idx]
	var wp := Vector3(p.x, p.y, p.z)
	if cam.is_position_behind(wp):
		return {}
	var px := cam.unproject_position(wp)
	var cx := int(px.x)
	var cy := int(px.y)
	if cx - PATCH < 0 or cy - PATCH < 0 \
			or cx + PATCH >= img.get_width() or cy + PATCH >= img.get_height():
		return {}

	# 均色 + 颗粒度（高通能量）
	var r := 0.0
	var g := 0.0
	var b := 0.0
	var vals: Array = []
	for y in range(cy - PATCH, cy + PATCH):
		for x in range(cx - PATCH, cx + PATCH):
			var c := img.get_pixel(x, y)
			r += c.r
			g += c.g
			b += c.b
			vals.append(c.get_luminance())
	var cnt := vals.size()
	var mean := 0.0
	for v in vals:
		mean += v
	mean /= float(cnt)
	var sd := 0.0
	for v in vals:
		sd += pow(v - mean, 2.0)
	sd = sqrt(sd / float(cnt))

	# 纹理主方向（结构张量）
	var jxx := 0.0
	var jyy := 0.0
	var jxy := 0.0
	for y in range(cy - PATCH + 1, cy + PATCH - 1):
		for x in range(cx - PATCH + 1, cx + PATCH - 1):
			var gx := (img.get_pixel(x + 1, y).get_luminance()
					- img.get_pixel(x - 1, y).get_luminance()) * 0.5
			var gy := (img.get_pixel(x, y + 1).get_luminance()
					- img.get_pixel(x, y - 1).get_luminance()) * 0.5
			jxx += gx * gx
			jyy += gy * gy
			jxy += gx * gy
	# 主梯度方向（屏幕坐标，y 向下）
	var tex_angle := 0.5 * atan2(2.0 * jxy, jxx - jyy)

	# 路面方向在屏幕上的方向
	var p2 := path.points[(idx + 4) % n]
	var wp2 := Vector3(p2.x, p2.y, p2.z)
	var s1 := cam.unproject_position(wp)
	var s2 := cam.unproject_position(wp2)
	var road_angle := atan2(s2.y - s1.y, s2.x - s1.x)
	var skew := rad_to_deg(tex_angle - road_angle)
	skew = fposmod(skew + 180.0, 360.0) - 180.0

	return {
		"r": r / cnt, "g": g / cnt, "b": b / cnt,
		"lum": (r + g + b) / (3.0 * cnt),
		"gran": sd,
		"skew": skew,
	}


func _stat(label: String, vals: Array) -> void:
	if vals.is_empty():
		return
	var mn := 1e9
	var mx := -1e9
	var sum := 0.0
	for v in vals:
		mn = minf(mn, v)
		mx = maxf(mx, v)
		sum += v
	var mean := sum / float(vals.size())
	var sd := 0.0
	for v in vals:
		sd += pow(v - mean, 2.0)
	sd = sqrt(sd / float(vals.size()))
	print("[probe]   %s 均值 %8.4f  极差 %8.4f  标准差 %8.4f" % [label, mean, mx - mn, sd])
