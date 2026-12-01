class_name TextureGen
extends RefCounted
## 纯代码生成所有贴图，不依赖任何外部图片资源。

static func _img(w: int, h: int) -> Image:
	# 必须带 alpha 通道，否则粒子贴图会变成硬边方块
	return Image.create_empty(w, h, false, Image.FORMAT_RGBA8)

static func _noise(seed_v: int, freq: float, octaves: int, ntype: int = FastNoiseLite.TYPE_SIMPLEX) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.seed = seed_v
	n.noise_type = ntype
	n.frequency = freq
	n.fractal_octaves = octaves
	return n


## 沙地：暖色基底 + 大块色斑 + 细颗粒
static func sand(size: int = 256, seed_v: int = 11) -> ImageTexture:
	var img := _img(size, size)
	var coarse := _noise(seed_v, 0.028, 4)
	var mid := _noise(seed_v + 7, 0.12, 2)
	var fine := _noise(seed_v + 23, 0.55, 1, FastNoiseLite.TYPE_VALUE)
	for y in size:
		for x in size:
			var a := coarse.get_noise_2d(x, y) * 0.5 + 0.5
			var b := mid.get_noise_2d(x, y) * 0.5 + 0.5
			var c := fine.get_noise_2d(x, y) * 0.5 + 0.5
			var col := Color(0.90, 0.78, 0.54).lerp(Color(0.78, 0.62, 0.40), a * 0.9)
			col = col.lerp(Color(0.62, 0.48, 0.30), smoothstep(0.56, 0.96, b) * 0.55)
			col = col.lerp(Color(0.97, 0.92, 0.78), c * 0.10)
			img.set_pixel(x, y, col)
	return ImageTexture.create_from_image(img)


## 赛道泥土：更深、带车辙纹理
static func dirt_road(size: int = 256, seed_v: int = 77) -> ImageTexture:
	var img := _img(size, size)
	var n1 := _noise(seed_v, 0.05, 3)
	var n2 := _noise(seed_v + 13, 0.22, 2)
	var n3 := _noise(seed_v + 41, 0.6, 1, FastNoiseLite.TYPE_VALUE)
	for y in size:
		for x in size:
			var a := n1.get_noise_2d(x, y) * 0.5 + 0.5
			var b := n2.get_noise_2d(x, y) * 0.5 + 0.5
			var c := n3.get_noise_2d(x, y) * 0.5 + 0.5
			var col := Color(0.56, 0.40, 0.26).lerp(Color(0.45, 0.31, 0.19), a)
			col = col.lerp(Color(0.33, 0.22, 0.14), smoothstep(0.62, 1.0, b) * 0.7)
			col = col.lerp(Color(0.70, 0.56, 0.38), c * 0.12)
			img.set_pixel(x, y, col)
	return ImageTexture.create_from_image(img)


## 岩石：灰褐底 + 裂纹
static func rock(size: int = 128, seed_v: int = 305) -> ImageTexture:
	var img := _img(size, size)
	var n1 := _noise(seed_v, 0.06, 4)
	var n2 := _noise(seed_v + 5, 0.25, 2)
	for y in size:
		for x in size:
			var a := n1.get_noise_2d(x, y) * 0.5 + 0.5
			var b := n2.get_noise_2d(x, y) * 0.5 + 0.5
			var col := Color(0.52, 0.48, 0.44).lerp(Color(0.36, 0.33, 0.31), a * 0.9)
			col = col.lerp(Color(0.25, 0.23, 0.22), smoothstep(0.72, 1.0, b) * 0.8)
			img.set_pixel(x, y, col)
	return ImageTexture.create_from_image(img)


## 轮胎：深灰橡胶 + 花纹块
static func tire(size: int = 128, seed_v: int = 512) -> ImageTexture:
	var img := _img(size, size)
	var n := _noise(seed_v, 0.35, 2)
	for y in size:
		for x in size:
			var v := n.get_noise_2d(x, y) * 0.5 + 0.5
			var col := Color(0.11, 0.11, 0.12).lerp(Color(0.19, 0.19, 0.20), v)
			# 横向花纹沟（v 方向条带）
			var band := fposmod(float(x) / float(size) * 12.0, 1.0)
			if band < 0.32:
				col = col.darkened(0.45)
			img.set_pixel(x, y, col)
	return ImageTexture.create_from_image(img)


## 车漆：带金属闪粉的纯色
static func paint(size: int = 128, base: Color = Color(0.85, 0.25, 0.12), seed_v: int = 88) -> ImageTexture:
	var img := _img(size, size)
	var n := _noise(seed_v, 0.45, 2)
	for y in size:
		for x in size:
			var v := n.get_noise_2d(x, y) * 0.5 + 0.5
			var col := base.lerp(base.lightened(0.18), v * 0.5)
			img.set_pixel(x, y, col)
	return ImageTexture.create_from_image(img)


## 柔和圆点：粒子用
static func soft_dot(size: int = 64) -> ImageTexture:
	var img := _img(size, size)
	var c := float(size) * 0.5
	for y in size:
		for x in size:
			var d := Vector2(float(x) - c + 0.5, float(y) - c + 0.5).length() / c
			var a := clampf(1.0 - d, 0.0, 1.0)
			a = a * a * (3.0 - 2.0 * a)
			img.set_pixel(x, y, Color(1.0, 1.0, 1.0, a))
	return ImageTexture.create_from_image(img)


## 尘土粒子：蓬松的团状
static func dust_puff(size: int = 64, seed_v: int = 909) -> ImageTexture:
	var img := _img(size, size)
	var n := _noise(seed_v, 0.09, 3)
	var c := float(size) * 0.5
	for y in size:
		for x in size:
			var d := Vector2(float(x) - c + 0.5, float(y) - c + 0.5).length() / c
			var a := clampf(1.0 - d, 0.0, 1.0)
			a = pow(a, 1.4)
			var v := n.get_noise_2d(x, y) * 0.5 + 0.5
			a *= 0.45 + v * 0.75
			img.set_pixel(x, y, Color(0.82, 0.70, 0.52, clampf(a, 0.0, 1.0)))
	return ImageTexture.create_from_image(img)


## 灌木/仙人掌表皮
static func cactus_skin(size: int = 64, seed_v: int = 313) -> ImageTexture:
	var img := _img(size, size)
	var n := _noise(seed_v, 0.25, 2)
	for y in size:
		for x in size:
			var v := n.get_noise_2d(x, y) * 0.5 + 0.5
			var col := Color(0.24, 0.42, 0.22).lerp(Color(0.32, 0.52, 0.26), v)
			img.set_pixel(x, y, col)
	return ImageTexture.create_from_image(img)


## 枯木
static func wood(size: int = 64, seed_v: int = 606) -> ImageTexture:
	var img := _img(size, size)
	var n := _noise(seed_v, 0.18, 3)
	for y in size:
		for x in size:
			var v := n.get_noise_2d(x, y) * 0.5 + 0.5
			var col := Color(0.36, 0.26, 0.18).lerp(Color(0.50, 0.38, 0.26), v)
			img.set_pixel(x, y, col)
	return ImageTexture.create_from_image(img)
