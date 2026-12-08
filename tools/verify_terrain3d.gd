extends SceneTree
## Terrain3D 接入验证（Godot 4.7）。
##
## 跑法：
##   无头：  godot --headless --path . -s res://tools/verify_terrain3d.gd
##   带渲染：godot --path . -s res://tools/verify_terrain3d.gd
##           （会存一张 shots/terrain3d_verify.png，用来确认 GPU 路径也通）
##
## 修掉的三处「实测失败」（都是验证脚本自己的问题，不是 Terrain3D 的缺陷）：
##   1) 在 _initialize() 里建节点 —— 那时 root 还没进树，Terrain3D 的 data 还没创建，
##      协程抛错中断后没人调 quit()，进程挂死到超时。→ 先 await 两帧再建节点 + 加看门狗。
##   2) region_size 在 add_child() 之前设置会被静默丢弃（读到还是默认 256）。→ 进树后再设。
##   3) 颜色图是 8 bit，读回 0.898 而不是 0.9，用 is_equal_approx 判红是断言写错。→ 按 1.5/255 容差。

const SIZE := 512
const ORIGIN := Vector3(-512.0, 0.0, -512.0)   # region 对齐（region_size = 512，1 m 间距）
const SHOT_PATH := "res://shots/terrain3d_verify.png"
const WATCHDOG_SEC := 120.0

var _fail := 0
var _headless := false


func _check(label: String, ok: bool, detail: String = "") -> void:
	print("  [%s] %s %s" % ["PASS" if ok else "FAIL", label, detail])
	if not ok:
		_fail += 1


## 测试用高度函数（米）：带斜坡 + 起伏 + 小数，用来检验量化误差。
func _h(x: float, z: float) -> float:
	return 5.0 + 0.02 * x + 3.0 * sin(z / 40.0) + 0.137


func _initialize() -> void:
	_headless = DisplayServer.get_name() == "headless"
	# 看门狗：任何一步卡住都别让进程挂死（第一版就是挂死在这里）
	create_timer(WATCHDOG_SEC).timeout.connect(func() -> void:
		print("\n=== 超时退出（看门狗 %.0f s）===" % WATCHDOG_SEC)
		quit(2))
	_run()


