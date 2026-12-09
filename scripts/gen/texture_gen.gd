class_name TextureGen
extends RefCounted
## 纯代码生成所有贴图，不依赖任何外部图片资源。
##
## 两条硬性约束（都和「路面材质随位置变化」这个症状直接相关）：
##
## 1) 必须带 mipmap 链。shader 里贴图声明的是 filter_linear_mipmap，
##    而贴图没有 mipmap 链时线性过滤退化成「只采一个像素」——
##    远处路面会闪高频噪点，看起来就像材质在跳。
##
## 2) 必须严格无缝（左右/上下拼接看不出接缝）。
##    路面泥土贴图沿赛道每 8.3 m 就要重复一次，贴图本身不无缝的话，
##    赛道上会出现一圈等距的硬接缝网格。
##    所以这里的噪声不是 FastNoiseLite（它不周期），
##    而是自写的「周期性 Perlin」：格点索引按周期取模，
##    数学上保证 f(x)=f(x+1)、f(y)=f(y+1)。
##
## 性能：噪声是纯 GDScript 算的（FastNoiseLite 是 C++，快但不周期），
## 8 张贴图串行算要 520 ms，是世界生成里最大的一块。
## 像素之间完全独立，所以按行区间切给多个线程并行算，
## 同一张图的像素结果与单线程逐像素算出来的**完全一致**
## （每个像素各自算自己的噪声，没有跨像素的浮点累加）。
## 并行后贴图总耗时约 60 ms。


## 二维整数哈希 -> [-1, 1]
static func _hash2(ix: int, iy: int, seed_v: int) -> float:
	var h := (ix * 374761393 + iy * 668265263 + seed_v * 1442695041) & 0x7fffffff
	h = ((h ^ (h >> 13)) * 1274126177) & 0x7fffffff
	h = h ^ (h >> 16)
	return float(h) * (2.0 / 2147483647.0) - 1.0


## 周期格点上的伪随机梯度方向（Perlin 噪声用）。
## 按「周期 + 种子」缓存：格点数量很少（最大 128×128），
## 缓存后每个像素每个八度就不用再算哈希和三角函数了。
##
## 只在主线程调用（并行前先把要用的表全部预取好），
## 这样工作线程里只读不写，不会并发改字典。
static var _grad_cache := {}


static func _grad_table(period: int, seed_v: int) -> PackedVector2Array:
	var key := period * 1000003 + seed_v
	if _grad_cache.has(key):
		return _grad_cache[key]
	var tbl := PackedVector2Array()
	tbl.resize(period * period)
	for j in period:
		for i in period:
			var a := _hash2(i, j, seed_v) * PI
			tbl[j * period + i] = Vector2(cos(a), sin(a))
	_grad_cache[key] = tbl
	return tbl


## 预取一组八度的梯度表。
##
## 必须在开线程之前调用：工作线程只拿现成的表用，
## 不去碰 _grad_cache（并发写字典是未定义行为）。
static func _tables(base_period: int, octaves: int, seed_v: int) -> Array:
	var tabs := []
	var period := base_period
	for o in octaves:
		tabs.append(_grad_table(period, seed_v + o * 1013))
		period *= 2
	return tabs


## 周期性 Perlin 噪声。
## u, v 是归一化坐标 [0, 1)，tbl 是该周期的梯度表。
## 因为格点索引用取模，所以噪声在 u=0/1、v=0/1 处严格连续。
static func _pnoise(u: float, v: float, tbl: PackedVector2Array, period: int) -> float:
	var lx := u * float(period)
	var ly := v * float(period)
	var i := floori(lx)
	var j := floori(ly)
	var fx := lx - float(i)
	var fy := ly - float(j)
	var i0 := posmod(i, period)
	var i1 := posmod(i + 1, period)
	var j0 := posmod(j, period)
	var j1 := posmod(j + 1, period)
	# 五次插值曲线：值与一阶导在格点处都为 0，拼起来没有格点痕
	var uu := fx * fx * fx * (fx * (fx * 6.0 - 15.0) + 10.0)
	var vv := fy * fy * fy * (fy * (fy * 6.0 - 15.0) + 10.0)
	var gx := fx - 1.0
	var gy := fy - 1.0
	var n00 := tbl[j0 * period + i0]
	var n10 := tbl[j0 * period + i1]
	var n01 := tbl[j1 * period + i0]
	var n11 := tbl[j1 * period + i1]
	var a00 := n00.x * fx + n00.y * fy
	var a10 := n10.x * gx + n10.y * fy
	var a01 := n01.x * fx + n01.y * gy
	var a11 := n11.x * gx + n11.y * gy
	var nx0 := a00 + (a10 - a00) * uu
	var nx1 := a01 + (a11 - a01) * uu
	return (nx0 + (nx1 - nx0) * vv) * 1.4


