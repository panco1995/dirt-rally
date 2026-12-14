class_name MapLibrary
extends RefCounted
## 地图清单：**扫 res://maps/ 目录**，把里面每个地图文件读成一张地图。
##
## 为什么运行时扫目录，而不是代码里写死一张表：
##   「加一张地图」应该等于「新建一个地图文件」。
##   以前 GameMenu.MAPS 那张大表就是反面教材 —— 加图要动代码，
##   门禁里还得再抄一份期望值，改漏一处就是「门禁跑的不是玩家玩的图」。
##   现在加图 = 在 maps/ 里新建一个 .tres，菜单、生成、门禁、诊断全都自己认出来。
##
## 导出后也扫得到：export_presets.cfg 的 export_filter = all_resources，
## 地图文件是资源，会被打进包；目录扫描读的是包内的文件表。
##
## 排序：按 MapDef.order（小在前）。不靠文件名排 —— 文件名排序会把
## "canyon" 排到 "desert" 前面，菜单顺序会莫名其妙地变。

const DIR := "res://maps"        ## 地图目录
const SUFFIX := ".tres"         ## 地图文件后缀

static var _cache: Array[MapDef] = []
static var _loaded := false


## 全部地图（按 order 排好的）。第一次调用时读目录，之后走缓存。
static func all() -> Array[MapDef]:
	if not _loaded:
		_loaded = true
		_cache = _read_dir()
	return _cache


## 按 id 找一张地图；找不到返回 null。
static func by_id(id: String) -> MapDef:
	for m: MapDef in all():
		if str(m.id) == id:
			return m
	return null


## 兜底的那张图（order 最小的）。地图 id 来自存档 / 命令行 / 测试脚本，
## 对不上时落到它，而不是让世界生成拿着空参数去跑。
static func default() -> MapDef:
	var list := all()
	return list[0] if not list.is_empty() else null


## 全部地图 id（给报错信息用）。
static func ids() -> PackedStringArray:
	var out := PackedStringArray()
	for m: MapDef in all():
		out.append(str(m.id))
	return out


## 读目录里的地图文件。
##
## ⚠️ 导出后的两个坑都在这儿处理掉了：
##   1) 文本资源导出时可能被转成二进制，目录里留下的是 "<名字>.remap"；
##      去掉 .remap 再 load，加载器会顺着 remap 找到真正的资源。
##   2) 转换后的文件也可能直接叫 "<名字>.res"。所以不按后缀筛，
##      一律 load 一次，拿到了 MapDef 才算地图 —— 认错了类型直接丢掉。
static func _read_dir() -> Array[MapDef]:
	var out: Array[MapDef] = []
	var files := DirAccess.get_files_at(DIR)
	for f: String in files:
		var name := f
		if name.ends_with(".remap"):
			name = name.trim_suffix(".remap")
		var res := ResourceLoader.load(DIR + "/" + name)
		if res is MapDef:
			# 外置赛道的文件没跟着走时，这张图开不了 ——
			# 别让它出现在菜单里，点了才发现是空的。
			if not res.is_available():
				continue
			out.append(res)
		elif name.ends_with(SUFFIX):
			push_warning("地图文件不是 MapDef，已跳过：%s" % name)
	if out.is_empty():
		push_error("地图目录 %s 里没有可用地图（.tres 文件）" % DIR)
		return out
	out.sort_custom(func(a: MapDef, b: MapDef) -> bool:
		if a.order != b.order:
			return a.order < b.order
		return str(a.id) < str(b.id))
	return out
