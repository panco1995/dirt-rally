class_name MapScenery
extends Resource
## 一张地图的「景色参数」：路线两侧的地形长什么样。
##
## 这些数字以前埋在 TerrainField.DEFAULT_SCENERY 里，**所有地图共用一套**，
## 改一处全体跟着变 —— 想给沙漠换个更高的崖、给草原来个缓坡都没地方下手。
## 现在它是地图文件（maps/*.tres）里的一个子资源：**每张图一份**，想怎么调就怎么调。
##
## 单位全是米；各项在 TerrainField.base_height() 里怎么用：
##   cliff_*      外侧崖壁：离路 cliff_start 处起坡，cliff_end 处爬到 cliff_height 高
##   ridge_*      远处山脊：离路 ridge_start 处开始抬，ridge_end 处抬满 ridge_height
##   infield_*    内场下沉：环线内侧缓缓沉 infield_drop
##   noise_fade_* 自然噪声的淡出区间（近路处噪声淡掉，路肩才是干净的切坡）
##
## 默认值 = 上一版全体共用的那套，改它等于改「没单独调过的地图」。
## 单独调过的地图在 .tres 里显式写着自己那份值，不受这里的默认值影响。

@export var cliff_start := 20.0        ## 离路中心多远开始起坡（路面半宽 4 + 过渡带 15 = 19）
@export var cliff_end := 62.0          ## 到多远爬到崖顶
@export var cliff_height := 13.0       ## 崖顶比路面高多少（米）
@export var ridge_start := 150.0       ## 远处山脊从离路多远开始抬（米）
@export var ridge_end := 330.0         ## 到多远抬满（米）
@export var ridge_height := 26.0       ## 远处山脊比路面高多少（米）
@export var infield_start := 18.0      ## 内场从离路多远开始下沉（米）
@export var infield_end := 90.0        ## 到多远沉满（米）
@export var infield_drop := 4.0        ## 内场比路面低多少（米）
@export var noise_fade_start := 15.0   ## 离路多远开始叠自然噪声（过渡带末端）
@export var noise_fade_end := 60.0     ## 到多远叠满（米）