## 周期性 fBm：每个八度的格点周期翻倍，幅度减半。
## 所有八度都严格周期，整张贴图因此仍然无缝。
##
## 增益：多倍频之间会互相抵消，倍频越多输出越弱。
## 这里按 sqrt(倍频数) 补偿回来，让贴图的颗粒强度和原来用 FastNoiseLite
## 的版本一致（实测旧版 3 倍频的标准差 0.352，这里同样是 0.35）。
static func _pfbm(u: float, v: float, tabs: Array, base_period: int) -> float:
	var octaves := tabs.size()
	var amp := 1.0
	var sum := 0.0
	var norm := 0.0
	var period := base_period
	for o in octaves:
		var tbl: PackedVector2Array = tabs[o]
		sum += _pnoise(u, v, tbl, period) * amp
		norm += amp
		amp *= 0.5
		period *= 2
	var gain := 1.8 * sqrt(float(octaves) / 3.0)
	return clampf(sum / maxf(norm, 0.0001) * gain, -1.0, 1.0)


## 归一化到 [0, 1]
static func _b(v: float) -> float:
	return v * 0.5 + 0.5


## 并行算一段行的像素，返回 RGBA8 字节。
## 一个像素的采样结果：颜色四个分量 + 高度。
##
## 用「输出参数」而不是返回值，是因为回调每像素都要调一次 ——
## 返回数组会在热循环里制造几十万个临时对象。
## 颜色和高度**必须在同一次采样里算**：albedo 的斑驳要和 normal 的凹凸
## 对得上，颜色里有裂纹而法线上没有，看起来就像给平面贴了张花纹纸。
class Sample extends RefCounted:
	var r := 0.0
	var g := 0.0
	var b := 0.0
	var a := 1.0
	var h := 0.0


## 并行算一段行的像素，返回 {"rgb": RGBA8 字节, "h": 高度场}。
##
## shade(x, y, out) 往 out 里写这个像素的颜色和高度。
static func _fill_rows(shade: Callable, size: int, r0: int, r1: int) -> Dictionary:
	var buf := PackedByteArray()
	buf.resize((r1 - r0) * size * 4)
	var hbuf := PackedFloat32Array()
	hbuf.resize((r1 - r0) * size)
	var out := Sample.new()
	var k := 0
	var kk := 0
	for y in range(r0, r1):
		for x in size:
			shade.call(x, y, out)
			# 用截断而不是四舍五入：Image.set_pixel 也是截断的，
			# 这样字节路径算出来的颜色和直接 set_pixel 的版本逐像素完全一致
			buf[k] = clampi(int(out.r * 255.0), 0, 255)
			buf[k + 1] = clampi(int(out.g * 255.0), 0, 255)
			buf[k + 2] = clampi(int(out.b * 255.0), 0, 255)
			buf[k + 3] = clampi(int(out.a * 255.0), 0, 255)
			k += 4
			hbuf[kk] = out.h
			kk += 1
	return {"rgb": buf, "h": hbuf}


## 强制单线程生成（测试用）。
## 贴图是按行区间切给多个线程算的，回归门禁要能验证
## 「并行算出来的每个像素」和「串行逐像素算出来的」完全一样。
static var force_serial := false


