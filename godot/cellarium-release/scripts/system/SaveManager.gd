extends RefCounted
## 存档快照与恢复（§3.5 / T08）。捕获影响确定性的全部运行时状态：
## 细胞/个体 SoA、基因组池、五通道环境场、物种谱系、统计环形缓冲、能量账本与 tick 计数。
## 纯 RefCounted，无 class_name，调用方 preload。schema_version 只升不降。
## 不修改 GNP1 冻结格式；species_id / lineage_id 作为运行时元数据随基因组池一起保存。

## v0.80.0：位置/速度/角速度改用 PackedFloat64Array（schema 10 → 11）。
## 旧档（≤10）里这些数组是 float32，恢复时按目标槽类型自动升位，无需人工迁移。
const SCHEMA_VERSION: int = 11
const SAVE_FORMAT: String = "cellarium.gsave.v1"
const CELL_PHYSICS_SCRIPT: Script = preload("res://scripts/system/CellPhysics.gd")

const CELL_ARRAY_NAMES: Array[String] = [
	"cell_pos_x", "cell_pos_y", "cell_prev_x", "cell_prev_y",
	"cell_energy", "cell_alive", "cell_type", "cell_org_id", "cell_link_count",
	"link_cell_a", "link_cell_b", "link_rest_length",
	"expression_weights", "neural_weights", "behavior_intents",
]

## v0.16.0：schema 1–2 的旧快照没有这些数组，恢复时按默认值补齐。
const PHENOTYPE_ARRAY_NAMES: Array[String] = [
	"cell_radius_scale", "cell_stiffness", "cell_color_r", "cell_color_g", "cell_color_b",
]

## v0.17.0：schema 1–3 的旧快照没有逐细胞模式槽，恢复时按 0 补齐。
const MODE_ARRAY_NAMES: Array[String] = ["cell_mode", "cell_mode_depth"]

## v0.18.0：schema 1–4 的旧快照没有逐细胞端粒，恢复时按 -1（无限）补齐。
const TELOMERE_ARRAY_NAMES: Array[String] = ["cell_telomere"]

## v0.19.0：schema 1–5 的旧快照没有半径低通基线/能量因子。
## 恢复时 baseline = 旧 cell_radius_scale，energy_scale = 1.0，逐位保持旧半径。
const ENERGY_RADIUS_ARRAY_NAMES: Array[String] = ["cell_radius_baseline", "cell_energy_scale"]

## v0.20.0：schema 1–6 的旧快照没有逐细胞分裂 tick，恢复时填 -2（未过宽限）。
const DIVISION_TICK_ARRAY_NAMES: Array[String] = ["cell_division_tick"]

## v0.29.0：schema 1–7 没有细胞朝向；恢复时朝向填 0。
## v0.55.0：连接改存两侧局部角（`link_local_a/b`），世界角不再持久化。
## v0.64.0：`cell_spin` 是物理角速度，属于确定性状态。旧档缺该数组时恢复为 0（无旋转）。
## v0.64.0：`cell_spin` 角速度、`cell_vel_x/y` 显式平动速度，都是确定性状态。
## 旧档缺这些数组时恢复为 0（无旋转、无速度）。
const LINK_DIRECTION_ARRAY_NAMES: Array[String] = [
	"cell_orientation", "cell_spin", "cell_vel_x", "cell_vel_y"]
const LINK_LOCAL_ARRAY_NAMES: Array[String] = ["link_local_a", "link_local_b"]

## v0.52.1：schema 1–8 没有连接静止长度偏移；恢复时按旧 `link_rest_length` 反推（见 apply_snapshot）。
const LINK_OFFSET_ARRAY_NAMES: Array[String] = ["link_offset"]

## v0.55.0：死亡槽位复用栈（LIFO）。顺序影响后续分裂落在哪个 index，属于确定性状态，必须存档；
## schema 1–9 的旧档没有该数组，恢复时按 `cell_alive == 0` 升序重建。
const FREE_SLOT_ARRAY_NAMES: Array[String] = ["free_slots"]

