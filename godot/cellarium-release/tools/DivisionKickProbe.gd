extends SceneTree
## v0.54.0：分裂「弹开」诊断闸门。
##
## 用户观察：Cell Lab 的分裂子代有明显「先分离再弹开」的动态，本项目没有。
## 这里直接量出来，不靠推断：分裂瞬间与之后每 tick 的中心距，除以两细胞半径之和。
##   - 比值 0.2  = 出生位置（Cell Lab `d8 = r*0.05*2`，各偏 0.1r）
##   - 比值 1.0  = 刚好相切
##   - 比值 0.75 = v0.59.0 的连接静息距（1.5r，等半径时除以半径和 = 0.75）
## 判据：出生后先冲高再回落到**静息距**，回落点必须贴近 `link_rest_base` 算出来的值。
## 注意比值是「除以半径和」，所以 1.5r 的静息距对应 0.75，不是 1.5 —— 别再把这两个
## 归一化搞混（v0.58.0 把 2r 的静息距当成 1.0 就是同一个混淆）。
##
## 用法：console.exe --headless --path <proj> --script res://tools/DivisionKickProbe.gd

## v0.80.0：24 → 60。位置/速度改 PackedFloat64Array 后不再有 float32 截断的
## 隐式数值阻尼，连接对的瞬态收敛慢约一倍（峰值 1.20 → 1.39，静息值仍是 0.80）。
## 判据（settle 必须落在静息距附近）本身不变，只是给足收敛时间。
const TICKS: int = 60
const ENERGY: float = 0.3
const SIM_TICK: int = 200

var failures: int = 0
var _radius_base: float = 7.0

func _initialize() -> void:
	await process_frame
	var glued: Dictionary = await _run_case("glue_on", true)
	var free: Dictionary = await _run_case("glue_off", false)
	print("DIV_KICK: glue_on  %s" % [_series_text(glued)])
	print("DIV_KICK: glue_off %s" % [_series_text(free)])
	print("DIV_KICK: glue_on  peak=%.3f settle=%.3f" % [
		float(glued.get("peak", 0.0)), float(glued.get("settle", 0.0))])
	print("DIV_KICK: glue_off peak=%.3f settle=%.3f" % [
		float(free.get("peak", 0.0)), float(free.get("settle", 0.0))])
	# 出生距离必须远小于相切（0.2 倍半径和），否则「弹开」根本没有行程。
	if float(glued.get("birth", 0.0)) > 0.35:
		failures += 1
		print("DIV_KICK: FAIL birth distance too large (%.3f), no room to pop" % float(glued.get("birth", 0.0)))
	# 必须真的弹开过：峰值要明显高于静息距，否则视觉上就是「原地分裂」。
	var expected: float = float(glued.get("expected", 0.75))
	if float(glued.get("peak", 0.0)) < expected + 0.10:
		failures += 1
		print("DIV_KICK: FAIL no pop, peak=%.3f expected_rest=%.3f" % [
			float(glued.get("peak", 0.0)), expected])
	# 回落点必须贴着静息距（等半径 = 0.75）。偏太多说明连接弹簧没收敛或静息距算错。
	# v0.65.0：连接阻尼改到**速度级**（`LINK_VELOCITY_DAMPING = 1.0` 完全消掉沿轴向的
	# 相对速度，等价 Cell Lab 的速度级冲量），稳态回到静息距的 1.07 倍。容差随之收紧。
	if absf(float(glued.get("settle", 0.0)) - expected) > 0.10:
		failures += 1
		print("DIV_KICK: FAIL settle=%.3f not at rest=%.3f" % [
			float(glued.get("settle", 0.0)), expected])
	print("DIV_KICK: RESULT failures=%d" % failures)
	quit(0 if failures == 0 else 1)

func _series_text(result: Dictionary) -> String:
	var series: PackedFloat32Array = result.get("series", PackedFloat32Array()) as PackedFloat32Array
	var parts: PackedStringArray = PackedStringArray()
	for i in range(series.size()):
		parts.append("%.2f" % series[i])
	return "[" + ", ".join(parts) + "]"

