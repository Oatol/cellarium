extends SceneTree
## v0.61.0 闸门：已连接细胞的接触目标距离必须取「连接静息距」，而不是整体跳过接触。
## 修复前 `resolve_collisions_soft` 对已连接对 `return`，连接弹簧单独把细胞压到静息距的 53%，
## 共享弦因此切到 0.20r 附近 = 用户看到的「细胞被切得太深」。
## 判据用「实际中心距 / 相切距(2r)」：静息距 1.5r 对应 0.75，不依赖派生缓存。
## 运行：Godot console.exe --headless --path . --script res://tools/LinkContactProbe.gd

const N: int = 16
const WARMUP_TICKS: int = 240
## 静息距 1.5r / 相切距 2r = 0.75。低于 0.70 视为被压到「切得太深」的区间。
const COMPRESSED_RATIO: float = 0.70

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("LINK_CONTACT: FAIL ", message)

func _make_world() -> Dictionary:
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 256.0
	environment._ready()
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 256.0
	manager.cell_radius = 8.0
	manager._ready()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.set("flags", int(genome_script.get_script_constant_map().get("FLAG_GENE_MODE", 2))
		| int(genome_script.get_script_constant_map().get("FLAG_GLUE_LINKS", 1)))
	genome.set("division_mass", 0.05)
	genome.set("max_cells_per_organism", int(genome_script.get_script_constant_map().get("UNLIMITED_CELLS", -1)))
	genome.call("set_modes", genome_script.call("solo_photo_modes"))
	var spawned: int = 0
	for row in range(-18, 19):
		for col in range(-18, 19):
			if spawned >= N:
				break
			var row_offset: float = float(absi(row) % 2) * 8.0
			var x: float = float(col) * 16.0 + row_offset
			var y: float = float(row) * 13.856
			if x * x + y * y > 200.0 * 200.0:
				continue
			manager.call("register_zygote", spawned, 0, -1, genome, Vector2(x, y), 1.0, 0)
			spawned += 1
	return {"manager": manager, "environment": environment}

func _full_tick(w: Dictionary, tick: int) -> void:
	var manager: Node = w["manager"]
	var environment: Node = w["environment"]
	manager.call("advance_physics_tick", 1.0 / 60.0)
	manager.call("advance_development_tick")
	environment.call("apply_nutrient_sources", tick)
	environment.call("apply_food_sources")
	environment.call("advance_food_entities", 1.0 / 60.0)
	environment.call("advance_field_tick")

func _pct(values: Array[float], fraction: float) -> float:
	if values.is_empty():
		return 0.0
	var index: int = clampi(int(round(fraction * float(values.size() - 1))), 0, values.size() - 1)
	return values[index]

func _initialize() -> void:
	await process_frame
	var w: Dictionary = _make_world()
	for i in range(WARMUP_TICKS):
		# v0.82.0：division_mass 0.05 -> 0.24 后，靠自然产能 240 tick 只长到 32 个细胞、
		# 16 条连接，达不到「至少 40 条」的样本量。本探针量的是连接对压缩比，
		# 不是能量平衡，所以每 tick 把存活细胞能量补满，让它按 cooldown 允许的最快节奏分裂。
		var warm_cells: RefCounted = w["manager"].get("cells") as RefCounted
		# 只在连接数不足时补能量；够了就停手，让组织在剩余 tick 里自然松弛，
		# 否则 240 tick 会顶到容量上限（实测 4096 细胞 / 3587 连接，密度过高、判据失真）。
		if (warm_cells.get("link_cell_a") as PackedInt32Array).size() < 60:
			var top_up: PackedFloat32Array = warm_cells.get("cell_energy") as PackedFloat32Array
			var alive_now: PackedByteArray = warm_cells.get("cell_alive") as PackedByteArray
			for top_index in range(top_up.size()):
				if alive_now[top_index] != 0:
					top_up[top_index] = 0.36
			warm_cells.set("cell_energy", top_up)
		_full_tick(w, i)
	var manager: Node = w["manager"]
	var cells: RefCounted = manager.get("cells") as RefCounted
	var link_a: PackedInt32Array = cells.get("link_cell_a") as PackedInt32Array
	var link_b: PackedInt32Array = cells.get("link_cell_b") as PackedInt32Array
	var px: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
	var py: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
	var scales: PackedFloat32Array = cells.get("cell_radius_scale") as PackedFloat32Array
	var radius: float = float(manager.get("cell_radius"))
	var ratios: Array[float] = []
	for i in range(link_a.size()):
		var ra: float = radius * (float(scales[link_a[i]]) if link_a[i] < scales.size() else 1.0)
		var rb: float = radius * (float(scales[link_b[i]]) if link_b[i] < scales.size() else 1.0)
		var contact: float = ra + rb
		if contact <= 0.0001:
			continue
		var dx: float = px[link_b[i]] - px[link_a[i]]
		var dy: float = py[link_b[i]] - py[link_a[i]]
		ratios.append(sqrt(dx * dx + dy * dy) / contact)
	ratios.sort()
	print("LINK_CONTACT: links=%d cells=%d" % [ratios.size(), int(cells.call("alive_count"))])
	_check(ratios.size() >= 40, "probe needs at least 40 links to be meaningful (got %d)" % ratios.size())
	if not ratios.is_empty():
		var p10: float = _pct(ratios, 0.10)
		var median: float = _pct(ratios, 0.50)
		var compressed: int = 0
		for value in ratios:
			if value < COMPRESSED_RATIO:
				compressed += 1
		var compressed_pct: float = 100.0 * float(compressed) / float(ratios.size())
		print("LINK_CONTACT: min=%.3f p10=%.3f median=%.3f p90=%.3f max=%.3f" % [
			ratios[0], p10, median, _pct(ratios, 0.90), ratios[ratios.size() - 1]])
		print("LINK_CONTACT: below_%.2f=%d (%.1f%%)" % [COMPRESSED_RATIO, compressed, compressed_pct])
		# 修复前实测 p10=0.629、below_0.70=22.9%；修复后 p10=0.727、below=2.2%。
		_check(p10 > 0.68, "10th percentile centre distance must stay near rest length (got %.3f)" % p10)
		_check(compressed_pct < 10.0, "under 10%% of links may be compressed below %.2f (got %.1f%%)" % [
			COMPRESSED_RATIO, compressed_pct])
		_check(median > 0.72, "median centre distance must be close to rest length (got %.3f)" % median)
	manager.free()
	(w["environment"] as Node).free()
	print("LinkContactProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