const ORGANISM_ARRAY_NAMES: Array[String] = [
	"org_alive", "org_genome_id", "org_species_id", "org_parent_id",
	"org_age", "org_health", "org_death_cause", "org_state",
	"org_instruction_mask", "org_dev_cursor", "cell_offset", "cell_count",
]

## 快照当前模拟状态。org_manager / env_manager / tick_core 均为场景节点。
static func capture(org_manager: Node, env_manager: Node, tick_core: Node) -> Dictionary:
	var snapshot: Dictionary = {
		"schema_version": SCHEMA_VERSION,
		"format": SAVE_FORMAT,
		"sim_tick": int(org_manager.get("_sim_tick")),
		"next_genome_id": int(org_manager.get("_next_genome_id")),
		"cells": {},
		"organisms": {},
		"genomes": [],
		"field": {},
		"species": {},
		"statistics": {},
		"ledger": {},
		"tick": {},
	}

	var cells: RefCounted = org_manager.get("cells") as RefCounted
	for array_name in CELL_ARRAY_NAMES:
		var source: Variant = cells.get(array_name)
		snapshot["cells"][array_name] = _copy_array(source)
	for array_name in PHENOTYPE_ARRAY_NAMES:
		snapshot["cells"][array_name] = _copy_array(cells.get(array_name))
	for array_name in MODE_ARRAY_NAMES:
		snapshot["cells"][array_name] = _copy_array(cells.get(array_name))
	for array_name in TELOMERE_ARRAY_NAMES:
		snapshot["cells"][array_name] = _copy_array(cells.get(array_name))
	for array_name in ENERGY_RADIUS_ARRAY_NAMES:
		snapshot["cells"][array_name] = _copy_array(cells.get(array_name))
	for array_name in DIVISION_TICK_ARRAY_NAMES:
		snapshot["cells"][array_name] = _copy_array(cells.get(array_name))
	for array_name in LINK_DIRECTION_ARRAY_NAMES:
		snapshot["cells"][array_name] = _copy_array(cells.get(array_name))
	for array_name in LINK_LOCAL_ARRAY_NAMES:
		snapshot["cells"][array_name] = _copy_array(cells.get(array_name))
	for array_name in LINK_OFFSET_ARRAY_NAMES:
		snapshot["cells"][array_name] = _copy_array(cells.get(array_name))
	for array_name in FREE_SLOT_ARRAY_NAMES:
		snapshot["cells"][array_name] = _copy_array(cells.get(array_name))

	var organisms: RefCounted = org_manager.get("organisms") as RefCounted
	for array_name in ORGANISM_ARRAY_NAMES:
		var source: Variant = organisms.get(array_name)
		snapshot["organisms"][array_name] = _copy_array(source)

	var genome_pool: Dictionary = org_manager.get("genomes") as Dictionary
	for genome_id in genome_pool:
		var genome: RefCounted = genome_pool[genome_id] as RefCounted
		snapshot["genomes"].append({
			"id": int(genome_id),
			"version": int(genome.get("version")),
			"flags": int(genome.get("flags")),
			"respiration": int(genome.get("respiration")),
			"mutation_rate_exp": int(genome.get("mutation_rate_exp")),
			"loci": _copy_array(genome.get("loci")),
			"traits": _copy_array(genome.get("traits")),
			"dev_program": _copy_program(genome.get("dev_program")),
			"division_mass": float(genome.get("division_mass")),
			"split_ratio": float(genome.get("split_ratio")),
			"max_divisions": int(genome.get("max_divisions")),
			"child_types": _copy_array(genome.get("child_types")),
			"split_angles": _copy_array(genome.get("split_angles")),
			"nutrition_priority": float(genome.get("nutrition_priority")),
			"cell_stiffness": float(genome.get("cell_stiffness")),
			"cell_size": float(genome.get("cell_size")),
			"max_connections": int(genome.get("max_connections")),
			"color_r": float(genome.get("color_r")),
			"color_g": float(genome.get("color_g")),
			"color_b": float(genome.get("color_b")),
			"modes": (genome.get("modes") as Array).duplicate(true),
			"transfer_rate": float(genome.get("transfer_rate")),
			"max_cells_per_organism": int(genome.get("max_cells_per_organism")),
			"species_id": int(genome.get("species_id")),
			"lineage_id": int(genome.get("lineage_id")),
		})

	if env_manager != null:
		snapshot["environment_settings"] = (env_manager.call("get_environment_settings") as Dictionary).duplicate(true)
		if env_manager.has_method("get_food_store"):
			var food_store: RefCounted = env_manager.call("get_food_store") as RefCounted
			if food_store != null and food_store.has_method("to_payload"):
				snapshot["food_entities"] = food_store.call("to_payload")
		var field: RefCounted = env_manager.get("field") as RefCounted
		if field != null:
			snapshot["field"] = {
				"resolution": int(field.get("resolution")),
				"center": field.get("center"),
				"radius": float(field.get("radius")),
				"advection": field.get("advection"),
				"active_buffer": int(field.get("_active_buffer")),
				"channels": field.call("get_state_snapshot"),
				"dish_mask": _copy_array(field.get("dish_mask")),
				"terrain_mask": _copy_array(field.get("terrain_mask")),
				"pending_sources": _copy_array(field.get("_pending_sources")),
			}

	var species_system: RefCounted = org_manager.get("species_system") as RefCounted
	if species_system != null:
		snapshot["species"] = {
			"species": (species_system.get("_species") as Dictionary).duplicate(true),
			"next_species_id": int(species_system.get("_next_species_id")),
			"next_lineage": int(species_system.get("_next_lineage")),
			"events": (species_system.get("_events") as Array).duplicate(true),
		}

	var statistics: RefCounted = org_manager.get("statistics") as RefCounted
	if statistics != null:
		snapshot["statistics"] = {
			"samples": (statistics.get("_samples") as Array).duplicate(true),
			"head": int(statistics.get("_head")),
			"tick": int(statistics.get("_tick")),
			"last_sample_tick": int(statistics.get("_last_sample_tick")),
			"accum": (statistics.get("_accum") as Dictionary).duplicate(true),
		}

	var ledger: RefCounted = org_manager.get("energy_ledger") as RefCounted
	if ledger != null:
		snapshot["ledger"] = (ledger.call("get_snapshot") as Dictionary).duplicate(true)

	if tick_core != null:
		snapshot["tick"] = {
			"tick_index": int(tick_core.get("tick_index")),
			"accumulator": float(tick_core.get("_accumulator")),
			"running": bool(tick_core.get("running")),
			"speed_scale": float(tick_core.get("speed_scale")),
		}

	return snapshot

