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


## 创建一张带 alpha 通道、且预留 mipmap 链的画布。
## use_mipmaps 必须为 true，否则后面 generate_mipmaps() 会直接报错返回。
static func _img(w: int, h: int) -> Image:
	# 必须带 alpha 通道，否则粒子贴图会变成硬边方块
	return Image.create_empty(w, h, true, Image.FORMAT_RGBA8)


## 生成 mipmap 链并包成纹理
static func _tex(img: Image) -> ImageTexture:
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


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
## shade(x, y) 给出该像素颜色。
static func _fill_rows(shade: Callable, size: int, r0: int, r1: int) -> PackedByteArray:
	var buf := PackedByteArray()
	buf.resize((r1 - r0) * size * 4)
	var k := 0
	for y in range(r0, r1):
		for x in size:
			var c: Color = shade.call(x, y)
			# 用截断而不是四舍五入：Image.set_pixel 也是截断的，
			# 这样字节路径算出来的颜色和直接 set_pixel 的版本逐像素完全一致
			buf[k] = clampi(int(c.r * 255.0), 0, 255)
			buf[k + 1] = clampi(int(c.g * 255.0), 0, 255)
			buf[k + 2] = clampi(int(c.b * 255.0), 0, 255)
			buf[k + 3] = clampi(int(c.a * 255.0), 0, 255)
			k += 4
	return buf


## 强制单线程生成（测试用）。
## 贴图是按行区间切给多个线程算的，回归门禁要能验证
## 「并行算出来的每个像素」和「串行逐像素算出来的」完全一样。
static var force_serial := false


## 并行算整张贴图，返回 RGBA8 字节缓冲。
##
## 像素之间没有任何依赖（每个像素只用自己的坐标去查噪声），
## 所以按行区间切给多个线程，结果与单线程逐像素算完全相同。
static func _fill(size: int, shade: Callable) -> PackedByteArray:
	# 线程数留两个核给主线程；贴图太小就别开线程了
	var n := 1 if force_serial else clampi(mini(OS.get_processor_count() - 2, size / 16), 1, 12)
	if n <= 1:
		return _fill_rows(shade, size, 0, size)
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
	for item in chunks:
		buf.append_array(item[1])
	return buf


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


## 沙地：暖色基底 + 大块色斑 + 细颗粒
## 尺寸用 128 而不是 256：沙地铺在整片沙漠上，远处基本被 mip 模糊掉了，
## 256 只会让世界生成多花一倍时间，看不出差别。
static func sand(size: int = 128, seed_v: int = 11) -> ImageTexture:
	var t1 := _tables(8, 4, seed_v)
	var t2 := _tables(32, 2, seed_v + 7)
	var t3 := _tables(64, 1, seed_v + 23)
	var inv := 1.0 / float(size)
	var buf := _fill(size, func(x: int, y: int) -> Color:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 8))
		var b := _b(_pfbm(u, v, t2, 32))
		var c := _b(_pfbm(u, v, t3, 64))
		var col := Color(0.90, 0.78, 0.54).lerp(Color(0.78, 0.62, 0.40), a * 0.9)
		col = col.lerp(Color(0.62, 0.48, 0.30), smoothstep(0.56, 0.96, b) * 0.55)
		col = col.lerp(Color(0.97, 0.92, 0.78), c * 0.10)
		return col)
	return _tex_from_bytes(size, buf)


## 赛道泥土：更深、带车辙纹理
static func dirt_road(size: int = 256, seed_v: int = 77) -> ImageTexture:
	var t1 := _tables(16, 3, seed_v)
	var t2 := _tables(64, 2, seed_v + 13)
	var t3 := _tables(128, 1, seed_v + 41)
	var inv := 1.0 / float(size)
	var buf := _fill(size, func(x: int, y: int) -> Color:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 16))
		var b := _b(_pfbm(u, v, t2, 64))
		var c := _b(_pfbm(u, v, t3, 128))
		var col := Color(0.56, 0.40, 0.26).lerp(Color(0.45, 0.31, 0.19), a)
		col = col.lerp(Color(0.33, 0.22, 0.14), smoothstep(0.62, 1.0, b) * 0.7)
		col = col.lerp(Color(0.70, 0.56, 0.38), c * 0.12)
		return col)
	return _tex_from_bytes(size, buf)


