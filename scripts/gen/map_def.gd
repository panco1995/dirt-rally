class_name MapDef
extends Resource
## 一张地图的全部定义 —— **一个文件就是一张图**。
##
## 以前地图配置散在三处：GameMenu.MAPS 那张大表（路线 + 几何）、
## TerrainField.DEFAULT_SCENERY（景色）、Biome.THEMES（外观）。
## 改一张图要跨三个文件找，改完还得同步改门禁里的期望值。
## 现在合并成 maps/<id>.tres：路线参数 + 景色参数 + 外观（群系）都在一个文件里，
## 加一张图 = 新建一个文件，代码一行都不用动。
##
## 字段（改之前先看 MapLibrary 的表，以及 README 的「① 读地图」一节）：
##   id             地图 id：命令行 --map、存档、菜单都用它
##   name_key       i18n key：菜单上的名字
##   desc_key       i18n key：地图说明
##   enabled        false = 菜单里灰掉、不能选（留着但先不开）
##   order          菜单里的排序，小的在前
##   theme          群系（外观）：地面/路面贴图、天空、道具、扬尘（见 biome.gd）
##   random_seed    随机种子：换种子 = 换一条完全不同的赛道
##   world_size     世界边长（米）。地形网格是 world_size+1 个顶点，即 1 m 一格
##   basin          盆地半径（米）：赛道整个留在里面。赛道变长只能靠把盆地做大
##   length         目标赛道长度（米）：生成器挑最接近的（腿数, 腿间距）组合
##   layout         "loop" = 闭合环（跑 laps 圈）；"sprint" = 单圈（过完最后检查点即完赛）
##   style          路线风格："circuit" = 长直道 + 大弯；"serpentine" = 蛇形折返
##   laps           跑几圈（sprint 固定 1）
##   jumps          放几个飞车跳板（只放在按玩家极速飞出去还能落在路面上的位置）
##   forks          放几条分叉路线（切发卡弯的近道：更短但更急）
##   max_grade      最大纵坡；0 = 用 TrackPath.DEFAULT_MAX_GRADE（14%）
##   elevation_waves 纵断面的波（见 TrackPath._elevation_profile）；空 = 用默认那三组
##   scenery        景色参数（见 MapScenery）

## 菜单里的排序（小在前）。用显式数字而不是靠文件名排 ——
## 文件名排序会让「canyon」排到「desert」前面，菜单顺序跟着变。
@export var order := 10
@export var id: StringName = &""      ## 地图 id
@export var name_key := ""            ## i18n key：地图名
@export var desc_key := ""            ## i18n key：地图说明
@export var enabled := true           ## 关掉 = 菜单里灰掉、不能选
@export var theme: StringName = &"desert"  ## 群系（外观），见 biome.gd
## 随机种子。
##
## 不能叫 seed：GDScript 有个全局函数 seed()，成员变量同名会把函数遮掉，
## 编译时一堆 SHADOWED_GLOBAL_IDENTIFIER 警告。
@export var random_seed := 20260901
@export var world_size := 460.0       ## 世界边长（米）
@export var basin := 175.0            ## 盆地半径（米）
@export var length := 900.0           ## 目标赛道长度（米）
@export var layout := "loop"          ## loop = 闭合环 / sprint = 单圈
@export var style := "circuit"        ## 路线风格
@export var laps := 3                 ## 跑几圈
@export var jumps := 2                ## 跳板数量
@export var forks := 2                ## 分叉数量
## 赛道两侧的围栏风格：railing（铁栅栏）/ wall（实体围墙）。
## 见 PropFactory.FENCE_STYLE_IDS。写错了会退回铁栅栏并报一次警告。
@export var fence_style: StringName = &"railing"
@export var max_grade := 0.0          ## 最大纵坡；0 = 用 TrackPath 的默认值
## 纵断面的波：每项 {"count": 波数, "amp": 振幅(米)}。
## 空数组 = 用 TrackPath.DEFAULT_ELEVATION_WAVES。
@export var elevation_waves: Array = []
## **外置赛道**文件（res:// 下的 JSON）。非空 = 这张图的赛道不是合成的，
## 而是文件里给的一条真实中心线（见 TrackPath.from_external）。
##
## 留空 = 走程序化生成那条路（老规矩）。
##
## 现有的两张：maps/nfs5_autobahn.tres（NFS5 的高速公路赛段）、
## maps/nfs5_alps.tres（NFS5 的阿尔卑斯山路），
## 数据在 assets/nfs/nfs5_autobahn/、assets/nfs/nfs5_alps/，
## 来源见那两个目录的 NOTICE.md。
@export var external_route := ""
## **外置几何体**目录（res:// 下）。非空 = 这张图有**真实模型**：
## 地形、路面、景物都用模型里的那份，程序化地形和路面 ribbon 让位。
##
## 目录里要有 model.bin 和 textures/（由 tools/bake_nfs5_model.mjs 烘焙）。
## 模型地图**照样要 external_route** —— 检查点 / AI / 小地图 / 相机都靠中心线。
##
## 现有的一张：maps/nfs5_alps.tres（NFS5 的阿尔卑斯山路）。
@export var external_model := ""
@export var scenery: MapScenery = null  ## 景色参数；没配就用 MapScenery 的默认值


## 赛道参数（TrackPath.generate 的入参）。
##
## 走 TrackPath.spec_of 而不是自己拼：spec 的默认值（默认纵坡、默认波数）
## 只有那一份，在那儿改就够；别的地方再抄一遍迟早对不上。
func spec() -> Dictionary:
	return TrackPath.spec_of({
		"seed": random_seed,
		"layout": layout,
		"style": style,
		"basin": basin,
		"length": length,
		"jumps": jumps,
		"forks": forks,
		"max_grade": max_grade if max_grade > 0.0 else TrackPath.DEFAULT_MAX_GRADE,
		"elevation_waves": elevation_waves,
		"external_route": external_route,
	})


## 这张图现在能不能用。
##
## 外置赛道的文件不在（数据没跟着走）时返回 false ——
## 菜单里不该出现一张开不了的图，点进去才发现是空的就晚了。
##
## 模型地图也一样：model.bin 不在就是开不了。
func is_available() -> bool:
	if not external_route.is_empty() and not FileAccess.file_exists(external_route):
		return false
	if not external_model.is_empty() and not ModelMap.has_model(external_model):
		return false
	return true


## 景色参数（TerrainField 的入参）。
## 没配（.tres 里没写 scenery 子资源）就用 MapScenery 的默认值 —— 不会因为
## 忘了写就得到一片平地。
func scenery_res() -> MapScenery:
	if scenery == null:
		scenery = MapScenery.new()
	return scenery