## 并行算整张贴图，返回 {"rgb": RGBA8 字节, "h": 高度场}。
##
## 像素之间没有任何依赖（每个像素只用自己的坐标去查噪声），
## 所以按行区间切给多个线程，结果与单线程逐像素算完全相同。
static func _fill(size: int, shade: Callable) -> Dictionary:
	# 线程数留两个核给主线程；贴图太小就别开线程了
	# size / 16 用整数除法：这里要的是「16 像素一块」的整块大小，刻意截断
	@warning_ignore("integer_division")
	var n := 1 if force_serial else clampi(mini(OS.get_processor_count() - 2, size / 16), 1, 12)
	if n <= 1:
		return _fill_rows(shade, size, 0, size)
	# 每块行数：向上取整的整除分块，块大小必须是整数行数，刻意截断
	@warning_ignore("integer_division")
	var rows := (size + n - 1) / n
	var lock := Mutex.new()
	var chunks: Array = []
	var ids: Array = []
	for t in n:
		var r0 := t * rows
		if r0 >= size:
			break
		var r1 := mini(size, r0 + rows)
		var task := func() -> void:
			var c := _fill_rows(shade, size, r0, r1)
			lock.lock()
			chunks.append([r0, c])
			lock.unlock()
		ids.append(WorkerThreadPool.add_task(task))
	for id in ids:
		WorkerThreadPool.wait_for_task_completion(id)
	# 线程回来的顺序不保证，先按起始行号排好再拼
	chunks.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) < int(b[0]))
	var buf := PackedByteArray()
	var hbuf := PackedFloat32Array()
	for item in chunks:
		buf.append_array(item[1]["rgb"])
		hbuf.append_array(item[1]["h"])
	return {"rgb": buf, "h": hbuf}


## 字节缓冲 -> 带 mipmap 链的纹理。
##
## 不能直接 Image.set_data(..., use_mipmaps=true, ...)：
## 那个接口要求数据里已经包含整条 mip 链（大小是 4/3 倍），
## 只给第一层会直接读越界。所以先建一张「无 mipmap」的底图，
## 再 blit 进预留了 mipmap 链的画布，最后生成 mipmap。
static func _tex_from_bytes(size: int, buf: PackedByteArray) -> ImageTexture:
	var base := Image.create_from_data(size, size, false, Image.FORMAT_RGBA8, buf)
	var img := Image.create_empty(size, size, true, Image.FORMAT_RGBA8)
	img.blit_rect(base, Rect2i(0, 0, size, size), Vector2i.ZERO)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


## 高度场 -> 切线空间法线贴图。
##
## 差分**环绕取模**（左右/上下都取模）：贴图必须无缝，
## 边界直接 clamp 会在每张贴图的边缘留下一圈假的高原，
## 拼起来就是一条接缝。
##
## 绿通道的符号 —— 这是最容易搞反的一步，错了法线整体是「凹陷」的：
##
## Godot 的副切线是 BINORMAL = cross(N, T) * w。
## 本项目所有基本体（盒 / 圆柱 / 球 / 楔形）算出来的 BINORMAL
## 都指向 **-V**（几何 +V 的反方向）—— 已用数值方式逐三角面验证过。
## 于是绿通道表示的是「沿 -V 方向的分量」，也就是沿贴图行号**减小**的方向。
##
## 高度往 +V 增大 → 坡面朝 -V 倾斜 → 沿 -V 的分量为**正** → 绿通道取 +dh/drow。
##
## strength 是「高度 → 坡度」的放大倍数。高度场是 0..1 的，
## 相邻像素的差通常只有 0.01~0.05，不放大的话法线几乎是平的（等于没有）。
static func height_to_normal(size: int, h: PackedFloat32Array, strength: float) -> ImageTexture:
	var buf := PackedByteArray()
	buf.resize(size * size * 4)
	var k := 0
	for y in size:
		var ym := posmod(y - 1, size) * size
		var yp := posmod(y + 1, size) * size
		var yc := y * size
		for x in size:
			var xl := posmod(x - 1, size)
			var xr := posmod(x + 1, size)
			var dx := (h[yc + xr] - h[yc + xl]) * 0.5
			var dy := (h[yp + x] - h[ym + x]) * 0.5
			var n := Vector3(-dx * strength, dy * strength, 1.0).normalized()
			buf[k] = clampi(int((n.x * 0.5 + 0.5) * 255.0), 0, 255)
			buf[k + 1] = clampi(int((n.y * 0.5 + 0.5) * 255.0), 0, 255)
			buf[k + 2] = clampi(int((n.z * 0.5 + 0.5) * 255.0), 0, 255)
			buf[k + 3] = 255
			k += 4
	return _tex_from_bytes(size, buf)


