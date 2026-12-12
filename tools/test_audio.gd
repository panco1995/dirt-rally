extends SceneTree
## 音效层量化验收：素材加载 / 循环点 + 引擎交叉淡化 + 音量映射曲线 + 实车侧滑角 / 撞击检测。
## 用 --fixed-fps 60 运行，保证每次结果完全一致。
##
## 验收口径：
##   1. 素材：五个音频文件都载得进来；三个循环素材的 loop_mode / loop_begin / loop_end
##      跟 `.import` 里写的一致（循环点错了不会报错，只会每圈「哒」一声）
##   2. 引擎交叉淡化（纯函数）：低转纯怠速层、高转纯高转层；两层等功率；
##      基频随转速单调上升；两层的 pitch_scale 都不超过 4 倍
##   3. 静态映射：侧滑角 → 胎噪音量 必须命中 0°/-60dB、8°/-20dB、30°/-13dB
##   4. **音频设置**：音量 → 分贝的映射、写盘、每一档真的落到播放器上
##   5. 实车：直行时侧滑角 < 3°（胎噪静音），手刹甩尾时侧滑角 > 20°（胎噪 ≥ -20dB）
##   6. **胎噪不能盖住引擎**：满油门甩尾时胎噪必须比引擎低 3 dB 以上
##   7. 撞击：撞墙必须触发 impact 信号、强度 > 0.3、且撞击音真的播了
##
## 退出码：失败时 quit(1)，CI 靠它判红（Godot 的 quit() 默认返回 0）。
## 音效层的故障是「静默」的 —— 循环点错了、映射曲线错了、撞击音不播，游戏不会报错，
## 只有玩家听出来。这类东西必须靠门禁拦，不能靠人耳。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_audio.gd

const PASS := "  ✓"
const FAIL := "  ✗"

const F_DRIFT_START := 230    ## 开始手刹甩尾的帧
const F_DRIFT_END := 350      ## 结束甩尾的帧
const F_WALL_START := 360     ## 开始撞墙的帧
const F_WALL_END := 700       ## 撞墙测试结束帧

## 循环素材的期望循环点（样本数）—— 跟 `.import` 里的 edit/loop_begin / loop_end 一致。
## 这三个点是离线量出来的：找文件里波形最像的两处（归一化互相关），
## 跳变都远小于文件自身的相邻样本差，循环时听不到「哒」。
const LOOP_POINTS := {
	"idle": [6100, 71460],     # idle_loop_01：相关 0.9994，跳变 0.0053（相邻差 99 分位 0.069）
	"rev": [11900, 76720],     # idle_loop_02：相关 0.9999，跳变 0.0001
	"skid": [11096, 37244],    # tire_skid_01：相关 0.599，跳变 0.0129（相邻差 99 分位 0.171）
}

var _frame := 0
var _car: RallyCar
var _fx: AudioFx
var _eng: EngineAudio
var _hits: Array = []
var _straight_slip := 0.0
var _straight_slip_n := 0
var _straight_skid_db := -60.0
var _drift_slip := 0.0
var _drift_skid_db := -60.0
var _drift_over := -99.0        ## 甩尾时「胎噪 - 引擎」的最大值（>0 = 胎噪盖住引擎）
var _drift_over_skid := 0.0
var _drift_over_eng := 0.0
var _drift_over_speed := 0.0
var _failures := 0


