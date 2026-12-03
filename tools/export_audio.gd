extends SceneTree
## 导出程序合成的音效为 .wav，方便试听 / 用外部工具分析。
## 运行: godot --headless --path . -s res://tools/export_audio.gd
## 输出: user:// 目录下（引擎按平台解析的用户数据目录），脚本会打印绝对路径。
##
## 原来写死的是 /tmp/ —— 那是 macOS 的路径，Windows 上会直接「打开失败」，
## 而且退出码还是 0（CI 上不会红，只能本地发现这个脚本是坏的）。
## user:// 各平台位置：
##   Windows  %APPDATA%\Godot\app_userdata\<项目名>\
##   macOS    ~/Library/Application Support/Godot/app_userdata/<项目名>/

const OUT_DIR := "user://"


func _initialize() -> void:
	var fx := AudioFx.new()
	root.add_child(fx)
	await process_frame

	_export("sfx_skid.wav", fx._build_skid_loop())
	_export("sfx_gravel.wav", fx._build_gravel_loop())
	_export("sfx_impact.wav", fx._build_impact_sound())

	# 引擎声也导出来：路面音和引擎音要分开听、一起听才知道有没有叠在一起
	var eng := EngineAudio.new()
	root.add_child(eng)
	await process_frame
	_export("sfx_engine.wav", eng._build_engine_loop())
	quit()


func _export(file_name: String, stream: AudioStreamWAV) -> void:
	var data: PackedByteArray = stream.data
	var frames := data.size() / 2
	var peak := 0
	var sum_sq := 0.0
	for i in frames:
		# PackedByteArray 没有 decode_s16，用移位手动取有符号 16 位
		var raw := (data[i * 2 + 1] << 8) | data[i * 2]
		if raw >= 32768:
			raw -= 65536
		peak = maxi(peak, absi(raw))
		sum_sq += float(raw * raw)
	var rms := sqrt(sum_sq / maxf(float(frames), 1.0))
	var path := OUT_DIR + file_name
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		print("  打开失败: " + path)
		return
	var rate := stream.mix_rate
	var byte_rate := rate * 2
	f.store_buffer(("RIFF").to_ascii_buffer())
	f.store_32(data.size() + 36)
	f.store_buffer(("WAVEfmt ").to_ascii_buffer())
	f.store_32(16)
	f.store_16(1)            # PCM
	f.store_16(1)            # 单声道
	f.store_32(rate)
	f.store_32(byte_rate)
	f.store_16(2)            # 块对齐
	f.store_16(16)           # 位深
	f.store_buffer(("data").to_ascii_buffer())
	f.store_32(data.size())
	f.store_buffer(data)
	f.close()
	print("  %-18s %5d 帧 (%.2f s)  峰值 %5d (%.1f%%)  RMS %6.1f (%.1f%%)  → %s" % [
		file_name, frames, float(frames) / float(rate),
		peak, float(peak) / 32767.0 * 100.0,
		rms, rms / 32767.0 * 100.0, ProjectSettings.globalize_path(path)])