## 高度场 -> ORM 贴图（R = AO，G = 粗糙度，B = 金属度）。
##
## Godot 的 StandardMaterial3D 里 roughness 取这张图的绿通道、
## metallic 取蓝通道、ao 取红通道 —— 所以三张逻辑图打包成一张，
## 少两次采样绑定。
##
## AO 用「高度场和邻域均值的差」近似：凹的地方比周围低，
## 天空被挡住的面积大，就更暗。差值只取正半边（凸出来的地方不额外加亮）。
## 这不是真的 AO，但对贴图级的凹陷阴影足够用，而且不需要光线追踪。
##
## 粗糙度跟着高度走：凹处（积灰、积沙）更粗糙，凸处（被磨过）更光。
## **粗糙度有变化**是「塑料感」最大的杀手 —— 一整片同一个粗糙度的表面，
## 不管贴什么纹理都像塑料。
static func height_to_orm(size: int, h: PackedFloat32Array, ao_strength: float, rough_base: float, rough_var: float, metallic: float) -> ImageTexture:
	var buf := PackedByteArray()
	buf.resize(size * size * 4)
	var k := 0
	for y in size:
		var ym := posmod(y - 1, size) * size
		var yp := posmod(y + 1, size) * size
		var yc := y * size
		for x in size:
			var xl := posmod(x - 1, size)
			var xr := posmod(x + 1, size)
			var avg := (h[yc + xl] + h[yc + xr] + h[ym + x] + h[yp + x]) * 0.25
			var ao := clampf(1.0 - maxf(avg - h[yc + x], 0.0) * ao_strength, 0.0, 1.0)
			var rough := clampf(rough_base + (h[yc + x] - 0.5) * rough_var * 2.0, 0.04, 1.0)
			buf[k] = clampi(int(ao * 255.0), 0, 255)
			buf[k + 1] = clampi(int(rough * 255.0), 0, 255)
			buf[k + 2] = clampi(int(clampf(metallic, 0.0, 1.0) * 255.0), 0, 255)
			buf[k + 3] = 255
			k += 4
	return _tex_from_bytes(size, buf)


## 给 Terrain3D 用的法线贴图：RGB = 法线，**A = 粗糙度**。
##
## Terrain3D 的贴图资产只有一个 normal 贴图槽，粗糙度是走这张图的
## alpha 通道的（其着色器 `nrm.a = clamp(nrm.a + _texture_roughness_mod_array[id], 0, 1)`）。
## 我们的法线贴图 alpha 原本填的是 255（= 1.0，全糙），
## 所以这里另出一张把 ORM 的粗糙度写进 alpha，粗糙度的变化才不丢。
static func _normal_with_rough(size: int, h: PackedFloat32Array, strength: float,
		rough_base: float, rough_var: float) -> ImageTexture:
	var buf := PackedByteArray()
	buf.resize(size * size * 4)
	var k := 0
	for y in size:
		var ym := posmod(y - 1, size) * size
		var yp := posmod(y + 1, size) * size
		var yc := y * size
		for x in size:
			var xl := posmod(x - 1, size)
			var xr := posmod(x + 1, size)
			var dx := (h[yc + xr] - h[yc + xl]) * 0.5
			var dy := (h[yp + x] - h[ym + x]) * 0.5
			var n := Vector3(-dx * strength, dy * strength, 1.0).normalized()
			var rough := clampf(rough_base + (h[yc + x] - 0.5) * rough_var * 2.0, 0.04, 1.0)
			buf[k] = clampi(int((n.x * 0.5 + 0.5) * 255.0), 0, 255)
			buf[k + 1] = clampi(int((n.y * 0.5 + 0.5) * 255.0), 0, 255)
			buf[k + 2] = clampi(int((n.z * 0.5 + 0.5) * 255.0), 0, 255)
			buf[k + 3] = clampi(int(rough * 255.0), 0, 255)
			k += 4
	return _tex_from_bytes(size, buf)