func _initialize() -> void:
	# ---- 素材 ----
	print("=== 1. 素材 ===")
	_check_stream("怠速层", EngineAudio.IDLE_TEX)
	_check_stream("高转层", EngineAudio.REV_TEX)
	_check_stream("胎噪", AudioFx.SKID_TEX)
	_check_stream("撞击", AudioFx.IMPACT_TEX)
	_check_stream("过门", AudioFx.GATE_TEX)
	_check_loop("怠速层", EngineAudio.IDLE_TEX, LOOP_POINTS["idle"])
	_check_loop("高转层", EngineAudio.REV_TEX, LOOP_POINTS["rev"])
	_check_loop("胎噪", AudioFx.SKID_TEX, LOOP_POINTS["skid"])

	# ---- 菜单 / 比赛事件的素材 ----
	# 这些是「一次性音效」，靠 SfxPool 的池子放。素材路径写错 = 一点声音都没有，
	# 所以逐个确认能载进来。
	var ui_missing: Array = []
	for p in [SfxPool.CLICK, SfxPool.PAGE_IN, SfxPool.PAGE_OUT, SfxPool.CONFIRM,
			SfxPool.CANCEL, SfxPool.TOGGLE, SfxPool.ERROR, SfxPool.COUNT_3,
			SfxPool.COUNT_2, SfxPool.COUNT_1, SfxPool.GO, SfxPool.GO_WHOOSH,
			SfxPool.LAP, SfxPool.BEST, SfxPool.FINISH, SfxPool.GEAR_SHIFT,
			SfxPool.BLOWOFF, SfxPool.START_UP, SfxPool.SHUT_OFF, SfxPool.FLIP,
			SfxPool.RESET, SfxPool.HORN, SfxPool.LIGHT_SWITCH]:
		if load(p) as AudioStreamWAV == null:
			ui_missing.append(str(p).get_file())
	_check(ui_missing.is_empty(), "菜单与比赛事件的 23 个素材都载得进来%s" % (
		"" if ui_missing.is_empty() else "（缺 %s）" % ", ".join(ui_missing)))

	# ---- 背景音乐 ----
	var bgm_missing: Array = []
	for p in [BgmPlayer.MENU_TRACK] + BgmPlayer.RACE_TRACKS:
		if load(p) as AudioStream == null:
			bgm_missing.append(str(p).get_file())
	_check(bgm_missing.is_empty(), "4 首 BGM 都载得进来%s" % (
		"" if bgm_missing.is_empty() else "（缺 %s）" % ", ".join(bgm_missing)))
	# 换歌不能接着重复同一首
	var repeat := 0
	var n := BgmPlayer.RACE_TRACKS.size()
	for cur in range(n):
		for i in 30:
			if BgmPlayer.pick_next_index(cur, n) == cur:
				repeat += 1
	_check(n >= 2, "比赛 BGM 有 %d 首（至少两首才谈得上不重复）" % n)
	_check(repeat == 0, "BGM 换歌不会接着重复同一首（90 次抽样里重复 %d 次）" % repeat)

	# 音效池真的能放出声：放一个音，看有没有播放器在响
	var pool := SfxPool.new()
	pool.name = "SfxPoolProbe"
	root.add_child(pool)
	# 节点加进树之后 _ready 才会跑、播放器才会建出来 —— 而 _initialize 阶段
	# 树还没开跑，所以得先过一帧
	await process_frame
	pool.play_role("click")
	# click 只有 0.03 s，等两帧它早播完了 —— 这里查的是「播放器拿到了流、音量档位对不对」，
	# 真正「有没有响」交给下面倒计时那一条（那个音 0.09 s，够看完两帧）
	var probe_ok := pool.sfx_count() == 1
	var probe_stream := false
	for p2 in pool.get_children():
		if p2 is AudioStreamPlayer and (p2 as AudioStreamPlayer).stream != null \
				and is_equal_approx((p2 as AudioStreamPlayer).volume_db, -10.0):
			probe_stream = true
	_check(probe_ok and probe_stream, "音效池放得出声（click：播放器拿到了流、音量档位 -10 dB）")
	pool.queue_free()

	# ---- 倒计时的第一声真的响吗 ----
	# 接线漏了就是「倒计时一声不吭」—— 游戏不会报错，只有玩家觉得闷。
	var cd_race := RaceManager.new()
	cd_race.name = "CountdownProbe"
	cd_race.state = RaceManager.State.COUNTDOWN
	cd_race.countdown_value = 3.0
	root.add_child(cd_race)
	var cd_hud := RaceHUD.new()
	cd_hud.name = "CountdownHud"
	cd_hud.race = cd_race
	root.add_child(cd_hud)
	await process_frame
	await process_frame
	var cd_playing := false
	for c in cd_hud.get_children():
		if c is SfxPool:
			for p3 in c.get_children():
				if p3 is AudioStreamPlayer and (p3 as AudioStreamPlayer).playing:
					cd_playing = true
	_check(cd_playing, "倒计时 3 这一声真的响了")
	cd_hud.queue_free()
	cd_race.queue_free()

	# ---- 引擎交叉淡化 ----
	print("")
	print("=== 2. 引擎交叉淡化 ===")
	_check(EngineAudio.rev_ratio(EngineAudio.PITCH_MIN) == 0.0,
		"最低转速只放怠速层（高转层权重 %.2f，期望 0）" % EngineAudio.rev_ratio(EngineAudio.PITCH_MIN))
	_check(EngineAudio.rev_ratio(EngineAudio.PITCH_MAX) == 1.0,
		"最高转速只放高转层（高转层权重 %.2f，期望 1）" % EngineAudio.rev_ratio(EngineAudio.PITCH_MAX))
	_check(is_equal_approx(EngineAudio.fundamental_for(EngineAudio.PITCH_MIN), EngineAudio.F_MIN)
			and is_equal_approx(EngineAudio.fundamental_for(EngineAudio.PITCH_MAX), EngineAudio.F_MAX),
		"基频范围 %.0f ~ %.0f Hz" % [
			EngineAudio.fundamental_for(EngineAudio.PITCH_MIN),
			EngineAudio.fundamental_for(EngineAudio.PITCH_MAX)])
	var eq_ok := true
	var mono_ok := true
	var prev_f := 0.0
	for i in 21:
		var p := lerpf(EngineAudio.PITCH_MIN, EngineAudio.PITCH_MAX, float(i) / 20.0)
		var r := EngineAudio.rev_ratio(p)
		var il := EngineAudio.idle_ratio(p)
		if absf(r * r + il * il - 1.0) > 0.0001:
			eq_ok = false
		var f := EngineAudio.fundamental_for(p)
		if f < prev_f - 0.0001:
			mono_ok = false
		prev_f = f
	_check(eq_ok, "两层等功率（怠速² + 高转² = 1），过渡区总音量不塌")
	_check(mono_ok, "基频随转速单调上升")
	var idle_max := EngineAudio.F_MAX / EngineAudio.IDLE_F0
	var rev_max := EngineAudio.F_MAX / EngineAudio.REV_F0
	_check(idle_max <= 4.0 and rev_max <= 4.0,
		"两层 pitch_scale 最高 %.2f / %.2f 倍（期望 ≤ 4，再高素材就失真了）" % [idle_max, rev_max])

	# ---- 静态映射断言 ----
	print("")
	print("=== 3. 音量映射曲线 ===")
	_check(AudioFx.slip_db_for(0.0) == -60.0, "侧滑 0°  → %6.1f dB (期望 -60)" % AudioFx.slip_db_for(0.0))
	_check(AudioFx.slip_db_for(2.0) == -60.0, "侧滑 2°  → %6.1f dB (期望 -60)" % AudioFx.slip_db_for(2.0))
	_check(AudioFx.slip_db_for(8.0) == -20.0, "侧滑 8°  → %6.1f dB (期望 -20)" % AudioFx.slip_db_for(8.0))
	_check(AudioFx.slip_db_for(30.0) == -13.0, "侧滑 30° → %6.1f dB (期望 -13)" % AudioFx.slip_db_for(30.0))
	_check(AudioFx.slip_db_for(60.0) == -13.0, "侧滑 60° → %6.1f dB (期望 -13，饱和，不能比引擎还响)" % AudioFx.slip_db_for(60.0))
	_check(AudioFx.impact_db_for(0.0) == -18.0 and AudioFx.impact_db_for(1.0) == 0.0,
		"撞击强度 0 → %.1f dB / 1 → %.1f dB" % [AudioFx.impact_db_for(0.0), AudioFx.impact_db_for(1.0)])

	# ---- 甩尾胎噪也不能盖住引擎 ----
	# 胎噪是最响的一层：满油门甩尾时引擎 -8~-10 dB，早先胎噪是 -6 dB ——
	# 比引擎还响 3.8 dB，而且它的高频把 800 Hz 以上全糊死。
	# 判据：满油门甩尾时胎噪必须比引擎低 3 dB 以上。
	var skid_worst := 99.0
	var skid_ok := true
	for s in [10.0, 20.0, 30.0]:
		var eng2 := EngineAudio.db_for(s, 1.0)
		var skid := AudioFx.skid_db_with_duck(60.0, s, 1.0)
		var gap2 := eng2 - skid
		if gap2 < skid_worst:
			skid_worst = gap2
		if gap2 < 3.0:
			skid_ok = false
	_check(skid_ok, "满油门甩尾时胎噪比引擎低 ≥ 3 dB（实测最小 %.1f dB）" % skid_worst)

	# ---- 场地 ----
	var ground := StaticBody3D.new()
	var gcs := CollisionShape3D.new()
	var gbox := BoxShape3D.new()
	gbox.size = Vector3(1200.0, 4.0, 1200.0)
	gcs.shape = gbox
	gcs.position = Vector3(0, -2.0, 0)
	ground.add_child(gcs)
	root.add_child(ground)

	# 撞墙用的障碍物
	var wall := StaticBody3D.new()
	var wcs := CollisionShape3D.new()
	var wbox := BoxShape3D.new()
	wbox.size = Vector3(40.0, 4.0, 1.0)
	wcs.shape = wbox
	wcs.position = Vector3(0, 1.0, -40.0)
	wall.add_child(wcs)
	root.add_child(wall)

	var lib := MaterialLib.new(20260901)
	_car = CarFactory.build_default(lib, "A")
	_car.place_on_ground(Vector3.ZERO, 0.0, PI)   # 朝 +Z，甩尾段不会撞到后方的墙
	root.add_child(_car)

	_fx = AudioFx.new()
	_fx.name = "AudioFx"
	root.add_child(_fx)
	_fx.setup(_car)

	_eng = EngineAudio.new()
	_eng.name = "EngineAudio"
	root.add_child(_eng)

	# 主场景里的接法：撞击信号 → 撞击音
	_car.impact.connect(_on_impact)
	_car.impact.connect(_fx.play_impact)

	# ---- 音频设置 ----
	await _check_audio_settings()

	print("")
	print("=== 5~7. 实车行为 ===")


