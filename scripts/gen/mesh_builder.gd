class_name MeshBuilder
extends RefCounted
## 程序化网格拼装器：把盒体/圆柱/球体等基本体累积成带材质分组的 ArrayMesh。

class Surface:
	var mat: Material
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var inds := PackedInt32Array()

var _surfaces: Array[Surface] = []


func _surf_for(mat: Material) -> Surface:
	for s in _surfaces:
		if s.mat == mat:
			return s
	var s := Surface.new()
	s.mat = mat
	_surfaces.append(s)
	return s


func _vert(s: Surface, p: Vector3, n: Vector3, uv: Vector2) -> void:
	s.verts.append(p)
	s.norms.append(n)
	s.uvs.append(uv)


## 一个三角形。
##
## norms 是可选的**逐顶点法线**（3 个 Vector3）：
##   给了 → 平滑着色（圆柱侧面、球面），同一个法线会平滑地过渡到相邻面
##   不给 → 平面着色（盒子的每个面各自一个法线）
##
## ⚠️ 以前这个函数**只**用面法线，哪怕调用方算好了平滑法线也会被丢掉：
## `add_cylinder` 明明算出了相邻两段的平均法线，`add_sphere` 算出了质心方向，
## 结果全被面法线覆盖 —— 于是**所有道具都是平直着色**：
## 10 段的圆柱看起来是十边形，球体看起来是折面纸片。
## 「低模像 PS1」的观感多半出在这里，不是面数的问题。
##
## outward 是这个面**朝外**的方向：平面着色时它就是逐顶点法线，
## 同时它还用来纠正绕序（见下面那段关于 Godot 正面剔除的说明）。
##
## ⚠️ 绕序：Godot 的正面是**顺时针**。
## 从正面看过去，绕序是顺时针的三角形才算正面；等价说法是
## 三角形的几何法线 (b-a)x(c-a) 指向**背面**（背对相机）时才是正面。
## 地形网格就是按这一条建的（见 world_gen.gd 里「绕序必须是……」那段注释）。
##
## 所以这里让几何法线朝**里**（跟 outward 反向），逐顶点法线仍然朝外 ——
## 光照读的是法线，跟绕序无关。
##
## 绕序写反的后果不是「看起来有点怪」，而是**背面剔除把整个面剔掉**：
## 从外面看，物体只剩里面的那半面。跳板的坡面就是这样整片消失的 ——
## 从矮处方向看过去，坡面被剔掉，只剩远端立面和两侧三角，
## 看着像「跳台是透明的」，可车还是能开上去（碰撞体是另外算的凸包）。
##
## 翻绕序的时候 uv 必须跟着换位：顶点换了位置，贴图坐标不跟着换，
## 三角形上的贴图就被拧成镜像（法线贴图也跟着错位）。
func _tri(s: Surface, a: Vector3, b: Vector3, c: Vector3, outward: Vector3, uvs: Array, norms: Array = []) -> void:
	var n := (b - a).cross(c - a)
	if outward != Vector3.ZERO and n.dot(outward) > 0.0:
		# 绕序要反过来（Godot 正面是顺时针）—— 顶点、贴图坐标、逐顶点法线一起换
		var tmp := b
		b = c
		c = tmp
		var tu: Vector2 = uvs[1]
		uvs = [uvs[0], uvs[2], tu]
		if norms.size() == 3:
			norms = [norms[0], norms[2], norms[1]]
		n = -n
	if n.length_squared() < 1e-12:
		return
	n = n.normalized()
	var na := n
	var nb := n
	var nc := n
	if norms.size() == 3:
		na = norms[0]
		nb = norms[1]
		nc = norms[2]
	elif outward != Vector3.ZERO:
		# 平面着色：法线取朝外的那一个（几何法线现在朝里，不能直接用）
		na = outward.normalized()
		nb = na
		nc = na
	var i := s.verts.size()
	_vert(s, a, na, uvs[0])
	_vert(s, b, nb, uvs[1])
	_vert(s, c, nc, uvs[2])
	s.inds.append(i)
	s.inds.append(i + 1)
	s.inds.append(i + 2)


