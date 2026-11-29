extends SceneTree
## v0.56.0：接触弦（共弦膜）参数纹理诊断。
##
## 用户报告（`celllabshot/BUG00001.png`）：细胞被切成透镜/叶子形，平切边朝向**远离邻居的一侧**，
## 两细胞之间反而露出一条「眼睛」形的双弧。
##
## 本探针不依赖 GPU：直接把 `CellRenderCache.rebuild(build_geometry=false)` 产出的
## `cell_params` 里 texel 4..7（接触弦槽位）解出来，逐条对照 GDScript `CellContactChords.circle_chord`。
##
## 判据：
##   1. 双细胞（中心距 1.2r）—— 每侧恰好 1 条弦，端点必须落在「朝邻居一侧」，
##      即弦中点沿 (邻居−自己) 方向、距中心 = (s²−r1²+r0²)/(2s)，且 |a|≈|b|≈1（半径归一）。
##   2. 七细胞六角簇 —— 中心细胞 6 个邻居全部落在接触距离内，弦槽位必须能装下 6 条**互不相同**的弦。
##   3. 相邻两条弦不能互相覆盖（旧实现每 texel 塞 2 条，后写的把先写的整条冲掉）。
##
## 用法：console.exe --headless --path <proj> --script res://tools/ContactChordProbe.gd

const CELL_ARRAY_SCRIPT: Script = preload("res://scripts/core/data/CellArray.gd")
const CHORDS: Script = preload("res://scripts/rendering/CellContactChords.gd")

const RADIUS: float = 7.0
## 必须与 shader / CellShaderLayer / cell_render_cache.cpp 一致。
const PARAM_TEXELS: int = 32
const CHORD_TEXEL_FIRST: int = 4
const CHORD_TEXEL_LAST: int = 15

var failures: int = 0
var checks: int = 0

func _initialize() -> void:
	if not ClassDB.class_exists("CellRenderCache"):
		print("CONTACT_CHORD: SKIP (CellRenderCache not registered)")
		quit(0)
		return
	_check_pair()
	_check_hex_cluster()
	_check_dense_neighbours()
	_check_layout_contract()
	print("CONTACT_CHORD: checks=%d failures=%d" % [checks, failures])
	print("CONTACT_CHORD: %s" % ["OK" if failures == 0 else "FAIL"])
	quit(0 if failures == 0 else 1)

## 12 邻居（三圈密排）—— 旧实现把邻居上限硬编码成 4，第 5 个起直接丢掉。
## shader 的 MAX_CHORDS 必须真的能用满，否则密集组织里仍然会出现「切边方向不对」。
func _check_dense_neighbours() -> void:
	var cells: RefCounted = CELL_ARRAY_SCRIPT.new()
	cells.set("max_cell_capacity", 32)
	var spacing: float = RADIUS * 1.2
	cells.call("append_cell", 0, Vector2.ZERO, 0.5, 0)
	# 6 个紧邻（1 圈，8.4 世界单位）+ 6 个次外圈（1.6·s = 13.44，仍 < 2r = 14 → 全部相交）。
	var ring_angles: Array = []
	for index in range(6):
		ring_angles.append(TAU * float(index) / 6.0)
	for index in range(6):
		ring_angles.append(TAU * float(index) / 6.0 + PI / 6.0)
	var placed: int = 0
	for index in range(ring_angles.size()):
		var radius_factor: float = 1.0 if index < 6 else 1.6
		cells.call("append_cell", 0,
			Vector2(cos(ring_angles[index]), sin(ring_angles[index])) * spacing * radius_factor, 0.5, 0)
		placed += 1
	var built: Dictionary = _rebuild(cells)
	var params: PackedFloat32Array = built["cell_params"] as PackedFloat32Array
	var chords: Array = _decode_chords(params, 0)
	var midpoints: Array = []
	for chord in chords:
		var midpoint: Vector2 = ((chord["a"] as Vector2) + (chord["b"] as Vector2)) * 0.5
		var duplicated: bool = false
		for existing in midpoints:
			if midpoint.distance_to(existing) < 0.02:
				duplicated = true
				break
		if not duplicated:
			midpoints.append(midpoint)
	print("CONTACT_CHORD: dense 中心细胞邻居 %d 个、解出 %d 条弦、%d 个不同中点" % [
		placed, chords.size(), midpoints.size()])
	_check(chords.size() == placed, "dense 中心细胞应有 %d 条弦（实得 %d）" % [placed, chords.size()])
	_check(midpoints.size() == chords.size(), "dense 弦中点必须互不重复（%d 条里只有 %d 个）" % [
		chords.size(), midpoints.size()])