## 音频设置的门禁。
##
## 这些东西坏掉的时候游戏**一声不吭**：菜单里滑条拖到底了，
## 游戏里的引擎还是那么响；或者改完的音量下次启动又变回去。
## 玩家只会当成「这设置没用」，所以必须靠门禁拦。
##
## 量播放器用**差值法**：同一个播放器把某一档从 100% 调到 50%，
## 音量应该正好低 12 dB。差值法不用跟混音基准纠缠 ——
## 绝对值要算引擎的 TRIM / 胎噪的让路，差值只测「设置 → 声音」这一段。
##
## ⚠️ 这里会写玩家的 settings.cfg（改音量 → 读回 → 改回去）。
## 中途崩了的话玩家的音量会留在测试值上，下次进游戏再调回来就行。
func _check_audio_settings() -> void:
	print("")
	print("=== 4. 音频设置 ===")
	# 快照：门禁不能把玩家自己设的音量留在别处
	var saved := AudioSettings.values()

	# ---- 音量 → 分贝 ----
	_check(is_equal_approx(AudioSettings.db_of(1.0), 0.0),
		"音量 100%% → %.2f dB（期望 0：默认值不能改原来的混音）" % AudioSettings.db_of(1.0))
	_check(is_equal_approx(AudioSettings.db_of(0.5), -12.0412),
		"音量 50%% → %.2f dB（期望 -12.04，v² 曲线）" % AudioSettings.db_of(0.5))
	_check(AudioSettings.db_of(0.0) <= -60.0,
		"音量 0%% → %.1f dB（静默档，不是 -inf）" % AudioSettings.db_of(0.0))

	# ---- 写盘 / 读回 ----
	AudioSettings.set_value(AudioSettings.Cat.MUSIC, 0.5)
	var on_disk := float(GameSettings.load_config().get_value("audio", "music", -1.0))
	_check(is_equal_approx(on_disk, 0.5),
		"改音量会写盘（盘上 music = %.2f）" % on_disk)
	_check(is_equal_approx(AudioSettings.value_of(AudioSettings.Cat.MUSIC), 0.5),
		"内存缓存跟着更新（音频节点每帧读的是它）")

	# ---- 总音量加到每个分项上 ----
	AudioSettings.set_value(AudioSettings.Cat.MASTER, 0.5)
	var both := AudioSettings.total_db(AudioSettings.Cat.MUSIC)
	_check(is_equal_approx(both, AudioSettings.db_of(0.5) * 2.0),
		"总音量会加到每个分项上（总音量 50%% + 音乐 50%% = %.2f dB）" % both)
	AudioSettings.set_value(AudioSettings.Cat.MASTER, 1.0)

	# ---- 音效池：分项落到播放器上 ----
	AudioSettings.set_value(AudioSettings.Cat.SFX, 1.0)
	var pool_a := SfxPool.new()
	pool_a.name = "SfxProbeA"
	root.add_child(pool_a)
	await process_frame
	pool_a.play(SfxPool.CLICK, -10.0)
	var sfx_hi := _pool_volume(pool_a)
	AudioSettings.set_value(AudioSettings.Cat.SFX, 0.5)
	var pool_b := SfxPool.new()
	pool_b.name = "SfxProbeB"
	root.add_child(pool_b)
	await process_frame
	pool_b.play(SfxPool.CLICK, -10.0)
	var sfx_lo := _pool_volume(pool_b)
	_check(absf((sfx_lo - sfx_hi) - (-12.0412)) < 0.05,
		"音效池的音量跟着「音效」这一档走（100%% %.2f dB → 50%% %.2f dB，差 %.2f dB）"
			% [sfx_hi, sfx_lo, sfx_lo - sfx_hi])
	pool_a.queue_free()
	pool_b.queue_free()

	# ---- 同一个池子换个类别，音量跟着换 ----
	AudioSettings.set_value(AudioSettings.Cat.VEHICLE, 0.5)
	var pool_c := SfxPool.new()
	pool_c.name = "SfxProbeC"
	pool_c.category = AudioSettings.Cat.VEHICLE
	root.add_child(pool_c)
	await process_frame
	pool_c.play(SfxPool.CLICK, -10.0)
	var veh := _pool_volume(pool_c)
	AudioSettings.set_value(AudioSettings.Cat.VEHICLE, 1.0)
	var pool_d := SfxPool.new()
	pool_d.name = "SfxProbeD"
	pool_d.category = AudioSettings.Cat.VEHICLE
	root.add_child(pool_d)
	await process_frame
	pool_d.play(SfxPool.CLICK, -10.0)
	var veh_hi := _pool_volume(pool_d)
	_check(absf((veh - veh_hi) - (-12.0412)) < 0.05,
		"车辆那一档只影响车辆的声音（100%% %.2f dB → 50%% %.2f dB，差 %.2f dB）"
			% [veh_hi, veh, veh - veh_hi])
	pool_c.queue_free()
	pool_d.queue_free()

	# ---- BGM：音乐这一档落到播放器上 ----
	var bgm := BgmPlayer.new()
	bgm.name = "BgmProbe"
	root.add_child(bgm)
	await process_frame
	AudioSettings.set_value(AudioSettings.Cat.MUSIC, 1.0)
	bgm.play_menu()
	for i in 240:
		bgm._process(1.0 / 60.0)
	var bgm_hi := bgm._player.volume_db
	AudioSettings.set_value(AudioSettings.Cat.MUSIC, 0.5)
	for i in 240:
		bgm._process(1.0 / 60.0)
	var bgm_lo := bgm._player.volume_db
	_check(absf((bgm_lo - bgm_hi) - (-12.0412)) < 0.05,
		"BGM 的音量跟着「音乐」这一档走（100%% %.2f dB → 50%% %.2f dB，差 %.2f dB）"
			% [bgm_hi, bgm_lo, bgm_lo - bgm_hi])

	# ---- 引擎：引擎这一档落到播放器上 ----
	AudioSettings.set_value(AudioSettings.Cat.ENGINE, 1.0)
	for i in 240:
		_eng._process(1.0 / 60.0)
	var eng_hi := _eng._idle.volume_db
	AudioSettings.set_value(AudioSettings.Cat.ENGINE, 0.5)
	for i in 240:
		_eng._process(1.0 / 60.0)
	var eng_lo := _eng._idle.volume_db
	_check(absf((eng_lo - eng_hi) - (-12.0412)) < 0.05,
		"引擎的音量跟着「引擎」这一档走（100%% %.2f dB → 50%% %.2f dB，差 %.2f dB）"
			% [eng_hi, eng_lo, eng_lo - eng_hi])

	# ---- 胎噪 / 过门：车辆这一档落到播放器上 ----
	AudioSettings.set_value(AudioSettings.Cat.VEHICLE, 1.0)
	for i in 240:
		_fx._process(1.0 / 60.0)
	var skid_hi := _fx._skid.volume_db - _fx._cur_skid_db
	var gate_hi := _fx._gate.volume_db
	AudioSettings.set_value(AudioSettings.Cat.VEHICLE, 0.5)
	for i in 240:
		_fx._process(1.0 / 60.0)
	var skid_lo := _fx._skid.volume_db - _fx._cur_skid_db
	var gate_lo := _fx._gate.volume_db
	_check(absf((skid_lo - skid_hi) - (-12.0412)) < 0.05,
		"胎噪跟着「车辆」这一档走（100%% %.2f dB → 50%% %.2f dB，差 %.2f dB）"
			% [skid_hi, skid_lo, skid_lo - skid_hi])
	_check(absf((gate_lo - gate_hi) - (-12.0412)) < 0.05,
		"过门音跟着「车辆」这一档走（100%% %.2f dB → 50%% %.2f dB，差 %.2f dB）"
			% [gate_hi, gate_lo, gate_lo - gate_hi])

	# ---- 恢复默认 ----
	AudioSettings.reset_all()
	var all_one := true
	for v in AudioSettings.values():
		if not is_equal_approx(float(v), 1.0):
			all_one = false
	_check(all_one, "「恢复默认」把五项全回 100%")

	# ---- 还原玩家自己的设置 ----
	for i in AudioSettings.count():
		AudioSettings.set_value(i, float(saved[i]))
	bgm.queue_free()