## 从快照恢复全部状态。返回恢复是否成功。配置类字段（@export / 模块 configure 参数）不改。
static func restore(snapshot: Dictionary, org_manager: Node, env_manager: Node, tick_core: Node) -> bool:
	var snapshot_version: int = int(snapshot.get("schema_version", -1))
	if snapshot_version < 1 or snapshot_version > SCHEMA_VERSION:
		push_error("SaveManager: unsupported schema_version %s" % str(snapshot.get("schema_version", "?")))
		return false
	if str(snapshot.get("format", "")) != SAVE_FORMAT:
		push_error("SaveManager: unexpected save format")
		return false

	var cells: RefCounted = org_manager.get("cells") as RefCounted
	var cell_data: Dictionary = snapshot.get("cells", {}) as Dictionary
	for array_name in CELL_ARRAY_NAMES:
		if not cell_data.has(array_name):
			push_error("SaveManager: missing cell array %s" % array_name)
			return false
		cells.set(array_name, _copy_for_slot(cells, array_name, cell_data[array_name]))

	for array_name in PHENOTYPE_ARRAY_NAMES:
		if cell_data.has(array_name):
			cells.set(array_name, _copy_for_slot(cells, array_name, cell_data[array_name]))
		else:
			var default_value: float = -1.0 if array_name.begins_with("cell_color") else 1.0
			var restored_values: PackedFloat32Array = PackedFloat32Array()
			restored_values.resize(int(cells.get("cell_pos_x").size()))
			restored_values.fill(default_value)
			cells.set(array_name, restored_values)

	for array_name in MODE_ARRAY_NAMES:
		if cell_data.has(array_name):
			cells.set(array_name, _copy_for_slot(cells, array_name, cell_data[array_name]))
		else:
			var restored_mode_values: PackedByteArray = PackedByteArray()
			restored_mode_values.resize(int(cells.get("cell_pos_x").size()))
			cells.set(array_name, restored_mode_values)

	for array_name in TELOMERE_ARRAY_NAMES:
		if cell_data.has(array_name):
			cells.set(array_name, _copy_for_slot(cells, array_name, cell_data[array_name]))
		else:
			var restored_telomeres: PackedInt32Array = PackedInt32Array()
			restored_telomeres.resize(int(cells.get("cell_pos_x").size()))
			restored_telomeres.fill(-1)
			cells.set(array_name, restored_telomeres)

	# v0.19.0：旧档把已恢复的有效倍率当作基因基线，能量因子填 1.0，半径逐位不变。
	var cell_count: int = int(cells.get("cell_pos_x").size())
	var effective_scales: PackedFloat32Array = cells.get("cell_radius_scale") as PackedFloat32Array
	var restored_baseline: PackedFloat32Array = PackedFloat32Array()
	var restored_energy: PackedFloat32Array = PackedFloat32Array()
	if cell_data.has("cell_radius_baseline"):
		restored_baseline = _copy_array(cell_data["cell_radius_baseline"]) as PackedFloat32Array
	else:
		restored_baseline = effective_scales.duplicate()
	if cell_data.has("cell_energy_scale"):
		restored_energy = _copy_array(cell_data["cell_energy_scale"]) as PackedFloat32Array
	else:
		restored_energy.resize(cell_count)
		restored_energy.fill(1.0)
	restored_baseline.resize(cell_count)
	restored_energy.resize(cell_count)
	cells.set("cell_radius_baseline", restored_baseline)
	cells.set("cell_energy_scale", restored_energy)

	for array_name in DIVISION_TICK_ARRAY_NAMES:
		if cell_data.has(array_name):
			cells.set(array_name, _copy_for_slot(cells, array_name, cell_data[array_name]))
		else:
			var restored_ticks: PackedInt32Array = PackedInt32Array()
			restored_ticks.resize(cell_count)
			restored_ticks.fill(-2)
			cells.set(array_name, restored_ticks)

	# v0.29.0：旧档没有方向数组，朝向填 0、连接方向按恢复后的两端位置重算。
	var restored_orientation: PackedFloat32Array = PackedFloat32Array()
	if cell_data.has("cell_orientation"):
		var raw_orientation: Variant = _copy_array(cell_data["cell_orientation"])
		if raw_orientation is PackedFloat32Array:
			restored_orientation = raw_orientation as PackedFloat32Array
		elif raw_orientation is Array:
			for value in raw_orientation as Array:
				restored_orientation.append(float(value))
	else:
		restored_orientation.resize(cell_count)
		restored_orientation.fill(0.0)
	cells.set("cell_orientation", restored_orientation)

	# v0.80.0：`cell_spin` / `cell_vel_x` / `cell_vel_y` 是 v0.64.0 起的确定性状态，
	# 但此前只被 capture 收录、**恢复时漏掉** —— 读档会把全部速度与角速度清零，
	# 与 state hash 不一致（SaveCompatProbe 抓到的）。这里补齐；旧档缺数组时填 0。
	for direction_name in ["cell_spin", "cell_vel_x", "cell_vel_y"]:
		if cell_data.has(direction_name):
			cells.set(direction_name, _copy_for_slot(cells, direction_name, cell_data[direction_name]))
		else:
			var zeros: PackedFloat64Array = PackedFloat64Array()
			zeros.resize(cell_count)
			zeros.fill(0.0)
			cells.set(direction_name, zeros)
	# v0.55.0：连接改存两侧局部角。新档直接读；旧档（schema ≤ 9）只有 `link_angle`（世界角）
	# 或连它都没有 —— 两种情况都按「恢复后的两端位置 + 朝向」反推局部角，读档后几何不突变。
	var restored_local_a: PackedFloat32Array = PackedFloat32Array()
	var restored_local_b: PackedFloat32Array = PackedFloat32Array()
	if cell_data.has("link_local_a") and cell_data.has("link_local_b"):
		var raw_local_a: Variant = _copy_array(cell_data["link_local_a"])
		if raw_local_a is PackedFloat32Array:
			restored_local_a = raw_local_a as PackedFloat32Array
		var raw_local_b: Variant = _copy_array(cell_data["link_local_b"])
		if raw_local_b is PackedFloat32Array:
			restored_local_b = raw_local_b as PackedFloat32Array
	else:
		var legacy_angles: PackedFloat32Array = PackedFloat32Array()
		if cell_data.has("link_angle"):
			var raw_angles: Variant = _copy_array(cell_data["link_angle"])
			if raw_angles is PackedFloat32Array:
				legacy_angles = raw_angles as PackedFloat32Array
			elif raw_angles is Array:
				for value in raw_angles as Array:
					legacy_angles.append(float(value))
		var links_a: Variant = cell_data.get("link_cell_a", [])
		var links_b: Variant = cell_data.get("link_cell_b", [])
		var legacy_pos_x: Variant = cell_data.get("cell_pos_x", [])
		var legacy_pos_y: Variant = cell_data.get("cell_pos_y", [])
		for link_index in range(int(links_a.size())):
			var a: int = int(links_a[link_index])
			var b: int = int(links_b[link_index])
			var direction: float = 0.0
			if link_index < legacy_angles.size():
				direction = float(legacy_angles[link_index])
			elif a >= 0 and b >= 0 and a < int(legacy_pos_x.size()) and b < int(legacy_pos_x.size()):
				var dx: float = float(legacy_pos_x[b]) - float(legacy_pos_x[a])
				var dy: float = float(legacy_pos_y[b]) - float(legacy_pos_y[a])
				direction = atan2(dy, dx) if dx * dx + dy * dy > 0.0 else 0.0
			var orientation_a: float = float(restored_orientation[a]) if a >= 0 and a < restored_orientation.size() else 0.0
			var orientation_b: float = float(restored_orientation[b]) if b >= 0 and b < restored_orientation.size() else 0.0
			restored_local_a.append(wrapf(direction - orientation_a, -PI, PI))
			restored_local_b.append(wrapf(direction + PI - orientation_b, -PI, PI))
	cells.set("link_local_a", restored_local_a)
	cells.set("link_local_b", restored_local_b)

	# v0.52.1：连接静止长度改为每 tick 由半径派生，持久量变成「超出 Cell Lab 静止基准的偏移」。
	# 旧档没有 link_offset：用旧 link_rest_length 反推，保证读档后静止长度不突变。
	var restored_offsets: PackedFloat32Array = PackedFloat32Array()
	if cell_data.has("link_offset"):
		var raw_offsets: Variant = _copy_array(cell_data["link_offset"])
		if raw_offsets is PackedFloat32Array:
			restored_offsets = raw_offsets as PackedFloat32Array
		elif raw_offsets is Array:
			for value in raw_offsets as Array:
				restored_offsets.append(float(value))
	else:
		var legacy_rest: PackedFloat32Array = cells.get("link_rest_length") as PackedFloat32Array
		var legacy_a: PackedInt32Array = cells.get("link_cell_a") as PackedInt32Array
		var legacy_b: PackedInt32Array = cells.get("link_cell_b") as PackedInt32Array
		var legacy_scales: PackedFloat32Array = cells.get("cell_radius_scale") as PackedFloat32Array
		var base_radius: float = float(org_manager.get("cell_radius"))
		var gap_ratio: float = float(CELL_PHYSICS_SCRIPT.get_script_constant_map().get("LINK_GAP_RATIO", 0.4))
		for link_index in range(legacy_a.size()):
			var scale_a: float = 1.0
			var scale_b: float = 1.0
			if legacy_a[link_index] >= 0 and legacy_a[link_index] < legacy_scales.size():
				scale_a = float(legacy_scales[legacy_a[link_index]])
			if legacy_b[link_index] >= 0 and legacy_b[link_index] < legacy_scales.size():
				scale_b = float(legacy_scales[legacy_b[link_index]])
			var radius_a: float = base_radius * scale_a
			var radius_b: float = base_radius * scale_b
			var base: float = radius_a + radius_b - 2.0 * gap_ratio * minf(radius_a, radius_b)
			var legacy_length: float = float(legacy_rest[link_index]) if link_index < legacy_rest.size() else base
			restored_offsets.append(maxf(0.0, legacy_length - base))
	cells.set("link_offset", restored_offsets)

	# v0.55.0：空闲槽栈。旧档没有该数组 → 按存活标记升序重建（确定性顺序）。
	var restored_free_slots: PackedInt32Array = PackedInt32Array()
	if cell_data.has("free_slots"):
		var raw_free: Variant = _copy_array(cell_data["free_slots"])
		if raw_free is PackedInt32Array:
			restored_free_slots = raw_free as PackedInt32Array
		elif raw_free is Array:
			for value in raw_free as Array:
				restored_free_slots.append(int(value))
	else:
		var alive_flags: PackedByteArray = cells.get("cell_alive") as PackedByteArray
		for slot_index in range(alive_flags.size()):
			if alive_flags[slot_index] == 0:
				restored_free_slots.append(slot_index)
	cells.set("free_slots", restored_free_slots)

	var organisms: RefCounted = org_manager.get("organisms") as RefCounted
	var organism_data: Dictionary = snapshot.get("organisms", {}) as Dictionary
	for array_name in ORGANISM_ARRAY_NAMES:
		if not organism_data.has(array_name):
			push_error("SaveManager: missing organism array %s" % array_name)
			return false
		organisms.set(array_name, _copy_array(organism_data[array_name]))

	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var restored_genomes: Dictionary = {}
	for record in snapshot.get("genomes", []):
		var genome: RefCounted = genome_script.new() as RefCounted
		genome.set("version", int(record.get("version", 1)))
		genome.set("flags", int(record.get("flags", 0)))
		genome.set("respiration", int(record.get("respiration", 1)))
		genome.set("mutation_rate_exp", int(record.get("mutation_rate_exp", 0)))
		genome.set("loci", _copy_array(record.get("loci")))
		genome.set("traits", _copy_array(record.get("traits")))
		genome.set("division_mass", float(record.get("division_mass", 1.0)))
		genome.set("split_ratio", float(record.get("split_ratio", 0.5)))
		genome.set("max_divisions", int(record.get("max_divisions", 3)))
		genome.set("child_types", _copy_array(record.get("child_types", [])))
		genome.set("split_angles", _copy_array(record.get("split_angles", [])))
		genome.set("nutrition_priority", clampf(float(record.get("nutrition_priority", 0.5)), 0.0, 1.0))
		genome.set("cell_stiffness", clampf(float(record.get("cell_stiffness", 0.5)), 0.0, 1.0))
		genome.set("cell_size", clampf(float(record.get("cell_size", 1.0)), 0.5, 2.0))
		genome.set("max_connections", clampi(int(record.get("max_connections", 4)), 0, 16))
		genome.set("color_r", clampf(float(record.get("color_r", 0.36)), 0.0, 1.0))
		genome.set("color_g", clampf(float(record.get("color_g", 0.88)), 0.0, 1.0))
		genome.set("color_b", clampf(float(record.get("color_b", 0.75)), 0.0, 1.0))
		# 旧快照缺 transfer_rate 时填 0.0：保持 v0.16.0 及更早的连接传递行为不变。
		genome.set("transfer_rate", clampf(float(record.get("transfer_rate", 0.0)), 0.0, 1.0))
		# v0.18.0：旧快照缺 max_cells_per_organism 时回退 max_divisions+1。
		var legacy_cell_cap: int = clampi(int(record.get("max_divisions", 3)) + 1, 2, 8000)
		var restored_cell_cap: int = clampi(int(record.get("max_cells_per_organism", legacy_cell_cap)), -1, 8000)
		genome.set("max_cells_per_organism", -1 if restored_cell_cap < 2 else restored_cell_cap)
		if not bool(genome.call("set_modes", record.get("modes", []))):
			push_error("SaveManager: invalid genome modes in save")
			return false
		genome.set("species_id", int(record.get("species_id", 0)))
		genome.set("lineage_id", int(record.get("lineage_id", -1)))
		if not bool(genome.call("set_development_program", record.get("dev_program", []))):
			push_error("SaveManager: invalid genome program in save")
			return false
		restored_genomes[int(record.get("id", -1))] = genome
	org_manager.set("genomes", restored_genomes)
	org_manager.set("_next_genome_id", int(snapshot.get("next_genome_id", 1)))
	org_manager.set("_sim_tick", int(snapshot.get("sim_tick", 0)))

	var environment_settings: Dictionary = snapshot.get("environment_settings", {}) as Dictionary
	if env_manager != null and not environment_settings.is_empty():
		env_manager.call("apply_environment_settings", environment_settings)

	var food_data: Dictionary = snapshot.get("food_entities", {}) as Dictionary
	if env_manager != null and not food_data.is_empty() and env_manager.has_method("get_food_store"):
		var food_store: RefCounted = env_manager.call("get_food_store") as RefCounted
		if food_store != null and food_store.has_method("from_payload"):
			if not bool(food_store.call("from_payload", food_data)):
				push_warning("SaveManager: food entity payload rejected, keeping empty pool")

	var field_data: Dictionary = snapshot.get("field", {}) as Dictionary
	if env_manager != null and not field_data.is_empty():
		var field: RefCounted = env_manager.get("field") as RefCounted
		var restored_channels: Array[PackedFloat32Array] = []
		for channel in field_data.get("channels", []):
			restored_channels.append(_copy_array(channel))
		if restored_channels.size() != 5:
			push_error("SaveManager: expected five environment channels")
			return false
		field.set("resolution", int(field_data.get("resolution", 32)))
		field.set("center", field_data.get("center"))
		field.set("radius", float(field_data.get("radius", 512.0)))
		field.set("advection", field_data.get("advection"))
		field.set("active_buffer", int(field_data.get("active_buffer", 0)))
		field.set("dish_mask", _copy_array(field_data.get("dish_mask")))
		var restored_terrain: Variant = field_data.get("terrain_mask")
		if restored_terrain != null:
			field.set("terrain_mask", _copy_array(restored_terrain))
		field.set("channels", restored_channels)
		var restored_sources: Array[PackedFloat32Array] = []
		for source in field_data.get("pending_sources", []):
			restored_sources.append(_copy_array(source))
		if not restored_sources.is_empty():
			field.set("_pending_sources", restored_sources)
		field.call("_upload_active_buffer")
		field.call("clear_runtime_caches")

	var species_data: Dictionary = snapshot.get("species", {}) as Dictionary
	if not species_data.is_empty():
		var species_system: RefCounted = org_manager.get("species_system") as RefCounted
		species_system.set("_species", (species_data.get("species", {}) as Dictionary).duplicate(true))
		species_system.set("_next_species_id", int(species_data.get("next_species_id", 0)))
		species_system.set("_next_lineage", int(species_data.get("next_lineage", 0)))
		species_system.set("_events", (species_data.get("events", []) as Array).duplicate(true))

	var stats_data: Dictionary = snapshot.get("statistics", {}) as Dictionary
	if not stats_data.is_empty():
		var statistics: RefCounted = org_manager.get("statistics") as RefCounted
		statistics.set("_samples", (stats_data.get("samples", []) as Array).duplicate(true))
		statistics.set("_head", int(stats_data.get("head", 0)))
		statistics.set("_tick", int(stats_data.get("tick", 0)))
		statistics.set("_last_sample_tick", int(stats_data.get("last_sample_tick", -1)))
		statistics.set("_accum", (stats_data.get("accum", {}) as Dictionary).duplicate(true))

	var ledger_data: Dictionary = snapshot.get("ledger", {}) as Dictionary
	if not ledger_data.is_empty():
		var ledger: RefCounted = org_manager.get("energy_ledger") as RefCounted
		ledger.call("restore_snapshot", ledger_data)

	var tick_data: Dictionary = snapshot.get("tick", {}) as Dictionary
	if tick_core != null and not tick_data.is_empty():
		tick_core.set("tick_index", int(tick_data.get("tick_index", 0)))
		tick_core.set("_accumulator", float(tick_data.get("accumulator", 0.0)))
		tick_core.set("running", bool(tick_data.get("running", true)))
		tick_core.set("speed_scale", float(tick_data.get("speed_scale", 1.0)))

	return true