## 长方体
##
## uv_scale 是「每米几个贴图周期」。UV 按**实际尺寸**算，不是每个面都 0~1：
##   每个面都 0~1 的话，一张 2.3 m 长的木栅栏横杆和一块 3.3 m 的废车壳
##   拿到的是同样的像素密度 —— 短边上的贴图被拉成几百倍的噪点，
##   长边上的贴图又稀得看不清木纹。贴图密度必须跟世界尺寸挂钩。
##
##   0.5 = 一张贴图铺 2 m。木纹的年轮是沿着面内的 u 方向走的，
##   横杆的长边正好是 u → 木纹顺着杆子长，跟真木头一样。
func add_box(center: Vector3, size: Vector3, mat: Material, basis: Basis = Basis.IDENTITY, uv_scale: float = 0.5, bevel: float = 0.0) -> void:
	var s := _surf_for(mat)
	var h := size * 0.5
	if bevel > 0.0001:
		_add_beveled_box(s, center, size, mat, basis, uv_scale, bevel)
		return
	# 每项: 法线, 切向u, 切向v, 法线半长, u半长, v半长
	var faces := [
		[Vector3(0, 0, 1), Vector3(1, 0, 0), Vector3(0, 1, 0), h.z, h.x, h.y],
		[Vector3(0, 0, -1), Vector3(-1, 0, 0), Vector3(0, 1, 0), h.z, h.x, h.y],
		[Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0), h.x, h.z, h.y],
		[Vector3(-1, 0, 0), Vector3(0, 0, 1), Vector3(0, 1, 0), h.x, h.z, h.y],
		[Vector3(0, 1, 0), Vector3(1, 0, 0), Vector3(0, 0, -1), h.y, h.x, h.z],
		[Vector3(0, -1, 0), Vector3(1, 0, 0), Vector3(0, 0, 1), h.y, h.x, h.z],
	]
	for f in faces:
		var n: Vector3 = f[0]
		var u: Vector3 = f[1]
		var v: Vector3 = f[2]
		var hn: float = f[3]
		var hu: float = f[4]
		var hv: float = f[5]
		var su := 2.0 * hu * uv_scale
		var sv := 2.0 * hv * uv_scale
		var uvc := [Vector2(0, 0), Vector2(su, 0), Vector2(su, sv), Vector2(0, sv)]
		var corners: Array[Vector3] = [
			center + basis * (n * hn - u * hu - v * hv),
			center + basis * (n * hn + u * hu - v * hv),
			center + basis * (n * hn + u * hu + v * hv),
			center + basis * (n * hn - u * hu + v * hv),
		]
		_tri(s, corners[0], corners[1], corners[2], n, [uvc[0], uvc[1], uvc[2]])
		_tri(s, corners[0], corners[2], corners[3], n, [uvc[0], uvc[2], uvc[3]])


