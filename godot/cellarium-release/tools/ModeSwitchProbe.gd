extends SceneTree
## v0.96.0：模式切换耗时定位。
##
## 用户报「基因库载入的 2 模式基因组，切换模式会卡」。这里把 `_load_mode` 拆成
## 五个阶段分别计时，并对「内存里直接构造」与「经基因库 JSON 往返」两种来源做 A/B ——
## 如果两者数字接近，说明卡顿与基因库无关，是切换本身贵。

const MAIN_SCENE: String = "res://scenes/main.tscn"
const GENOME_SCRIPT: Script = preload("res://scripts/core/data/Genome.gd")
const LIBRARY: Script = preload("res://scripts/core/data/GenomeLibrary.gd")
const ROUNDS: int = 6

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("MODE_SWITCH: FAIL %s" % message)

func _initialize() -> void:
	await process_frame
	var scene: Node = (load(MAIN_SCENE) as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	var editor: Node = scene.get_node_or_null("UI/HUD/CellEditorPanel")
	if editor == null:
		print("MODE_SWITCH: FAIL editor missing")
		quit(1)
		return

	var memory_genome: RefCounted = _two_mode_genome()
	# 经基因库往返：与「用户在基因库存了再载入」完全同一条路径。
	var path: String = str(LIBRARY.call("save", memory_genome, "probe_模式切换"))
	var library_genome: RefCounted = LIBRARY.call("load_file", path) as RefCounted
	if library_genome != null:
		LIBRARY.call("remove", path)

	_report("memory", editor, memory_genome)
	_report("library", editor, library_genome)
	print("MODE_SWITCH: checks=%d failures=%d" % [_checks, _failures])
	scene.queue_free()
	quit(0 if _failures == 0 else 1)

func _report(label: String, editor: Node, genome: RefCounted) -> void:
	if genome == null:
		print("MODE_SWITCH: %s genome null" % label)
		return
	var load_begin: int = Time.get_ticks_usec()
	editor.call("load_genome", genome)
	var load_us: int = Time.get_ticks_usec() - load_begin
	var modes: Array = editor.get("_modes") as Array
	print("MODE_SWITCH: %s modes=%d load_genome=%.1fms" % [label, modes.size(), float(load_us) / 1000.0])
	if modes.size() < 2:
		return

	# 直接量 PreviewWorld：预览控件不再预跑发育（v0.97.0 零步起点），
	# 这里单独跑一遍真实世界，确认「跑满一整段发育」到底多贵 —— 那才是原先的卡顿来源。
	var world_script: Script = load("res://scripts/core/data/PreviewWorld.gd") as Script
	var probe_world: RefCounted = world_script.new() as RefCounted
	probe_world.call("setup", modes, 0)
	var world_begin: int = Time.get_ticks_usec()
	var steps: int = 0
	for _step in range(4000):
		probe_world.call("step")
		steps += 1
		if bool(probe_world.call("is_grown")):
			break
	var world_us: int = Time.get_ticks_usec() - world_begin
	print("MODE_SWITCH: %s PreviewWorld steps=%d = %.1fms cells=%d grown=%s" % [
		label, steps, float(world_us) / 1000.0,
		(probe_world.call("snapshot_cells") as Array).size(), str(probe_world.call("is_grown"))])

	# 单独量预览控件：`set_program` 换签名时会跑一段**真实模拟**。
	var preview: Control = editor.get("_genome_preview") as Control
	# 改模式名不该触发重建（名字是纯展示字段）。
	if preview != null and modes.size() > 0:
		var renamed: Array = (editor.get("_modes") as Array).duplicate(true)
		(renamed[0] as Dictionary)["name"] = "改个名字"
		var rename_begin: int = Time.get_ticks_usec()
		preview.call("set_program", [], renamed[0], true, renamed)
		var rename_ms: float = float(Time.get_ticks_usec() - rename_begin) / 1000.0
		print("MODE_SWITCH: %s preview rename = %.1fms" % [label, rename_ms])
		_check(rename_ms < 50.0,
			"%s: renaming a mode must not rebuild the preview (%.1fms)" % [label, rename_ms])
	if preview != null:
		print("MODE_SWITCH: %s preview exists divisions=%d max_tick=%d" % [
			label, int(preview.call("get_division_count")), int(preview.call("get_max_tick"))])
		for mode_index in range(mini(2, modes.size())):
			# 必须改一个**签名里真的存在**的字段，否则 `set_program` 会早退（实测 0.2ms）。
			# `division_mass` 在签名里；`child1` 不在（模式里叫 `child1_mode`），别用它。
			var draft_for_preview: Dictionary = (modes[mode_index] as Dictionary).duplicate(true)
			draft_for_preview["division_mass"] = 0.24 + 0.01 * float(mode_index)
			draft_for_preview["max_divisions"] = 3
			draft_for_preview["stiffness"] = float(draft_for_preview.get("cell_stiffness", 0.5))
			var begin_rebuild: int = Time.get_ticks_usec()
			preview.call("set_program", [], draft_for_preview, true, modes)
			var cost_us: int = Time.get_ticks_usec() - begin_rebuild
			var cost_ms: float = float(cost_us) / 1000.0
			print("MODE_SWITCH: %s preview rebuild mode%d = %.1fms (divisions=%d max_tick=%d)" % [
				label, mode_index, cost_ms,
				int(preview.call("get_division_count")), int(preview.call("get_max_tick"))])
			# v0.97.0：改参数只重置世界到合子，**不再跑一整段发育**。
			_check(cost_ms < 15.0,
				"%s: editing a gene must not run the simulation (%.1fms, budget 15ms)" % [label, cost_ms])

	var totals: Array[int] = []
	var commit_us: int = 0
	var set_modes_us: int = 0
	var bar_us: int = 0
	var controls_us: int = 0
	var preview_us: int = 0
	for round_index in range(ROUNDS):
		var target: int = 1 if round_index % 2 == 0 else 0
		var begin: int = Time.get_ticks_usec()
		var t0: int = Time.get_ticks_usec()
		editor.call("_commit_current_mode")
		commit_us += Time.get_ticks_usec() - t0
		t0 = Time.get_ticks_usec()
		var draft: RefCounted = editor.get("draft") as RefCounted
		var current_modes: Array = editor.get("_modes") as Array
		draft.call("set_modes", current_modes)
		set_modes_us += Time.get_ticks_usec() - t0
		t0 = Time.get_ticks_usec()
		editor.set("_selected_mode", target)
		var selected: Dictionary = (current_modes[target] as Dictionary).duplicate(true)
		editor.set("_macro_draft", selected)
		editor.call("_refresh_mode_bar")
		bar_us += Time.get_ticks_usec() - t0
		t0 = Time.get_ticks_usec()
		editor.call("_refresh_macro_controls")
		controls_us += Time.get_ticks_usec() - t0
		t0 = Time.get_ticks_usec()
		editor.call("_sync_preview")
		preview_us += Time.get_ticks_usec() - t0
		totals.append(Time.get_ticks_usec() - begin)

	# 真实入口：UI 点模式槽调的就是 `_load_mode`。
	var real_begin: int = Time.get_ticks_usec()
	for round_index in range(ROUNDS):
		editor.call("_load_mode", 1 if round_index % 2 == 0 else 0)
	var real_us: int = Time.get_ticks_usec() - real_begin
	var real_avg_ms: float = float(real_us) / float(ROUNDS) / 1000.0
	print("MODE_SWITCH: %s _load_mode avg=%.1fms" % [label, real_avg_ms])
	_check(real_avg_ms < 50.0,
		"%s: switching modes must not rebuild the preview (avg %.1fms, budget 50ms)" % [label, real_avg_ms])

	var worst: int = 0
	var sum: int = 0
	for value in totals:
		worst = maxi(worst, value)
		sum += value
	print("MODE_SWITCH: %s total avg=%.1fms worst=%.1fms | commit=%.1f set_modes=%.1f bar=%.1f controls=%.1f preview=%.1f (ms/round)" % [
		label, float(sum) / float(ROUNDS) / 1000.0, float(worst) / 1000.0,
		float(commit_us) / float(ROUNDS) / 1000.0, float(set_modes_us) / float(ROUNDS) / 1000.0,
		float(bar_us) / float(ROUNDS) / 1000.0, float(controls_us) / float(ROUNDS) / 1000.0,
		float(preview_us) / float(ROUNDS) / 1000.0])

func _two_mode_genome() -> RefCounted:
	var genome: RefCounted = GENOME_SCRIPT.new() as RefCounted
	var constants: Dictionary = GENOME_SCRIPT.get_script_constant_map()
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)))
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.set("max_cells_per_organism", -1)
	genome.call("set_modes", GENOME_SCRIPT.call("morphology_modes", "chain"))
	return genome