## 给 Terrain3D 用的 albedo：RGB 不变，**alpha 通道塞 AO**。
##
## Terrain3D 的贴图资产没有单独的 AO 贴图槽，AO 走 albedo 的 alpha
## （其着色器 `alb.a * alb.a`）。AO 用跟 height_to_orm 一样的算法算，
## 保证两边的暗部一致。
static func _albedo_with_ao(size: int, rgb: PackedByteArray, h: PackedFloat32Array,
		ao_strength: float) -> ImageTexture:
	var buf := PackedByteArray()
	buf.resize(size * size * 4)
	var k := 0
	for y in size:
		var ym := posmod(y - 1, size) * size
		var yp := posmod(y + 1, size) * size
		var yc := y * size
		for x in size:
			var xl := posmod(x - 1, size)
			var xr := posmod(x + 1, size)
			var avg := (h[yc + xl] + h[yc + xr] + h[ym + x] + h[yp + x]) * 0.25
			var ao := clampf(1.0 - maxf(avg - h[yc + x], 0.0) * ao_strength, 0.0, 1.0)
			buf[k] = rgb[k]
			buf[k + 1] = rgb[k + 1]
			buf[k + 2] = rgb[k + 2]
			buf[k + 3] = clampi(int(ao * 255.0), 0, 255)
			k += 4
	return _tex_from_bytes(size, buf)


## 把一次采样产出的字节 + 高度，打包成一套 PBR 贴图。
##
## 返回 {"albedo", "albedo_ao", "normal", "normal_rough", "orm"}。
## 后三个是给 Terrain3D 用的变体（见各自上面的注释）。
static func _pack_set(size: int, out: Dictionary, normal_strength: float, ao_strength: float, rough_base: float, rough_var: float, metallic: float) -> Dictionary:
	return {
		"albedo": _tex_from_bytes(size, out["rgb"]),
		"albedo_ao": _albedo_with_ao(size, out["rgb"], out["h"], ao_strength),
		"normal": height_to_normal(size, out["h"], normal_strength),
		"normal_rough": _normal_with_rough(size, out["h"], normal_strength, rough_base, rough_var),
		"orm": height_to_orm(size, out["h"], ao_strength, rough_base, rough_var, metallic),
	}



## 沙地：暖色基底 + 大块色斑 + 细颗粒
##
## 高度 = 细颗粒（t3）+ 中频起伏（t2）。沙粒的高频起伏是
## 「看起来有颗粒」的主要来源 —— 只有颜色没有凹凸的话，
## 远看还是一片糊的塑料纸。
static func sand_set(size: int = 128, seed_v: int = 11) -> Dictionary:
	var t1 := _tables(8, 4, seed_v)
	var t2 := _tables(32, 2, seed_v + 7)
	var t3 := _tables(64, 1, seed_v + 23)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 8))
		var b := _b(_pfbm(u, v, t2, 32))
		var c := _b(_pfbm(u, v, t3, 64))
		var col := Color(0.90, 0.78, 0.54).lerp(Color(0.78, 0.62, 0.40), a * 0.9)
		col = col.lerp(Color(0.62, 0.48, 0.30), smoothstep(0.56, 0.96, b) * 0.55)
		col = col.lerp(Color(0.97, 0.92, 0.78), c * 0.10)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		# 高度里**不要最细的那层噪声**（t3 是 64 周期 = 4 px 一循环）：
		# 法线贴图里 4 px 的特征在地面上只有几厘米，远处直接走样成麻点。
		# 颜色可以有（那是「沙粒」的质感），高度不行。
		o.h = b * 0.72 + a * 0.28)
	return _pack_set(size, out, 2.2, 2.4, 0.95, 0.10, 0.0)


static func sand(size: int = 128, seed_v: int = 11) -> ImageTexture:
	return sand_set(size, seed_v)["albedo"]


## 赛道泥土：更深、带碎石颗粒
##
## 高度 = 碎石颗粒（t3）+ 中频起伏（t2）。路面是被车反复碾过的，
## 高频要碎、要硬，不能像沙地那样软塌塌的。
static func dirt_road_set(size: int = 256, seed_v: int = 77) -> Dictionary:
	var t1 := _tables(16, 3, seed_v)
	# 中期噪声用 32 周期而不是 64：64 周期在 256 px 上是 4 px 一循环，
	# 斑块细到在地面上只有 13 cm，远处看着像电视雪花而不是土块。
	var t2 := _tables(32, 2, seed_v + 13)
	var t3 := _tables(128, 1, seed_v + 41)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 16))
		var b := _b(_pfbm(u, v, t2, 32))
		var c := _b(_pfbm(u, v, t3, 128))
		var col := Color(0.56, 0.40, 0.26).lerp(Color(0.45, 0.31, 0.19), a)
		col = col.lerp(Color(0.33, 0.22, 0.14), smoothstep(0.62, 1.0, b) * 0.7)
		col = col.lerp(Color(0.70, 0.56, 0.38), c * 0.12)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		o.h = b * 0.68 + a * 0.32)
	return _pack_set(size, out, 1.9, 2.6, 0.88, 0.14, 0.0)


