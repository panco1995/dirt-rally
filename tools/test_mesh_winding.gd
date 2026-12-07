extends SceneTree
## 网格绕序门禁：MeshBuilder 生成的网格，绕序必须符合 Godot 的正面剔除约定。
##
## 缺陷背景：
##   Godot 的正面是**顺时针** —— 从正面看，绕序是顺时针的三角形才算正面；
##   等价说法：三角形的几何法线 (b-a)x(c-a) 指向**背面**（背对相机）时才是正面。
##   `MeshBuilder._tri()` 原来把绕序写成「几何法线朝外」，跟这条正好相反。
##   后果不是「看起来有点怪」，而是**背面剔除把近侧半面整片剔掉**：
##   从外面看只剩里面的那半面 —— 岩石 / 栅栏是暗的，跳板的坡面整片消失，
##   看着像「跳台是透明的」，可车还是能开上去（碰撞体是另外算的凸包，跟网格无关）。
##
## 怎么量（不靠眼睛）：
##   对闭合网格求**有向体积** V = Σ dot(v0, cross(v1, v2)) / 6。
##   绕序朝外（几何法线朝外）时 V 为正，朝里时 V 为负 —— 必须为负。
##   不用逐面比法线：形变球（岩石）表面局部可能凹陷，逐面的朝向不总是可靠；
##   有向体积是全局量，形变怎么抖都不影响符号。
##
## 另外守一条：逐顶点法线必须朝**外**（光照读法线，跟绕序无关）。
##   两条合起来才是完整的约定：**绕序朝里，法线朝外**。
##
## 跑法: godot --headless --path . -s res://tools/test_mesh_winding.gd

var _bad := 0


func _initialize() -> void:
	print("=== 网格绕序门禁 ===")
	print("  判据: 绕序朝里（Godot 正面是顺时针）→ 有向体积 < 0；逐顶点法线朝外")
	var mat := StandardMaterial3D.new()
	var lib := MaterialLib.new(20260901)
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345

	# --- 基本体 ---
	var b_box := MeshBuilder.new()
	b_box.add_box(Vector3.ZERO, Vector3(2.0, 1.0, 3.0), mat)
	_check("box", b_box.build())

	var b_bevel := MeshBuilder.new()
	b_bevel.add_box(Vector3.ZERO, Vector3(2.0, 1.0, 3.0), mat, Basis.IDENTITY, 0.5, 0.08)
	_check("box_bevel", b_bevel.build())

	var b_cyl := MeshBuilder.new()
	b_cyl.add_cylinder(Vector3(0, 0, 0), Vector3(0, 2, 0), 0.5, mat, 12, true)
	_check("cylinder", b_cyl.build())

	var b_cone := MeshBuilder.new()
	b_cone.add_cylinder(Vector3(0, 0, 0), Vector3(0, 2, 0), 0.5, mat, 12, true, 0.0)
	_check("cone", b_cone.build())

	var b_sphere := MeshBuilder.new()
	b_sphere.add_sphere(Vector3.ZERO, 1.0, mat, 6, 9, rng, 0.42)
	_check("sphere_jitter", b_sphere.build())

	var b_wedge := MeshBuilder.new()
	# 尺寸取 TrackPath 的常量：跳台改尺寸时这里跟着变，不用记得同步
	b_wedge.add_wedge(TrackPath.JUMP_WIDTH, TrackPath.JUMP_HEIGHT, TrackPath.JUMP_LENGTH, mat)
	_check("wedge", b_wedge.build())

	# --- 场景里真正用的道具网格 ---
	_check("rock", PropFactory.build_rock_mesh(lib, 7))
	_check("cactus", PropFactory.build_cactus_mesh(lib))
	_check("dead_tree", PropFactory.build_dead_tree_mesh(lib, 11))
	_check("flag", PropFactory.build_flag_mesh(lib))
	_check("oil_drum", PropFactory.build_oil_drum_mesh(lib, 13))
	_check("wreck", PropFactory.build_wreck_mesh(lib, 17))
	_check("jump_ramp", PropFactory.build_jump_ramp_mesh(lib))
	_check("arrow_board", PropFactory.build_arrow_board_mesh(lib))
	_check("fence", PropFactory.build_fence_mesh(lib))
	_check("iron_railing", PropFactory.build_iron_railing_mesh(lib))

	# --- 法线朝外：拿盒子这种凸体量，判据精确 ---
	var b_norm := MeshBuilder.new()
	b_norm.add_box(Vector3.ZERO, Vector3(2.0, 1.0, 3.0), mat)
	_check_normals_outward("box 法线朝外", b_norm.build(), Vector3.ZERO)

	print("=== 汇总 ===")
	if _bad == 0:
		print("  全部通过")
		quit(0)
	else:
		print("  ✗ %d 项不合格" % _bad)
		quit(1)


## 绕序：几何法线朝里 → 有向体积为负
func _check(label: String, mesh: ArrayMesh) -> void:
	var v := _signed_volume(mesh)
	_ok(v < 0.0, "%s：有向体积 %+.4f（绕序朝里为负）" % [label, v])


## 逐顶点法线朝外：对凸体，法线必须背离中心
func _check_normals_outward(label: String, mesh: ArrayMesh, center: Vector3) -> void:
	var worst := -1.0
	var arr := mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var norms: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
	var inds: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
	var i := 0
	while i < inds.size():
		var mid := (verts[inds[i]] + verts[inds[i + 1]] + verts[inds[i + 2]]) * (1.0 / 3.0)
		var n := (norms[inds[i]] + norms[inds[i + 1]] + norms[inds[i + 2]]) * (1.0 / 3.0)
		var d := n.normalized().dot((mid - center).normalized())
		worst = maxf(worst, -d)
		i += 3
	_ok(worst <= 0.001, "%s：法线最大内偏角余量 %.4f（≤ 0 才是朝外）" % [label, worst])


## 闭合网格的有向体积（散度定理）。绕序朝外为正，朝里为负。
static func _signed_volume(mesh: ArrayMesh) -> float:
	var v := 0.0
	for s in mesh.get_surface_count():
		var arr := mesh.surface_get_arrays(s)
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var inds: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
		var i := 0
		while i + 2 < inds.size():
			v += verts[inds[i]].dot(verts[inds[i + 1]].cross(verts[inds[i + 2]]))
			i += 3
	return v / 6.0


func _ok(cond: bool, msg: String) -> void:
	if cond:
		print("  ✓ " + msg)
	else:
		_bad += 1
		print("  ✗ " + msg)