## 布局契约：shader / CellShaderLayer / C++ 三处的槽位常量必须自洽。
## v0.56.0 的病根是「一个 texel 塞两条弦」—— 常量本身没错，但语义和预算对不上，
## 所以这里同时检查「弦槽位数 >= MAX_CHORDS」和「细胞器槽位不与弦槽位重叠」。
func _check_layout_contract() -> void:
	var layer_script: Script = load("res://scripts/rendering/CellShaderLayer.gd")
	var layer_constants: Dictionary = layer_script.get_script_constant_map()
	var layer_texels: int = int(layer_constants.get("PARAM_TEXELS", 0))
	_check(layer_texels == PARAM_TEXELS,
		"CellShaderLayer.PARAM_TEXELS=%d 应等于探针约定的 %d" % [layer_texels, PARAM_TEXELS])

	var shader_source: String = FileAccess.get_file_as_string("res://shaders/cell_membrane.gdshader")
	_check(shader_source != "", "读不到 cell_membrane.gdshader")
	var shader_texels: int = _shader_int(shader_source, "PARAM_TEXELS")
	var shader_chords: int = _shader_int(shader_source, "MAX_CHORDS")
	var shader_chord_first: int = _shader_int(shader_source, "CHORD_TEXEL_FIRST")
	var shader_organelle_first: int = _shader_int(shader_source, "ORGANELLE_TEXEL_FIRST")
	_check(shader_texels == PARAM_TEXELS,
		"shader PARAM_TEXELS=%d 应等于 %d" % [shader_texels, PARAM_TEXELS])
	_check(shader_chord_first == CHORD_TEXEL_FIRST,
		"shader CHORD_TEXEL_FIRST=%d 应等于 %d" % [shader_chord_first, CHORD_TEXEL_FIRST])
	_check(shader_chord_first + shader_chords <= shader_organelle_first,
		"弦槽位 [%d..%d) 不能压到细胞器槽位 %d 上" % [
			shader_chord_first, shader_chord_first + shader_chords, shader_organelle_first])
	_check(shader_organelle_first + 5 <= shader_texels,
		"细胞器槽位 %d..%d 超出每细胞 %d texel 的预算" % [
			shader_organelle_first, shader_organelle_first + 4, shader_texels])
	_check(CHORD_TEXEL_LAST - CHORD_TEXEL_FIRST + 1 == shader_chords,
		"探针扫的弦槽位 %d..%d（%d 个）应等于 shader MAX_CHORDS=%d" % [
			CHORD_TEXEL_FIRST, CHORD_TEXEL_LAST,
			CHORD_TEXEL_LAST - CHORD_TEXEL_FIRST + 1, shader_chords])

func _shader_int(source: String, name: String) -> int:
	var pattern: RegEx = RegEx.new()
	pattern.compile("const\\s+int\\s+" + name + "\\s*=\\s*(\\d+)")
	var found: RegExMatch = pattern.search(source)
	if found == null:
		return -1
	return int(found.get_string(1))

## 读出某个细胞的弦槽位。每 texel 的 (xy, zw) 各是一条弦的两个端点。
func _decode_chords(params: PackedFloat32Array, cell_slot: int) -> Array:
	var result: Array = []
	var base: int = cell_slot * PARAM_TEXELS * 4
	for texel in range(CHORD_TEXEL_FIRST, CHORD_TEXEL_LAST + 1):
		var offset: int = base + texel * 4
		if offset + 3 >= params.size():
			break
		var a: Vector2 = Vector2(params[offset + 0], params[offset + 1])
		var b: Vector2 = Vector2(params[offset + 2], params[offset + 3])
		# 空槽位约定为全 0（shader 里 dot(ab,ab) < 1e-8 视为不裁剪）。
		if a.length_squared() < 0.0000001 and b.length_squared() < 0.0000001:
			continue
		result.append({"a": a, "b": b, "texel": texel})
	return result

func _rebuild(cells: RefCounted) -> Dictionary:
	var cache: RefCounted = ClassDB.instantiate("CellRenderCache") as RefCounted
	return cache.call("rebuild",
		cells.get("cell_alive"), cells.get("cell_pos_x"), cells.get("cell_pos_y"),
		cells.get("cell_radius_scale"), cells.get("cell_type"), cells.get("cell_org_id"),
		cells.get("cell_color_r"), cells.get("cell_color_g"), cells.get("cell_color_b"),
		cells.get("cell_energy"), cells.get("link_cell_a"), cells.get("link_cell_b"),
		RADIUS, 100000.0, 100000.0, 1.0, 64.0, 12, 8000, false) as Dictionary

