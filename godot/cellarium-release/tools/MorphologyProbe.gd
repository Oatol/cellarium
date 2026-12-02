extends SceneTree
## v0.82.0 闸门：形态模板（D2）与基因组问题检查/一键修复（D1）。
##
## 模板必须真的长出**预期数量的细胞**并连成组织；问题检查必须能发现非法字段，
## 一键修复后必须变干净。这两条都是纯数据层，可以在 headless 里完整验证。
##
## 运行：Godot console.exe --headless --path . --script res://tools/MorphologyProbe.gd

## kind -> [期望细胞数, 期望连接数]
const EXPECTED: Dictionary = {
	"chain": [4, 3],
	"tube": [6, 5],
	"triangle": [3, 2],
	"rect": [4, 3],
	"zigzag": [4, 3],
}

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("MORPHOLOGY: FAIL ", message)

func _initialize() -> void:
	await process_frame
	for kind in EXPECTED.keys():
		_run_template(str(kind))
	_run_issue_repair()
	print("MORPHOLOGY: checks=%d failures=%d" % [_checks, _failures])

func _run_template(kind: String) -> void:
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 240.0
	environment._ready()
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 240.0
	manager.cell_radius = 7.0
	manager._ready()

	var constants: Dictionary = genome_script.get_script_constant_map()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)) | int(constants.get("FLAG_GLUE_LINKS", 1)))
	# 细胞数由「个体规模上限」钉死 —— 基因模式下 max_divisions 不是分裂闸门。
	genome.set("max_cells_per_organism", int(genome_script.call("morphology_cell_cap", kind)))
	genome.call("set_modes", genome_script.call("morphology_modes", kind))
	var modes: Array = genome.get("modes") as Array
	_check(not modes.is_empty(), "%s template must produce modes" % kind)
	if modes.is_empty():
		manager.free(); environment.free(); return

	manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 1.0, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var weights: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	for i in range(weights.size()):
		weights[i] = 0.0
	cells.set("neural_weights", weights)

	var want: Array = EXPECTED[kind] as Array
	var want_cells: int = int(want[0])
	var want_links: int = int(want[1])
	# 补能量让分裂按 cooldown 的最快节奏发生；本闸门验的是分裂树与连接，不是能量平衡。
	for _tick in range(400):
		var top_up: PackedFloat32Array = cells.get("cell_energy") as PackedFloat32Array
		var alive_now: PackedByteArray = cells.get("cell_alive") as PackedByteArray
		for i in range(top_up.size()):
			if alive_now[i] != 0:
				top_up[i] = 0.36
		cells.set("cell_energy", top_up)
		manager.call("advance_physics_tick", 1.0 / 60.0)
		if int(cells.call("alive_count")) >= want_cells:
			break
	# 再跑一小段让组织松弛、位置稳定
	# 组织要 200+ tick 才从出生重叠（0.2r）松弛到连接静息距（1.5r），短了量出来的是团。
	for _settle in range(240):
		manager.call("advance_physics_tick", 1.0 / 60.0)

	var alive_count: int = int(cells.call("alive_count"))
	var link_a: PackedInt32Array = cells.get("link_cell_a") as PackedInt32Array
	_check(alive_count == want_cells, "%s must grow to %d cells (got %d)" % [kind, want_cells, alive_count])
	_check(link_a.size() == want_links, "%s must have %d links (got %d)" % [kind, want_links, link_a.size()])

	# 链 / 管必须是长条形：跨度比 ≥ 2。三角/矩形/之字不要求。
	if kind == "chain" or kind == "tube":
		var px: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
		var py: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
		var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
		var min_x: float = INF
		var max_x: float = -INF
		var min_y: float = INF
		var max_y: float = -INF
		for i in range(px.size()):
			if alive[i] == 0:
				continue
			min_x = minf(min_x, px[i])
			max_x = maxf(max_x, px[i])
			min_y = minf(min_y, py[i])
			max_y = maxf(max_y, py[i])
		var span_x: float = maxf(0.0, max_x - min_x)
		var span_y: float = maxf(0.0, max_y - min_y)
		var elongation: float = maxf(span_x, span_y) / maxf(1.0, minf(span_x, span_y))
		_check(elongation >= 2.0, "%s must stay elongated (elongation=%.2f)" % [kind, elongation])
		print("MORPHOLOGY: %s cells=%d links=%d elongation=%.2f" % [kind, alive_count, link_a.size(), elongation])

	else:
		print("MORPHOLOGY: %s cells=%d links=%d" % [kind, alive_count, link_a.size()])
	manager.free()
	environment.free()

func _run_issue_repair() -> void:
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var constants: Dictionary = genome_script.get_script_constant_map()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)))
	# 故意造一份坏基因组：子代模式越界、全关黏附、权重长度不对、个体规模 0。
	# `modes` 是 `Array[Dictionary]`，必须用带类型的数组，否则 set 会静默失败。
	var bad_modes: Array[Dictionary] = []
	bad_modes.append({"name": "M1", "cell_type": 4, "child1_mode": 9, "child2_mode": 0, "make_glue": false})
	bad_modes.append({"name": "M2", "cell_type": 4, "child1_mode": 0, "child2_mode": 0, "make_glue": false})
	genome.set("modes", bad_modes)
	genome.set("neural_weights", PackedFloat32Array([1.0, 2.0, 3.0]))
	genome.set("max_cells_per_organism", 0)

	var issues: Array = genome_script.call("collect_issues", genome) as Array
	_check(issues.size() >= 3, "bad genome must report several issues (got %d)" % issues.size())
	print("MORPHOLOGY: issues=%d" % issues.size())
	for issue in issues:
		print("  - ", issue)

	var fixes: int = int(genome_script.call("repair", genome))
	_check(fixes > 0, "repair must change something on a bad genome (got %d)" % fixes)
	var after: Array = genome_script.call("collect_issues", genome) as Array
	_check(after.is_empty(), "genome must be clean after repair (still %d issues)" % after.size())
	for issue in after:
		print("  ! ", issue)

	# 干净基因组不该被误报
	var good: RefCounted = genome_script.new() as RefCounted
	good.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	good.set("flags", int(constants.get("FLAG_GENE_MODE", 2)))
	good.call("set_modes", genome_script.call("morphology_modes", "chain"))
	var good_issues: Array = genome_script.call("collect_issues", good) as Array
	_check(good_issues.is_empty(), "a template genome must have no issues (got %d)" % good_issues.size())
	for issue in good_issues:
		print("  ! ", issue)