## 岩石：灰褐底 + 裂纹
static func rock(size: int = 64, seed_v: int = 305) -> ImageTexture:
	var t1 := _tables(8, 3, seed_v)
	var t2 := _tables(16, 2, seed_v + 5)
	var inv := 1.0 / float(size)
	var buf := _fill(size, func(x: int, y: int) -> Color:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var a := _b(_pfbm(u, v, t1, 8))
		var b := _b(_pfbm(u, v, t2, 16))
		var col := Color(0.52, 0.48, 0.44).lerp(Color(0.36, 0.33, 0.31), a * 0.9)
		col = col.lerp(Color(0.25, 0.23, 0.22), smoothstep(0.72, 1.0, b) * 0.8)
		return col)
	return _tex_from_bytes(size, buf)


## 轮胎：深灰橡胶 + 花纹块
static func tire(size: int = 64, seed_v: int = 512) -> ImageTexture:
	var t1 := _tables(16, 2, seed_v)
	var inv := 1.0 / float(size)
	var buf := _fill(size, func(x: int, y: int) -> Color:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var n := _b(_pfbm(u, v, t1, 16))
		var col := Color(0.11, 0.11, 0.12).lerp(Color(0.19, 0.19, 0.20), n)
		# 横向花纹沟（v 方向条带）。条带数必须整除边长，否则首尾对不上会留一道缝。
		var band := fposmod(float(x) / float(size) * 16.0, 1.0)
		if band < 0.32:
			col = col.darkened(0.45)
		return col)
	return _tex_from_bytes(size, buf)


## 车漆：带金属闪粉的纯色
static func paint(size: int = 64, base: Color = Color(0.85, 0.25, 0.12), seed_v: int = 88) -> ImageTexture:
	var t1 := _tables(16, 2, seed_v)
	var inv := 1.0 / float(size)
	var buf := _fill(size, func(x: int, y: int) -> Color:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var n := _b(_pfbm(u, v, t1, 16))
		return base.lerp(base.lightened(0.18), n * 0.5))
	return _tex_from_bytes(size, buf)


## 柔和圆点：粒子用
static func soft_dot(size: int = 64) -> ImageTexture:
	var c := float(size) * 0.5
	var buf := _fill(size, func(x: int, y: int) -> Color:
		var d := Vector2(float(x) - c + 0.5, float(y) - c + 0.5).length() / c
		var a := clampf(1.0 - d, 0.0, 1.0)
		a = a * a * (3.0 - 2.0 * a)
		return Color(1.0, 1.0, 1.0, a))
	return _tex_from_bytes(size, buf)


## 尘土粒子：蓬松的团状
static func dust_puff(size: int = 64, seed_v: int = 909) -> ImageTexture:
	var t1 := _tables(8, 3, seed_v)
	var c := float(size) * 0.5
	var inv := 1.0 / float(size)
	var buf := _fill(size, func(x: int, y: int) -> Color:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var d := Vector2(float(x) - c + 0.5, float(y) - c + 0.5).length() / c
		var a := clampf(1.0 - d, 0.0, 1.0)
		a = pow(a, 1.4)
		var n := _b(_pfbm(u, v, t1, 8))
		a *= 0.45 + n * 0.75
		return Color(0.82, 0.70, 0.52, clampf(a, 0.0, 1.0)))
	return _tex_from_bytes(size, buf)


## 灌木/仙人掌表皮
static func cactus_skin(size: int = 64, seed_v: int = 313) -> ImageTexture:
	var t1 := _tables(16, 2, seed_v)
	var inv := 1.0 / float(size)
	var buf := _fill(size, func(x: int, y: int) -> Color:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var n := _b(_pfbm(u, v, t1, 16))
		return Color(0.24, 0.42, 0.22).lerp(Color(0.32, 0.52, 0.26), n))
	return _tex_from_bytes(size, buf)


## 枯木
static func wood(size: int = 64, seed_v: int = 606) -> ImageTexture:
	var t1 := _tables(16, 2, seed_v)
	var inv := 1.0 / float(size)
	var buf := _fill(size, func(x: int, y: int) -> Color:
		var u := (float(x) + 0.5) * inv
		var v := (float(y) + 0.5) * inv
		var n := _b(_pfbm(u, v, t1, 16))
		return Color(0.36, 0.26, 0.18).lerp(Color(0.50, 0.38, 0.26), n))
	return _tex_from_bytes(size, buf)