static func dirt_road(size: int = 256, seed_v: int = 77) -> ImageTexture:
	return dirt_road_set(size, seed_v)["albedo"]


## 岩石：灰褐底 + 裂纹
##
## 高度 = 大块起伏（a）+ 裂纹（b 取反）。
## 颜色里 b 越大越暗（那是裂纹），高度里同一处要**更低** ——
## 颜色和高度必须指向同一个特征，否则看着像贴了张裂纹花纹纸。
static func rock_set(size: int = 128, seed_v: int = 305) -> Dictionary:
	var t1 := _tables(8, 3, seed_v)
	var t2 := _tables(16, 2, seed_v + 5)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 8))
		var b := _b(_pfbm(u, v, t2, 16))
		var col := Color(0.52, 0.48, 0.44).lerp(Color(0.36, 0.33, 0.31), a * 0.9)
		col = col.lerp(Color(0.25, 0.23, 0.22), smoothstep(0.72, 1.0, b) * 0.8)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		o.h = a * 0.38 + (1.0 - b) * 0.62)
	return _pack_set(size, out, 3.4, 3.0, 0.92, 0.12, 0.0)


static func rock(size: int = 128, seed_v: int = 305) -> ImageTexture:
	return rock_set(size, seed_v)["albedo"]


## 柔和圆点：粒子用（只有颜色，没有高度 —— 粒子不吃 PBR）
static func soft_dot(size: int = 64) -> ImageTexture:
	var c := float(size) * 0.5
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var d := Vector2(float(x) - c + 0.5, float(y) - c + 0.5).length() / c
		var a := clampf(1.0 - d, 0.0, 1.0)
		a = a * a * (3.0 - 2.0 * a)
		o.r = 1.0
		o.g = 1.0
		o.b = 1.0
		o.a = a
		o.h = 0.0)
	return _tex_from_bytes(size, out["rgb"])


## 尘土粒子：蓬松的团状（只有颜色）
static func dust_puff(size: int = 64, seed_v: int = 909) -> ImageTexture:
	var t1 := _tables(8, 3, seed_v)
	var c := float(size) * 0.5
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var d := Vector2(float(x) - c + 0.5, float(y) - c + 0.5).length() / c
		var a := clampf(1.0 - d, 0.0, 1.0)
		a = pow(a, 1.4)
		var n := _b(_pfbm(u, v, t1, 8))
		a *= 0.45 + n * 0.75
		o.r = 0.82
		o.g = 0.70
		o.b = 0.52
		o.a = clampf(a, 0.0, 1.0)
		o.h = 0.0)
	return _tex_from_bytes(size, out["rgb"])


## 仙人掌表皮
##
## 高度 = 竖棱（沿周向重复的肋条）+ 表皮颗粒。
## 仙人掌的网格是圆柱拼的，u 是周向、v 是轴向，
## 所以肋条是「u 方向重复、v 方向恒定」的条纹。
static func cactus_skin_set(size: int = 128, seed_v: int = 313) -> Dictionary:
	var t1 := _tables(16, 2, seed_v)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var n := _b(_pfbm(u, v, t1, 16))
		var col := Color(0.24, 0.42, 0.22).lerp(Color(0.32, 0.52, 0.26), n)
		# 8 条竖棱（周期必须整除边长，否则接缝处会有一条假棱）
		var rib := 0.5 + 0.5 * sin(u * TAU * 8.0)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		o.h = rib * 0.55 + n * 0.45)
	return _pack_set(size, out, 2.2, 2.2, 0.86, 0.10, 0.0)


static func cactus_skin(size: int = 128, seed_v: int = 313) -> ImageTexture:
	return cactus_skin_set(size, seed_v)["albedo"]