## 池子里刚放的那个音的音量。
##
## 只在**新建的池子**上用：池子里的播放器轮着用，
## 放过几次之后好几个播放器都留着流，就分不清哪个是刚放的了。
func _pool_volume(pool: SfxPool) -> float:
	for p in pool.get_children():
		if p is AudioStreamPlayer and (p as AudioStreamPlayer).stream != null:
			return (p as AudioStreamPlayer).volume_db
	return -999.0


func _check_stream(label: String, path: String) -> void:
	var s := load(path) as AudioStreamWAV
	_check(s != null and s.get_length() > 0.05,
		"%s 载得进来（%s，%.2f s）" % [label, path.get_file(), s.get_length() if s != null else 0.0])


## 某个输入动作绑着的物理键码
func _action_keys(action: String) -> Array:
	var out: Array = []
	if not InputMap.has_action(action):
		return out
	for e in InputMap.action_get_events(action):
		if e is InputEventKey:
			out.append((e as InputEventKey).physical_keycode)
	return out


func _check_loop(label: String, path: String, want: Array) -> void:
	var s := load(path) as AudioStreamWAV
	if s == null:
		_check(false, "%s 载不进来，没法验循环点" % label)
		return
	_check(s.loop_mode == AudioStreamWAV.LOOP_FORWARD
			and s.loop_begin == int(want[0]) and s.loop_end == int(want[1]),
		"%s 循环 %d~%d（期望 %d~%d，Forward）" % [
			label, s.loop_begin, s.loop_end, int(want[0]), int(want[1])])