func _run_case(label: String, glue: bool) -> Dictionary:
	var scene: PackedScene = load("res://scenes/main.tscn") as PackedScene
	var instance: Node = scene.instantiate()
	instance.set("create_demo_organism", false)
	root.add_child(instance)
	await process_frame
	var tick_core: Node = instance.get_node("Simulation/TickCore")
	tick_core.set("running", false)
	var manager: Node = instance.get_node("Simulation/OrganismManager")
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.set("flags", int(genome_script.get_script_constant_map()["FLAG_GENE_MODE"]))
	genome.set("max_cells_per_organism", 8)
	genome.set("max_connections", 8)
	var mode: Dictionary = {
		"name": "probe", "cell_type": 0, "child1_type": 0, "child2_type": 0,
		"child1_mode": 0, "child2_mode": 0,
		"child2_angle": 0.0, "split_angle": 0.0, "split_angle2": 0.0,
		"child1_mirror": false, "child2_mirror": false,
		"make_glue": glue,
		"division_mass": 0.05, "split_ratio": 0.5, "max_divisions": 0,
	}
	genome.call("set_modes", [mode])
	var org_id: int = int(manager.call("register_zygote", int(genome.call("hash")), 0, -1,
		genome, Vector2(250.0, 250.0), ENERGY, 0))
	var result: Dictionary = {"label": label, "birth": 0.0, "peak": 0.0, "settle": 0.0,
		"series": PackedFloat32Array()}
	if org_id < 0:
		failures += 1
		print("DIV_KICK: FAIL cannot register zygote for %s" % label)
		instance.queue_free()
		await process_frame
		return result
	_radius_base = maxf(1.0, float(manager.get("cell_radius")))
	var cells: RefCounted = manager.get("cells")
	var organisms: RefCounted = manager.get("organisms")
	var state_map: Dictionary = (load("res://scripts/core/data/OrganismStore.gd") as Script).get_script_constant_map()
	manager.set("autonomous_division_cooldown", 1)
	manager.set("_sim_tick", SIM_TICK)
	(organisms.get("org_state") as PackedByteArray)[org_id] = int(state_map["STATE_MATURE"])
	cells.call("set_orientation", 0, 0.0)
	cells.call("set_division_tick", 0, -1)
	manager.call("_apply_autonomous_lifecycle")
	if int(cells.call("size")) < 2:
		failures += 1
		print("DIV_KICK: FAIL %s did not divide" % label)
		instance.queue_free()
		await process_frame
		return result
	var series: PackedFloat32Array = PackedFloat32Array()
	var birth: float = _ratio(cells)
	series.append(birth)
	result["birth"] = birth
	for i in range(TICKS):
		manager.call("advance_physics_tick", 1.0 / 60.0)
		if int(cells.call("size")) < 2:
			break
		series.append(_ratio(cells))
	var peak: float = 0.0
	for value in series:
		peak = maxf(peak, value)
	result["series"] = series
	result["peak"] = peak
	result["settle"] = series[series.size() - 1] if series.size() > 0 else 0.0
	# 静息距也用同一个归一化（除以半径和）表达，闸门直接和它比。
	var physics: Script = load("res://scripts/system/CellPhysics.gd") as Script
	var base: float = maxf(1.0, float(_radius_base))
	var ra: float = base * clampf(float(cells.call("get_radius_scale", 0)), 0.05, 2.0)
	var rb: float = base * clampf(float(cells.call("get_radius_scale", 1)), 0.05, 2.0)
	result["expected"] = float(physics.call("link_rest_base", ra, rb)) / maxf(0.0001, ra + rb)
	instance.queue_free()
	await process_frame
	return result

## 中心距 / (r_a + r_b)。1.0 = 相切。
func _ratio(cells: RefCounted) -> float:
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var base: float = maxf(1.0, float(_radius_base))
	var ra: float = base * clampf(float(cells.call("get_radius_scale", 0)), 0.05, 2.0)
	var rb: float = base * clampf(float(cells.call("get_radius_scale", 1)), 0.05, 2.0)
	var denom: float = maxf(0.0001, ra + rb)
	return Vector2(pos_x[1] - pos_x[0], pos_y[1] - pos_y[0]).length() / denom