## 两细胞：中心距 1.2r。弦中点必须在朝邻居那一侧。
func _check_pair() -> void:
	var cells: RefCounted = CELL_ARRAY_SCRIPT.new()
	cells.set("max_cell_capacity", 8)
	var positions: Array = [Vector2(0.0, 0.0), Vector2(0.0, RADIUS * 1.2)]
	cells.call("append_cell", 0, positions[0] as Vector2, 0.5, 0)
	cells.call("append_cell", 0, positions[1] as Vector2, 0.5, 0)
	var built: Dictionary = _rebuild(cells)
	var params: PackedFloat32Array = built["cell_params"] as PackedFloat32Array
	for slot in range(2):
		var self_position: Vector2 = positions[slot] as Vector2
		var other_position: Vector2 = positions[1 - slot] as Vector2
		var expected: Dictionary = CHORDS.call("circle_chord", self_position, RADIUS, other_position, RADIUS)
		_check(bool(expected.get("valid", false)), "pair 期望应有接触弦（1.2r 已重叠）")
		if not bool(expected.get("valid", false)):
			continue
		# 弦中点必须落在「朝邻居」一侧：local 中点 = (世界中点 − 自己中心) / r。
		var expected_mid: Vector2 = (((expected["a"] as Vector2) + (expected["b"] as Vector2)) * 0.5
			- self_position) / RADIUS
		var chords: Array = _decode_chords(params, slot)
		_check(chords.size() == 1, "pair cell%d 弦数量应为 1（实得 %d）" % [slot, chords.size()])
		if chords.is_empty():
			continue
		var chord: Dictionary = chords[0]
		var a: Vector2 = chord["a"] as Vector2
		var b: Vector2 = chord["b"] as Vector2
		# 端点顺序无所谓（半平面按原点翻法线），比较「中点」和「长度」。
		var midpoint: Vector2 = (a + b) * 0.5
		_check(midpoint.distance_to(expected_mid) < 0.02,
			"pair cell%d 弦中点 %.3f,%.3f 应等于 %.3f,%.3f" % [
				slot, midpoint.x, midpoint.y, expected_mid.x, expected_mid.y])
		_check(absf(a.length() - 1.0) < 0.02 and absf(b.length() - 1.0) < 0.02,
			"pair cell%d 弦端点应落在单位圆上（|a|=%.3f |b|=%.3f）" % [
				slot, a.length(), b.length()])

## 七细胞六角簇：中心细胞有 6 个邻居，弦槽位必须装得下 6 条互不相同的弦。
func _check_hex_cluster() -> void:
	var cells: RefCounted = CELL_ARRAY_SCRIPT.new()
	cells.set("max_cell_capacity", 16)
	var spacing: float = RADIUS * 1.2
	cells.call("append_cell", 0, Vector2.ZERO, 0.5, 0)
	for index in range(6):
		var angle: float = TAU * float(index) / 6.0
		cells.call("append_cell", 0, Vector2(cos(angle), sin(angle)) * spacing, 0.5, 0)
	var built: Dictionary = _rebuild(cells)
	var params: PackedFloat32Array = built["cell_params"] as PackedFloat32Array
	var chords: Array = _decode_chords(params, 0)
	print("CONTACT_CHORD: hex 中心细胞弦槽位解出 %d 条" % chords.size())
	# 6 个邻居全部在 1.2r 处 → 应有 6 条不同的弦。
	_check(chords.size() == 6, "hex 中心细胞应有 6 条弦（实得 %d）" % chords.size())
	# 去重：任意两条弦的中点不能重合（旧实现后写的会整条冲掉先写的）。
	var distinct: int = 0
	var midpoints: Array = []
	for chord in chords:
		var midpoint: Vector2 = ((chord["a"] as Vector2) + (chord["b"] as Vector2)) * 0.5
		var duplicated: bool = false
		for existing in midpoints:
			if midpoint.distance_to(existing) < 0.02:
				duplicated = true
				break
		if not duplicated:
			midpoints.append(midpoint)
			distinct += 1
	_check(distinct == chords.size(), "hex 弦中点必须互不重复（%d 条里只有 %d 个不同中点）" % [
		chords.size(), distinct])
	# 每条弦的中点都该落在自己朝某个邻居的方向上（|中点| = (s²)/(2s) / r = 0.6）。
	for chord in chords:
		var midpoint: Vector2 = ((chord["a"] as Vector2) + (chord["b"] as Vector2)) * 0.5
		_check(absf(midpoint.length() - 0.6) < 0.05,
			"hex 弦中点应距中心 0.6r（实得 %.3f）" % midpoint.length())

func _check(condition: bool, message: String) -> void:
	checks += 1
	if condition:
		return
	failures += 1
	print("CONTACT_CHORD: FAIL %s" % message)