## 枯木
##
## 高度 = 年轮条纹（沿周向重复）+ 木质纤维。
## 木头是最值得做 PBR 的道具：木栅栏 760 段满屏都是，
## 木纹的凹凸一下去，整条赛道的质感就变了。
static func wood_set(size: int = 128, seed_v: int = 606) -> Dictionary:
	var t1 := _tables(16, 2, seed_v)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var n := _b(_pfbm(u, v, t1, 16))
		var col := Color(0.36, 0.26, 0.18).lerp(Color(0.50, 0.38, 0.26), n)
		# 年轮：6 圈绕一圈（周期整除边长，接缝才对得上）
		var ring := 0.5 + 0.5 * sin(u * TAU * 6.0 + n * 2.4)
		# 顺纤维方向再拉一道细纹
		var fibre := 0.5 + 0.5 * sin(v * TAU * 24.0 + n * 5.0)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		o.h = ring * 0.6 + fibre * 0.2 + n * 0.2)
	return _pack_set(size, out, 2.0, 2.2, 0.94, 0.10, 0.0)


static func wood(size: int = 128, seed_v: int = 606) -> ImageTexture:
	return wood_set(size, seed_v)["albedo"]


## 红岩地面：赤色岩层 + 水平层理 + 细裂纹
##
## 层理是**沿 v 方向重复的条带**（周期必须整除边长，否则接缝处错开一层）。
## 颜色和高度必须指向同一个特征：亮层理在高度上也要凸出来，
## 否则看着像一张画了条纹的花纹纸。
static func redrock_set(size: int = 256, seed_v: int = 811) -> Dictionary:
	var t1 := _tables(8, 3, seed_v)
	var t2 := _tables(32, 2, seed_v + 11)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 8))
		var b := _b(_pfbm(u, v, t2, 32))
		# 层理：8 条横带 + 噪声扰动（层理不是笔直的，要被侵蚀打断）
		var band := 0.5 + 0.5 * sin(v * TAU * 8.0 + a * 2.2)
		var col := Color(0.66, 0.36, 0.25).lerp(Color(0.50, 0.26, 0.19), a * 0.85)
		col = col.lerp(Color(0.80, 0.52, 0.36), band * 0.45)
		col = col.lerp(Color(0.38, 0.19, 0.15), smoothstep(0.74, 1.0, b) * 0.45)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		o.h = band * 0.55 + a * 0.45)
	return _pack_set(size, out, 2.3, 2.4, 0.94, 0.10, 0.0)


static func redrock(size: int = 256, seed_v: int = 811) -> ImageTexture:
	return redrock_set(size, seed_v)["albedo"]


## 红土路面：压实的红土 + 碎石。比普通泥土路面更红、更亮一点。
static func red_dirt_road_set(size: int = 256, seed_v: int = 823) -> Dictionary:
	var t1 := _tables(16, 3, seed_v)
	var t2 := _tables(32, 2, seed_v + 17)
	var t3 := _tables(128, 1, seed_v + 43)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 16))
		var b := _b(_pfbm(u, v, t2, 32))
		var c := _b(_pfbm(u, v, t3, 128))
		var col := Color(0.50, 0.29, 0.21).lerp(Color(0.40, 0.22, 0.16), a)
		col = col.lerp(Color(0.30, 0.16, 0.12), smoothstep(0.62, 1.0, b) * 0.65)
		col = col.lerp(Color(0.72, 0.50, 0.36), c * 0.12)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		o.h = b * 0.66 + a * 0.34)
	return _pack_set(size, out, 1.9, 2.6, 0.88, 0.14, 0.0)


## 雪地：近白 + 淡蓝阴影 + 被风吹出来的雪脊
##
## 高度刻意做得很**低频**（雪面是被压实 / 被风推平的），
## 细碎起伏交给细节法线 —— 高度里塞高频的话，雪面会像一堆碎纸屑。
static func snow_set(size: int = 256, seed_v: int = 907) -> Dictionary:
	var t1 := _tables(8, 3, seed_v)
	var t2 := _tables(24, 2, seed_v + 19)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 8))
		var b := _b(_pfbm(u, v, t2, 24))
		var col := Color(0.94, 0.96, 0.99).lerp(Color(0.80, 0.86, 0.95), a * 0.55)
		col = col.lerp(Color(0.99, 0.99, 1.00), smoothstep(0.62, 1.0, b) * 0.5)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		o.h = b * 0.7 + a * 0.3)
	return _pack_set(size, out, 1.5, 2.0, 0.88, 0.08, 0.0)


