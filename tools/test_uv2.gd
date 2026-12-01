extends SceneTree
## 诊断地形网格的 UV2（到赛道距离）通道是否真的写进去了。

var field: TerrainField
var path: TrackPath


func _initialize() -> void:
	field = TerrainField.new(20260901)
	path = TrackPath.generate(field, 20260901, 420, 95.0)
	var world: Dictionary = WorldGen.build_terrain(field, path, MaterialLib.new(20260901), 320.0)
	var mesh: ArrayMesh = world["mesh"]

	print("=== 地形网格 UV2 通道诊断 ===")
	print("surface 数: %d" % mesh.get_surface_count())
	var arrays := mesh.surface_get_arrays(0)
	print("arrays 长度: %d (ARRAY_MAX=%d)" % [arrays.size(), Mesh.ARRAY_MAX])

	var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
	print("UV2 数组长度: %d  (顶点数应为 %d)" % [uv2.size(), (321 * 321)])

	var mn := 1e9
	var mx := -1e9
	var zero := 0
	var sum := 0.0
	for v in uv2:
		mn = minf(mn, v.x)
		mx = maxf(mx, v.x)
		sum += v.x
		if v.x <= 0.0001:
			zero += 1
	print("UV2.x  min=%.3f  max=%.3f  mean=%.3f" % [mn, mx, sum / float(maxi(uv2.size(), 1))])
	print("UV2.x == 0 的顶点数: %d (%.1f%%)" % [zero, 100.0 * float(zero) / float(maxi(uv2.size(), 1))])

	# 沿一条垂直赛道方向的线取样
	print("")
	print("=== 垂直中心线取样（应当随距离单调增大）===")
	var idx := 200
	var p := path.points[idx]
	var tan := path.tangent_at(idx)
	var right := tan.cross(Vector3.UP).normalized()
	var res := 321
	var half := 160.0
	for step in 14:
		var off := float(step) * 1.0
		var q := p + right * off
		var i := clampi(int(q.x + half), 0, res - 1)
		var j := clampi(int(q.z + half), 0, res - 1)
		print("  偏移 %4.1f m  ->  顶点 UV2.x = %8.3f" % [off, uv2[j * res + i].x])

	# 材质与 shader 检查
	print("")
	var mat := mesh.surface_get_material(0)
	print("材质类型: %s" % mat.get_class())
	if mat is ShaderMaterial:
		var sm := mat as ShaderMaterial
		print("shader: %s" % sm.shader.resource_path)
		print("参数 road_half_width = %s" % str(sm.get_shader_parameter("road_half_width")))
		print("参数 shoulder_color = %s" % str(sm.get_shader_parameter("shoulder_color")))
	quit()