## 带倒角的盒体。
##
## 倒角把 90° 的硬棱切成一条窄的斜面。为什么要花这个代价：
##   硬棱在低模上是「高光断裂」的元凶 —— 一个锐利的亮线把面切成两半，
##   棱两边一亮一暗，整块东西看着像折纸而不是实体。
##   加了法线贴图之后更明显：贴图给了细节，但棱还是断的。
##
## 几何：6 个缩进的面 + 12 条棱的四边形 + 8 个角的三角形，
## 三角面数 12 → 44。棱和角的法线是相邻面的法线之和（归一化）。
##
## 只给**看得见的**大盒体开（废车壳、提示牌、铁栅栏）——
## 栅栏横杆只有 5 cm 厚，倒角在那儿根本看不出来，纯属白加面数。
func _add_beveled_box(s: Surface, center: Vector3, size: Vector3, _mat: Material, basis: Basis, uv_scale: float, bevel: float) -> void:
	var h := size * 0.5
	# 倒角不能吃掉半个盒子，否则核心盒会翻面
	var c := minf(bevel, minf(h.x, minf(h.y, h.z)) * 0.49)
	var cx := maxf(h.x - c, 0.001)
	var cy := maxf(h.y - c, 0.001)
	var cz := maxf(h.z - c, 0.001)

	# --- 6 个面：每个面在两个方向上缩进 c ---
	# 每项: 法线, 切向u, 切向v, 法线半长, u半长, v半长
	var faces := [
		[Vector3(0, 0, 1), Vector3(1, 0, 0), Vector3(0, 1, 0), h.z, cx, cy],
		[Vector3(0, 0, -1), Vector3(-1, 0, 0), Vector3(0, 1, 0), h.z, cx, cy],
		[Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0), h.x, cz, cy],
		[Vector3(-1, 0, 0), Vector3(0, 0, 1), Vector3(0, 1, 0), h.x, cz, cy],
		[Vector3(0, 1, 0), Vector3(1, 0, 0), Vector3(0, 0, -1), h.y, cx, cz],
		[Vector3(0, -1, 0), Vector3(1, 0, 0), Vector3(0, 0, 1), h.y, cx, cz],
	]
	for f in faces:
		var n: Vector3 = f[0]
		var u: Vector3 = f[1]
		var v: Vector3 = f[2]
		var hn: float = f[3]
		var hu: float = f[4]
		var hv: float = f[5]
		var su := 2.0 * hu * uv_scale
		var sv := 2.0 * hv * uv_scale
		var uvc := [Vector2(0, 0), Vector2(su, 0), Vector2(su, sv), Vector2(0, sv)]
		var corners: Array[Vector3] = [
			center + basis * (n * hn - u * hu - v * hv),
			center + basis * (n * hn + u * hu - v * hv),
			center + basis * (n * hn + u * hu + v * hv),
			center + basis * (n * hn - u * hu + v * hv),
		]
		_tri(s, corners[0], corners[1], corners[2], n, [uvc[0], uvc[1], uvc[2]])
		_tri(s, corners[0], corners[2], corners[3], n, [uvc[0], uvc[2], uvc[3]])

	# --- 12 条棱 ---
	# 每条棱由两个轴的符号定，第三个轴是棱的方向。
	# 棱的四边形：一侧贴 X/Y 面，另一侧贴 Y/Z 面，法线是两个面法线之和。
	var half := h
	var cv := Vector3(cx, cy, cz)
	var ch := Vector3(half.x, half.y, half.z)
	for ax in 3:
		for s1 in [-1.0, 1.0]:
			for s2 in [-1.0, 1.0]:
				# ax = 棱的延伸方向，s1 / s2 = 另外两个轴的符号
				var others: Array = []
				for k in 3:
					if k != ax:
						others.append(k)
				# 棱的法线 = 两个相邻面法线之和（归一化）
				var nrm := Vector3.ZERO
				nrm[others[0]] = s1
				nrm[others[1]] = s2
				nrm = nrm.normalized()
				var q := _bevel_edge_quads(ch, cv, others, s1, s2, ax)
				var e1: Vector3 = q[0]
				var e2: Vector3 = q[1]
				var e3: Vector3 = q[2]
				var e4: Vector3 = q[3]
				var lu := 2.0 * cv[ax] * uv_scale
				var lv := c * uv_scale
				var euv := [Vector2(0, 0), Vector2(lu, 0), Vector2(lu, lv), Vector2(0, lv)]
				var w0 := center + basis * e1
				var w1 := center + basis * e2
				var w2 := center + basis * e3
				var w3 := center + basis * e4
				_tri(s, w0, w1, w2, nrm, [euv[0], euv[1], euv[2]])
				_tri(s, w0, w2, w3, nrm, [euv[0], euv[2], euv[3]])

	# --- 8 个角 ---
	for sx in [-1.0, 1.0]:
		for sy in [-1.0, 1.0]:
			for sz in [-1.0, 1.0]:
				var p1 := Vector3(sx * half.x, sy * cy, sz * cz)
				var p2 := Vector3(sx * cx, sy * half.y, sz * cz)
				var p3 := Vector3(sx * cx, sy * cy, sz * half.z)
				var nrm := Vector3(sx, sy, sz).normalized()
				var cuv := [Vector2(0, 0), Vector2(c * uv_scale, 0), Vector2(c * uv_scale, c * uv_scale)]
				_tri(s, center + basis * p1, center + basis * p2, center + basis * p3, nrm, cuv)