func _check(ok: bool, msg: String) -> void:
	if ok:
		print(PASS + " " + msg)
	else:
		_failures += 1
		print(FAIL + " " + msg)


func _on_impact(strength: float) -> void:
	_hits.append(strength)


## yaw=0 朝 -Z（撞墙方向），yaw=PI 朝 +Z（甩尾方向，与墙错开）
func _reset_car(yaw: float = 0.0) -> void:
	_car.reset_to(Vector3.ZERO, yaw)
	_car.throttle_input = 0.0
	_car.brake_input = 0.0
	_car.steering_input = 0.0
	_car.handbrake_input = 0.0


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame < 5:
		return false
	if _frame > 4000:
		print("[警告] 帧数超限")
		_report()
		return true

	_fx.update_vehicle(_car)

	if _frame < F_DRIFT_START:
		# 阶段一：直线全油门，测侧滑角应为 0
		_car.throttle_input = 1.0
		if _frame > 120:
			_straight_slip += _car.slip_angle
			_straight_slip_n += 1
			_straight_skid_db = maxf(_straight_skid_db, _fx.skid_db())
	elif _frame < F_DRIFT_END:
		# 阶段二：手刹甩尾（此时车速已到 ~20 m/s）
		_car.throttle_input = 0.45
		_car.steering_input = 1.0
		_car.handbrake_input = 1.0
		if _frame > F_DRIFT_START + 20:
			_drift_slip = maxf(_drift_slip, _car.slip_angle)
			_drift_skid_db = maxf(_drift_skid_db, _fx.skid_db())
			# 同一帧的引擎音量：胎噪到底有没有盖住引擎，就看这两个数
			var eng_db := EngineAudio.db_for(_car.speed, _car.throttle_input)
			var over := _fx.skid_db() - eng_db
			if over > _drift_over:
				_drift_over = over
				_drift_over_skid = _fx.skid_db()
				_drift_over_eng = eng_db
				_drift_over_speed = _car.speed
	elif _frame < F_WALL_START:
		# 阶段三：复位到朝 -Z，准备撞墙
		_reset_car(0.0)
	else:
		# 阶段四：全油门撞墙
		_car.throttle_input = 1.0
		if _frame > F_WALL_END - 60:
			_report()
			return true
	return false