## 写入 .gsave 二进制包。头部 4 字节为 schema 版本，其后为 var_to_bytes(snapshot)。
static func save_to_file(path: String, snapshot: Dictionary) -> bool:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("SaveManager: cannot open %s for writing (err=%d)" % [path, FileAccess.get_open_error()])
		return false
	var payload: PackedByteArray = var_to_bytes(snapshot)
	file.store_32(int(snapshot.get("schema_version", SCHEMA_VERSION)))
	file.store_buffer(payload)
	file.close()
	return true

## 读回 .gsave 包。格式或版本不符返回空 Dictionary。
static func load_from_file(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		push_error("SaveManager: save file not found %s" % path)
		return {}
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("SaveManager: cannot open %s for reading (err=%d)" % [path, FileAccess.get_open_error()])
		return {}
	if file.get_length() < 4:
		file.close()
		push_error("SaveManager: truncated save file %s" % path)
		return {}
	var file_version: int = file.get_32()
	var payload: PackedByteArray = file.get_buffer(file.get_length() - 4)
	file.close()
	if file_version != SCHEMA_VERSION:
		push_error("SaveManager: save version %d != %d" % [file_version, SCHEMA_VERSION])
		return {}
	var decoded: Variant = bytes_to_var(payload)
	if not (decoded is Dictionary):
		push_error("SaveManager: save payload is not a dictionary")
		return {}
	return decoded as Dictionary

## v0.80.0：按**目标槽的当前类型**复制。位置/速度已升为 float64，
## 旧档里的 float32 数组必须在这里升位，否则 `cells.set` 会因类型不符失败。
static func _copy_for_slot(cells: RefCounted, array_name: String, source: Variant) -> Variant:
	var value: Variant = _copy_array(source)
	var current: Variant = cells.get(array_name)
	if current is PackedFloat64Array and value is PackedFloat32Array:
		var src: PackedFloat32Array = value
		var converted: PackedFloat64Array = PackedFloat64Array()
		converted.resize(src.size())
		for i in range(src.size()):
			converted[i] = float(src[i])
		return converted
	return value

static func _copy_array(source: Variant) -> Variant:
	if source is PackedFloat32Array:
		return (source as PackedFloat32Array).duplicate()
	if source is PackedFloat64Array:
		return (source as PackedFloat64Array).duplicate()
	if source is PackedInt32Array:
		return (source as PackedInt32Array).duplicate()
	if source is PackedInt64Array:
		return (source as PackedInt64Array).duplicate()
	if source is PackedByteArray:
		return (source as PackedByteArray).duplicate()
	if source is Array:
		return (source as Array).duplicate(true)
	return source

static func _copy_program(source: Variant) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if not (source is Array):
		return result
	for instruction in source as Array:
		if not (instruction is Dictionary):
			continue
		result.append({
			"opcode": int(instruction.get("opcode", 0)),
			"a": int(instruction.get("a", 0)),
			"b": int(instruction.get("b", 0)),
			"c": int(instruction.get("c", 0)),
		})
	return result