## 一条棱的四边形（4 个点，按绕序）：
## 前两个点贴在 s1 那根轴的外面上，后两个贴在 s2 那根轴的外面上。
func _bevel_edge_quads(ch: Vector3, cv: Vector3, others: Array, s1: float, s2: float, ax: int) -> Array:
	var ia: int = others[0]
	var ib: int = others[1]
	var p: Array[Vector3] = []
	# 沿 ax 的两个端点
	for t in [-1.0, 1.0]:
		var q1 := Vector3.ZERO
		var q2 := Vector3.ZERO
		q1[ia] = s1 * ch[ia]
		q1[ib] = s2 * cv[ib]
		q2[ia] = s1 * cv[ia]
		q2[ib] = s2 * ch[ib]
		q1[ax] = t * cv[ax]
		q2[ax] = t * cv[ax]
		p.append(q1)
		p.append(q2)
	# p = [q1(-t), q2(-t), q1(+t), q2(+t)] → 绕序是 (-,-), (-,+), (+,-), (+,+)
	# 重新排成能组成两个三角形的绕序
	return [p[0], p[1], p[3], p[2]]


## 圆柱（radius_top = -1 表示与 radius 相同，0 表示锥体尖端）
func add_cylinder(a: Vector3, b: Vector3, radius: float, mat: Material, segments: int = 12, cap: bool = true, radius_top: float = -1.0) -> void:
	var s := _surf_for(mat)
	var dir := b - a
	var length := dir.length()
	if length < 0.0001:
		return
	var axis := dir / length
	var rt := radius if radius_top < 0.0 else radius_top
	var up := Vector3.UP
	if absf(axis.dot(up)) > 0.98:
		up = Vector3.RIGHT
	var right := up.cross(axis).normalized()
	var up2 := axis.cross(right).normalized()
	var ring_a: Array[Vector3] = []
	var ring_b: Array[Vector3] = []
	for i in segments:
		var ang := TAU * float(i) / float(segments)
		var radial := right * cos(ang) + up2 * sin(ang)
		ring_a.append(a + radial * radius)
		ring_b.append(b + radial * rt)
	# 侧面法线：圆台的要按坡度倾斜，不能直接用径向。
	# 母线方向的法线 ∝ radial * 高 + axis * (下半径 - 上半径) ——
	# 圆柱（上下同径）退化成纯径向，锥体则明显朝上倾。
	var side_n: Array[Vector3] = []
	for i in segments:
		var ang := TAU * float(i) / float(segments)
		var radial := right * cos(ang) + up2 * sin(ang)
		side_n.append((radial * length + axis * (radius - rt)).normalized())
	for i in segments:
		var j := (i + 1) % segments
		var u0 := float(i) / float(segments)
		var u1 := float(j) / float(segments)
		# 逐顶点法线 → 侧面平滑过渡，10 段的圆柱不再是十边形
		_tri(s, ring_a[i], ring_b[i], ring_b[j], (side_n[i] + side_n[j]).normalized(),
			[Vector2(u0, 0), Vector2(u0, 1), Vector2(u1, 1)], [side_n[i], side_n[i], side_n[j]])
		_tri(s, ring_a[i], ring_b[j], ring_a[j], (side_n[i] + side_n[j]).normalized(),
			[Vector2(u0, 0), Vector2(u1, 1), Vector2(u1, 0)], [side_n[i], side_n[j], side_n[j]])
	if cap:
		_vert(s, a, -axis, Vector2(0.5, 0.5))
		for i in segments:
			var j := (i + 1) % segments
			_tri(s, a, ring_a[j], ring_a[i], -axis, [Vector2(0.5, 0.5), Vector2(0.5, 0.5), Vector2(0.5, 0.5)])
		_vert(s, b, axis, Vector2(0.5, 0.5))
		for i in segments:
			var j := (i + 1) % segments
			_tri(s, b, ring_b[i], ring_b[j], axis, [Vector2(0.5, 0.5), Vector2(0.5, 0.5), Vector2(0.5, 0.5)])