static func snow(size: int = 256, seed_v: int = 907) -> ImageTexture:
	return snow_set(size, seed_v)["albedo"]


## 压实的雪路：灰白 + 轮辙 + 被踩出来的硬壳。
##
## 比原野的雪**暗一档、糙一档**：车压出来的路是湿的、结实的，
## 不然雪路和雪地分不出来，玩家不知道往哪开。
static func snow_road_set(size: int = 256, seed_v: int = 919) -> Dictionary:
	var t1 := _tables(16, 3, seed_v)
	var t2 := _tables(32, 2, seed_v + 29)
	var t3 := _tables(128, 1, seed_v + 47)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 16))
		var b := _b(_pfbm(u, v, t2, 32))
		var c := _b(_pfbm(u, v, t3, 128))
		var col := Color(0.72, 0.75, 0.80).lerp(Color(0.62, 0.65, 0.71), a)
		# 轮辙：两条横带（周期整除边长，接缝对得上）
		var rut := 0.0
		var lane := fposmod(v * 2.0, 1.0)
		if lane > 0.34 and lane < 0.66:
			rut = 1.0
			col = col.darkened(0.14)
		col = col.lerp(Color(0.85, 0.88, 0.93), c * 0.10)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		o.h = (1.0 - rut) * 0.25 + b * 0.55 + a * 0.20)
	return _pack_set(size, out, 1.8, 2.4, 0.80, 0.12, 0.0)


static func snow_road(size: int = 256, seed_v: int = 919) -> ImageTexture:
	return snow_road_set(size, seed_v)["albedo"]


## 草地：深浅绿斑 + 干枯的草黄
##
## 高度里放的是**土块的起伏**而不是草叶（草叶是亚米级的，
## 跟沙地那张图一样，太细的高度在远处会走样成麻点）。
static func grass_set(size: int = 256, seed_v: int = 1013) -> Dictionary:
	var t1 := _tables(8, 4, seed_v)
	var t2 := _tables(32, 2, seed_v + 7)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 8))
		var b := _b(_pfbm(u, v, t2, 32))
		var col := Color(0.30, 0.42, 0.22).lerp(Color(0.21, 0.32, 0.17), a * 0.9)
		col = col.lerp(Color(0.46, 0.56, 0.29), smoothstep(0.58, 0.96, b) * 0.5)
		# 干草：一小片枯黄，打破整片绿
		var dry := smoothstep(0.80, 1.0, _b(_pfbm(u, v, t2, 32)))
		col = col.lerp(Color(0.56, 0.52, 0.28), dry * 0.35)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		o.h = b * 0.6 + a * 0.4)
	return _pack_set(size, out, 1.8, 2.4, 0.95, 0.10, 0.0)


static func grass(size: int = 256, seed_v: int = 1013) -> ImageTexture:
	return grass_set(size, seed_v)["albedo"]


## 针叶 / 树叶：深绿底 + 一道道细针。
##
## 松树和灌木都用这一张。针叶的条纹必须**沿 v 方向**：
## 锥体的 UV 里 v 是轴向（从下往上），条纹横着绕一圈才是针叶簇的样子。
static func foliage_set(size: int = 128, seed_v: int = 1109) -> Dictionary:
	var t1 := _tables(16, 2, seed_v)
	var inv := 1.0 / float(size)
	var out := _fill(size, func(x: int, y: int, o: Sample) -> void:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var n := _b(_pfbm(u, v, t1, 16))
		var col := Color(0.13, 0.26, 0.16).lerp(Color(0.22, 0.38, 0.22), n)
		# 针叶：绕周向重复的细条（周期整除边长）
		var needle := 0.5 + 0.5 * sin(u * TAU * 16.0 + n * 1.6)
		col = col.lerp(Color(0.28, 0.44, 0.24), needle * 0.22)
		o.r = col.r
		o.g = col.g
		o.b = col.b
		o.a = 1.0
		o.h = needle * 0.7 + n * 0.3)
	return _pack_set(size, out, 2.2, 2.2, 0.88, 0.10, 0.0)


static func foliage(size: int = 128, seed_v: int = 1109) -> ImageTexture:
	return foliage_set(size, seed_v)["albedo"]