func _run() -> void:
	# root 在 _initialize 阶段还没进树，Terrain3D 的 data 要等 _ready 才建
	await process_frame
	await process_frame

	print("=== Terrain3D 接入验证 ===")
	print("  Godot %s  渲染器=%s  无头=%s" % [
		Engine.get_version_info().string,
		RenderingServer.get_current_rendering_method(), _headless])

	# --- 1) 类与枚举 ---
	print("\n--- 1) GDExtension 类 ---")
	for c in ["Terrain3D", "Terrain3DData", "Terrain3DCollision", "Terrain3DMaterial",
			"Terrain3DTextureAsset", "Terrain3DMeshAsset", "Terrain3DInstancer", "Terrain3DRegion"]:
		_check("ClassDB 存在 %s" % c, ClassDB.class_exists(c))
	_check("碰撞枚举 FULL_GAME = 3", Terrain3DCollision.FULL_GAME == 3)

	# --- 2) region_size 的设置顺序（已知陷阱：进树前设会被静默丢弃）---
	print("\n--- 2) region_size 设置顺序 ---")
	var cam := Camera3D.new()
	cam.name = "VerifyCam"
	root.add_child(cam)
	cam.make_current()

	var t := Terrain3D.new()
	t.name = "Terrain3D"
	t.free_editor_textures = false
	t.region_size = Terrain3D.SIZE_512           # 进树前设：预期被丢弃
	root.add_child(t)
	t.set_camera(cam)
	await process_frame
	var before := t.region_size
	print("  进树前设 512 → 读到 %d（预期不是 512：进树前的设置会被静默丢弃）" % before)
	t.region_size = Terrain3D.SIZE_512           # 进树后设：demo 的顺序
	t.vertex_spacing = 1.0
	await process_frame
	_check("进树后设置 region_size 生效", t.region_size == Terrain3D.SIZE_512, "实际 %d" % t.region_size)
	_check("vertex_spacing 生效", is_equal_approx(t.vertex_spacing, 1.0), "实际 %.3f" % t.vertex_spacing)
	_check("data 已创建", t.data != null)

	# --- 3) 高度图导入 + 高度查询 ---
	print("\n--- 3) 高度导入与查询 ---")
	var img := Image.create_empty(SIZE, SIZE, false, Image.FORMAT_RF)
	var ctrl := Image.create_empty(SIZE, SIZE, false, Image.FORMAT_RGBA8)
	var col := Image.create_empty(SIZE, SIZE, false, Image.FORMAT_RGBA8)
	for j in SIZE:
		for i in SIZE:
			var x := ORIGIN.x + float(i)
			var z := ORIGIN.z + float(j)
			img.set_pixel(i, j, Color(_h(x, z), 0.0, 0.0, 1.0))
			ctrl.set_pixel(i, j, Color(0.0, 0.0, 0.0, 0.0))
			col.set_pixel(i, j, Color(0.9, 0.5, 0.2, 1.0))
	var t0 := Time.get_ticks_msec()
	t.data.import_images([img, ctrl, col], ORIGIN, 0.0, 1.0)
	var import_ms := Time.get_ticks_msec() - t0
	_check("导入 %d×%d 高度图" % [SIZE, SIZE], t.data.get_region_count() == 1,
		"%d ms，region 数 %d" % [import_ms, t.data.get_region_count()])

	var worst_get := 0.0
	var worst_surface := 0.0
	for n in 200:
		var x := ORIGIN.x + 8.0 + float((n * 37) % (SIZE - 16))
		var z := ORIGIN.z + 8.0 + float((n * 91) % (SIZE - 16))
		var p := Vector3(x, 0.0, z)
		worst_get = maxf(worst_get, absf(t.data.get_height(p) - _h(x, z)))
		worst_surface = maxf(worst_surface, absf(t.data.get_surface_height(p) - _h(x, z)))
	_check("get_height() 精度 < 1 mm（原始数据）", worst_get < 0.001, "最大误差 %.6f m" % worst_get)
	# get_surface_height() 是三角化之后的**真实表面**（渲染网格 / 碰撞面），
	# 和原始数据有 mm 级差，所以不能按 1 mm 判；这个差值本身就是要记下来的量。
	_check("get_surface_height() 与数据差 < 1 cm", worst_surface < 0.01, "最大差 %.6f m" % worst_surface)

	var outside := Vector3(100.0, 0.0, 100.0)
	_check("图外 has_regionp() = false", not t.data.has_regionp(outside))
	print("  图外 get_height() = %s（nan：越界查询必须先判 has_regionp）" % t.data.get_height(outside))

	# --- 4) 颜色图 / 控制图 ---
	print("\n--- 4) 颜色图与控制图 ---")
	var probe := Vector3(-256.0, 0.0, -256.0)
	var got := t.data.get_color(probe)
	var tol := 1.5 / 255.0   # 颜色图是 8 bit
	_check("颜色图读回（8 bit 容差 %.4f）" % tol,
		absf(got.r - 0.9) <= tol and absf(got.g - 0.5) <= tol and absf(got.b - 0.2) <= tol,
		"读到 %s" % got)
	t.data.set_control_base_id(probe, 3)
	t.data.set_control_blend(probe, 0.5)
	var c_base := t.data.get_control_base_id(probe)
	var c_blend := t.data.get_control_blend(probe)
	print("  控制图读回：base_id=%d overlay_id=%d blend=%.6f" % [
		c_base, t.data.get_control_overlay_id(probe), c_blend])
	# 控制图也是 8 bit 存储，blend 读回不会精确等于 0.5
	_check("控制图 base_id 读回", c_base == 3, "实际 %d" % c_base)
	_check("控制图 blend 读回（8 bit 容差 %.4f）" % tol, absf(c_blend - 0.5) <= tol,
		"实际 %.6f" % c_blend)
	t.data.set_control_hole(probe, true)
	_check("控制图 hole 读写", t.data.get_control_hole(probe))
	t.data.set_control_hole(probe, false)

	# --- 5) 碰撞 + Jolt 射线 ---
	print("\n--- 5) 碰撞（FULL_GAME）与 Jolt 射线 ---")
	t.collision_mode = Terrain3DCollision.FULL_GAME
	for i in 4:
		await physics_frame
	var space := root.get_world_3d().direct_space_state
	var hits := 0
	var worst_ray := 0.0
	var worst_gap_surface := 0.0
	var worst_gap_data := 0.0
	for n in 100:
		var x := ORIGIN.x + 8.0 + float((n * 53) % (SIZE - 16))
		var z := ORIGIN.z + 8.0 + float((n * 29) % (SIZE - 16))
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(
			Vector3(x, 200.0, z), Vector3(x, -200.0, z)))
		if hit.is_empty():
			continue
		hits += 1
		var p := Vector3(x, 0.0, z)
		worst_ray = maxf(worst_ray, absf(hit.position.y - _h(x, z)))
		worst_gap_surface = maxf(worst_gap_surface, absf(hit.position.y - t.data.get_surface_height(p)))
		worst_gap_data = maxf(worst_gap_data, absf(hit.position.y - t.data.get_height(p)))
	_check("射线 100/100 命中", hits == 100, "%d/100" % hits)
	_check("碰撞面 vs 期望高度 < 1 cm", worst_ray < 0.01, "最大误差 %.6f m" % worst_ray)
	# 关键 invariant：射线打到的面 == get_surface_height()（真实表面）
	_check("射线 vs get_surface_height() < 1 mm", worst_gap_surface < 0.001,
		"最大差 %.6f m" % worst_gap_surface)
	print("  参考：射线 vs get_height()（原始数据）最大差 %.6f m —— 放车/摆道具别用它" % worst_gap_data)

	# --- 6) 贴图资产（带 mipmap，否则 Terrain3D 会警告）---
	print("\n--- 6) 贴图资产 ---")
	# 用一张沙色的图，不要用全零图：全零 albedo 会让地形渲染成纯黑，
	# 第 8 步的渲染检查就分不清「没画出来」和「画出来但是黑的」。
	var alb := Image.create_empty(8, 8, false, Image.FORMAT_RGBA8)
	alb.fill(Color(0.80, 0.68, 0.46, 1.0))
	alb.generate_mipmaps()
	var ta := Terrain3DTextureAsset.new()
	ta.name = "Probe"
	ta.albedo_texture = ImageTexture.create_from_image(alb)
	ta.uv_scale = 0.08
	t.assets.set_texture_asset(0, ta)
	_check("assets.set_texture_asset()", t.assets.get_texture_asset(0) != null)

	# --- 7) 自定义着色器接口（阶段 3 路面方案要用）---
	print("\n--- 7) 自定义地形着色器接口 ---")
	t.material.shader_override_enabled = true
	t.material.shader_override = load("res://addons/terrain_3d/extras/shaders/minimum.gdshader")
	_check("material.shader_override 可设", t.material.shader_override != null)
	t.material.shader_override_enabled = false

	# --- 8) GPU 路径（只有带渲染时才能验；无头是 dummy 渲染器）---
	print("\n--- 8) 渲染路径 ---")
	if _headless:
		print("  跳过：无头模式是 dummy 渲染器，网格生成 / 着色器编译都验不到。")
		print("  要验 GPU 路径请跑：godot --path . -s res://tools/verify_terrain3d.gd")
	else:
		# 环境光：没有 WorldEnvironment 的话场景是黑的，截图分不清「没画」和「画了但黑」
		var we := WorldEnvironment.new()
		var env := Environment.new()
		env.background_mode = Environment.BG_SKY
		var psky := Sky.new()
		psky.sky_material = ProceduralSkyMaterial.new()
		env.sky = psky
		env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
		we.environment = env
		root.add_child(we)

		# region 之外：数据层没有高度（get_height() = nan），但材质默认会画一层
		# world background 平面一直铺到地平线。要「世界边界外什么都没有」必须显式关掉。
		print("  world_background 默认 = %d（NONE=%d FLAT=%d NOISE=%d）" % [
			t.material.world_background, Terrain3DMaterial.NONE,
			Terrain3DMaterial.FLAT, Terrain3DMaterial.NOISE])
		t.material.world_background = Terrain3DMaterial.NONE

		var sun := DirectionalLight3D.new()
		sun.rotation_degrees = Vector3(-46.0, -128.0, 0.0)
		sun.shadow_enabled = true
		root.add_child(sun)
		cam.position = Vector3(-256.0, 90.0, -90.0)
		cam.look_at(Vector3(-256.0, 0.0, -256.0))
		# 地形网格要几帧才建出来（clipmap 跟着相机走）
		for i in 30:
			await process_frame
		var shot := root.get_texture().get_image()
		var err := shot.save_png(SHOT_PATH)
		var draws := RenderingServer.get_rendering_info(
			RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
		# 只数 draw call 是不够的：地形没画出来时别的节点也能凑出几十个。
		# 直接量画面：非黑像素占比 + 中心像素。
		var non_black := 0
		var total := 0
		for y in range(0, shot.get_height(), 4):
			for x in range(0, shot.get_width(), 4):
				var c := shot.get_pixel(x, y)
				total += 1
				if maxf(c.r, maxf(c.g, c.b)) > 0.08:
					non_black += 1
		var ratio := float(non_black) / float(maxi(total, 1))
		var center := shot.get_pixel(shot.get_width() / 2, shot.get_height() / 2)
		_check("截图已保存", err == OK, "%s（%dx%d）" % [SHOT_PATH, shot.get_width(), shot.get_height()])
		_check("本帧有 draw call", draws > 0, "%d 个" % draws)
		_check("画面非黑像素占比 > 30%", ratio > 0.30, "实际 %.1f%%" % (ratio * 100.0))
		print("  画面中心像素 = %s" % center)
		print("  打开 %s 确认地形真的画出来了（无头跑不出这个结论）" % SHOT_PATH)

	print("\n=== 结果：%s（失败 %d 项）===" % ["全部通过" if _fail == 0 else "有失败", _fail])
	quit(1 if _fail > 0 else 0)