## 低多边形球体（岩石），用连续位移场做随机形变
## 注意：不能用逐顶点随机半径，那会让相邻三角形互相撕开产生细长尖刺
func add_sphere(center: Vector3, radius: float, mat: Material, rings: int = 7, segments: int = 10, rng: RandomNumberGenerator = null, jitter: float = 0.0) -> void:
	var s := _surf_for(mat)
	var seed_off := 0.0
	if rng != null:
		seed_off = rng.randf_range(0.0, 100.0)
	var grid: Array = []
	for r in rings + 1:
		var row: Array = []
		var phi := PI * float(r) / float(rings)
		for g in segments + 1:
			var theta := TAU * float(g) / float(segments)
			var n := Vector3(cos(theta) * sin(phi), cos(phi), sin(theta) * sin(phi))
			var rad := radius
			if jitter > 0.0:
				# 连续函数：相邻顶点位移相近，形状是一整块起伏的石头
				var d := sin(n.x * 3.3 + seed_off) * cos(n.y * 2.9 + seed_off * 1.7) * cos(n.z * 3.7 + seed_off * 0.6)
				rad = radius * (1.0 + d * jitter)
			row.append(center + n * rad)
		grid.append(row)
	# 逐顶点法线：用网格相邻点的差分算。
	#
	# 比「每个面一个法线」光滑（球面不再是折面纸片），
	# 又比「纯径向」准确 —— 石头表面的起伏能正确地影响明暗，
	# 纯径向会把那些起伏抹平，石头看起来像颗肥皂。
	#
	# 经线方向（g）可以环绕：第 segments 列和第 0 列是同一个位置。
	# 纬线方向（r）到极点就断了，那里退回径向（极点只有一个方向）。
	var gnorm: Array = []
	for r in rings + 1:
		var row: Array = []
		for g in segments + 1:
			var p: Vector3 = grid[r][g]
			var radial := (p - center).normalized()
			var nrm := radial
			if r > 0 and r < rings:
				var gm := posmod(g - 1, segments)
				var gp := posmod(g + 1, segments)
				var du: Vector3 = grid[r][gp] - grid[r][gm]
				var dv: Vector3 = grid[r + 1][g] - grid[r - 1][g]
				var cr := du.cross(dv)
				if cr.length_squared() > 1e-12:
					cr = cr.normalized()
					if cr.dot(radial) < 0.0:
						cr = -cr
					nrm = cr
			row.append(nrm)
		gnorm.append(row)

	for r in rings:
		for g in segments:
			var p0: Vector3 = grid[r][g]
			var p1: Vector3 = grid[r][g + 1]
			var p2: Vector3 = grid[r + 1][g + 1]
			var p3: Vector3 = grid[r + 1][g]
			var c := (p0 + p1 + p2 + p3) * 0.25
			var out := (c - center).normalized()
			var n0: Vector3 = gnorm[r][g]
			var n1: Vector3 = gnorm[r][g + 1]
			var n2: Vector3 = gnorm[r + 1][g + 1]
			var n3: Vector3 = gnorm[r + 1][g]
			_tri(s, p0, p1, p2, out, [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1)], [n0, n1, n2])
			_tri(s, p0, p2, p3, out, [Vector2(0, 0), Vector2(1, 1), Vector2(0, 1)], [n0, n2, n3])