func _report() -> void:
	print("")
	# --- 引擎两层：真的在播，而且转速变了之后哪层在响、pitch 跟不跟 ---
	# 纯函数那几条只验了算式；这里验接线 —— 素材载不进来、播放器没起来、
	# 两层的 pitch / 音量接反了，都是「不报错但没声音」的那种错。
	var eng_ready := _eng._idle != null and _eng._rev != null
	_check(eng_ready and _eng._idle.playing and _eng._rev.playing, "引擎两层都在播")
	if eng_ready:
		_eng.update_engine(0.0, 0.0, 1)        # 1 挡怠速
		for i in 90:
			_eng._process(1.0 / 60.0)
		var low_idle := _eng._idle.volume_db
		var low_rev := _eng._rev.volume_db
		var low_pitch := _eng._idle.pitch_scale
		_eng.update_engine(45.0, 1.0, 6)       # 6 挡满油门
		for i in 90:
			_eng._process(1.0 / 60.0)
		var high_idle := _eng._idle.volume_db
		var high_rev := _eng._rev.volume_db
		var high_pitch := _eng._idle.pitch_scale
		_check(low_idle > low_rev + 20.0, "低转时怠速层主导（怠速 %.1f dB / 高转 %.1f dB）" % [low_idle, low_rev])
		_check(high_rev > high_idle + 20.0, "高转时高转层主导（怠速 %.1f dB / 高转 %.1f dB）" % [high_idle, high_rev])
		_check(high_pitch > low_pitch * 1.5, "转速上去 pitch 跟着涨（%.2f → %.2f 倍）" % [low_pitch, high_pitch])
	# --- 直行 ---
	var avg_slip := _straight_slip / maxf(float(_straight_slip_n), 1.0)
	_check(avg_slip < 3.0, "直行侧滑角 平均 %.2f° (期望 < 3°)" % avg_slip)
	_check(_straight_skid_db <= -55.0, "直行时胎噪保持静音 %.1f dB (期望 ≤ -55)" % _straight_skid_db)
	# --- 甩尾 ---
	_check(_drift_slip > 20.0, "手刹甩尾侧滑角 %.1f° (期望 > 20°)" % _drift_slip)
	_check(_drift_skid_db >= -20.0, "甩尾时胎噪实际音量 %.1f dB (期望 ≥ -20)" % _drift_skid_db)
	_check(AudioFx.slip_db_for(_drift_slip) >= -13.0, "按映射 %.1f° → %.1f dB (期望 ≥ -13，天花板不能高过引擎)" % [
		_drift_slip, AudioFx.slip_db_for(_drift_slip)])
	# 甩尾全程胎噪都不能盖住引擎（半油门甩尾时引擎最弱，是最危险的一档）
	_check(_drift_over <= 0.0, "甩尾全程胎噪没盖住引擎（最差一帧：胎噪 %.1f dB vs 引擎 %.1f dB，车速 %.1f m/s，差 %+.1f dB）" % [
		_drift_over_skid, _drift_over_eng, _drift_over_speed, _drift_over])
	# --- 车灯 ---
	# 手动切灯（H 键）要用「现在是开着吗」这个查询，开关状态得对得上
	_car.set_headlights(true)
	var light_on := _car.headlights_on()
	_car.set_headlights(false)
	var light_off := not _car.headlights_on()
	_check(light_on and light_off, "车灯能开关（开 → 关 → 状态对得上）")

	# --- 换挡 / 收油泄压 ---
	# 直线全油门那段这台车挂着一挡跑完全程（12 m/s 还升不上去），
	# 所以直接拨挡位、踩放踏板来验接线 —— 声音该在「状态变化的那一刻」响。
	_car.current_gear = 2
	_fx.update_vehicle(_car)
	var shifts_before := _fx.shift_count()
	_car.current_gear = 3
	_fx.update_vehicle(_car)
	_check(_fx.shift_count() == shifts_before + 1, "挡位一变，换挡音就响（2 → 3 挡）")
	var blow_before := _fx.blowoff_count()
	_car.throttle_input = 1.0
	_fx.update_vehicle(_car)
	_car.throttle_input = 0.0
	_fx.update_vehicle(_car)
	_check(_fx.blowoff_count() == blow_before + 1, "松开油门，泄压音就响")
	# 喇叭 / 车灯的按键注册：写错了玩家按了没反应，这种错只有门禁能拦
	var horn_keys := _action_keys("horn")
	var light_keys := _action_keys("headlights")
	_check(KEY_G in horn_keys, "喇叭默认键是 G（实际 %s）" % str(horn_keys))
	_check(KEY_H in light_keys, "车灯默认键是 H（实际 %s）" % str(light_keys))

	# --- 撞击 ---
	var max_hit := 0.0
	for h in _hits:
		max_hit = maxf(max_hit, float(h))
	_check(_hits.size() > 0, "撞墙触发了 %d 次 impact 信号" % _hits.size())
	_check(max_hit > 0.3, "撞击强度 %.2f (期望 > 0.3)" % max_hit)
	_check(_fx.impact_count() > 0, "撞击音播放了 %d 次" % _fx.impact_count())

	print("")
	if _failures == 0:
		print(">>> 全部通过")
	else:
		print(">>> %d 项未通过" % _failures)
	# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
	quit(0 if _failures == 0 else 1)