## 楔形坡道（跳板）：入口边在 z=0 / y=0，沿 +Z 升到 height，出口端是立面。
## 局部 X 是横跨赛道的方向，宽度关于 x=0 对称。
func add_wedge(width: float, height: float, length: float, mat: Material) -> void:
	var s := _surf_for(mat)
	var hw := width * 0.5
	var p00 := Vector3(-hw, 0.0, 0.0)
	var p10 := Vector3(hw, 0.0, 0.0)
	var p11 := Vector3(hw, 0.0, length)
	var p01 := Vector3(-hw, 0.0, length)
	var t11 := Vector3(hw, height, length)
	var t01 := Vector3(-hw, height, length)
	var uv := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
	# 坡面（车开上去的那一面）
	_tri(s, p00, p10, t11, Vector3.UP, [uv[0], uv[1], uv[2]])
	_tri(s, p00, t11, t01, Vector3.UP, [uv[0], uv[2], uv[3]])
	# 出口端立面
	_tri(s, p01, p11, t11, Vector3(0, 0, 1), [uv[0], uv[1], uv[2]])
	_tri(s, p01, t11, t01, Vector3(0, 0, 1), [uv[0], uv[2], uv[3]])
	# 底面（埋在路面里，一般看不见，但留着免得从侧面穿帮）
	_tri(s, p00, p10, p11, Vector3.DOWN, [uv[0], uv[1], uv[2]])
	_tri(s, p00, p11, p01, Vector3.DOWN, [uv[0], uv[2], uv[3]])
	# 两侧三角
	_tri(s, p00, p01, t01, Vector3.LEFT, [uv[0], uv[1], uv[2]])
	_tri(s, p10, p11, t11, Vector3.RIGHT, [uv[0], uv[1], uv[2]])


## 收尾：生成 ArrayMesh
##
## 每个 surface 都会**生成切线**（tangent）。
##
## 为什么必须要有切线：法线贴图里的法线是在「切线空间」里写的
## （沿着表面的一条切线 + 一条副切线），
## GPU 要靠切线才能把它转到世界空间。
## 网格没有切线时 Godot 会退化成**逐像素用屏幕空间导数现算切线** ——
## 既贵（每个像素都要做一遍差分）又容易在远处出错。
##
## ArrayMesh 自己没有 generate_tangents()，但 SurfaceTool 有，
## 所以这里把每个 surface 过一遍 SurfaceTool 生成切线再拼回去。
##
## 交给 SurfaceTool 按 UV 和法线算，而不是自己手写切线：
## 盒面是面的 u 向、圆柱是圆周向、球是经线向 —— 每个基本体都不一样，
## 一套通用代码覆盖所有形状比在每个 add_* 里手写靠谱。
func build() -> ArrayMesh:
	var mesh := ArrayMesh.new()
	for s in _surfaces:
		if s.verts.is_empty():
			continue
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = s.verts
		arrays[Mesh.ARRAY_NORMAL] = s.norms
		arrays[Mesh.ARRAY_TEX_UV] = s.uvs
		arrays[Mesh.ARRAY_INDEX] = s.inds
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_material(mesh.get_surface_count() - 1, s.mat)
	return _with_tangents(mesh)


## 给网格的每个 surface 补上切线。
##
## SurfaceTool 没有 set_from_arrays（只能从别的 Mesh 里 append），
## 所以这里用 append_from 把原 surface 整个搬进去，
## 再让 SurfaceTool 按 UV 和法线算切线。
static func _with_tangents(mesh: ArrayMesh) -> ArrayMesh:
	var out := ArrayMesh.new()
	for i in mesh.get_surface_count():
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		st.append_from(mesh, i, Transform3D.IDENTITY)
		st.generate_tangents()
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, st.commit_to_arrays())
		out.surface_set_material(out.get_surface_count() - 1, mesh.surface_get_material(i))
	return out
