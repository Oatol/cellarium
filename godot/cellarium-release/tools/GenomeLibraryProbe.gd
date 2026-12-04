extends SceneTree
## v0.93.0：基因组库闸门（纯数据层，不碰 UI）。
##
## 验「存 → 列 → 读 → 删」整圈，以及「字段一个都不能漏」——手写序列化最典型的 bug
## 就是加字段忘了加，读回来静默变成默认值（`duplicate_genome` 漏 `neural_weights`
## 让整个编辑器失效过）。

const LIBRARY: Script = preload("res://scripts/core/data/GenomeLibrary.gd")
const GENOME_SCRIPT: Script = preload("res://scripts/core/data/Genome.gd")
const PROBE_NAME: String = "probe_基因组库:测试/非法字符"

var _checks: int = 0
var _failures: int = 0

func _initialize() -> void:
	await process_frame
	var genome: RefCounted = _sample_genome()
	_check(genome != null, "probe must build a sample genome")
	if genome == null:
		_finish()
		return

	# ── 1) 字典往返：每个字段都要一模一样 ──
	var data: Dictionary = LIBRARY.call("to_dict", genome, "往返测试") as Dictionary
	_check(not data.is_empty(), "to_dict must produce a dictionary")
	_check(int(data.get("schema", 0)) == 1, "saved dictionary must carry schema 1")
	var restored: RefCounted = LIBRARY.call("from_dict", data) as RefCounted
	_check(restored != null, "from_dict must rebuild a genome")
	if restored != null:
		_check(int(restored.get("flags")) == int(genome.get("flags")), "flags must round-trip")
		_check(Array(restored.get("traits")) == Array(genome.get("traits")), "traits must round-trip")
		_check(is_equal_approx(float(restored.get("division_mass")), float(genome.get("division_mass"))),
			"division_mass must round-trip")
		_check(int(restored.get("max_cells_per_organism")) == int(genome.get("max_cells_per_organism")),
			"max_cells_per_organism must round-trip")
		_check((restored.get("modes") as Array).size() == (genome.get("modes") as Array).size(),
			"modes count must round-trip")
		var weights_restored: PackedFloat32Array = restored.get("neural_weights")
		var weights_source: PackedFloat32Array = genome.get("neural_weights")
		_check(weights_restored.size() == weights_source.size() and weights_restored.size() == 64,
			"neural weights must round-trip with all 64 values (got %d)" % weights_restored.size())
		if weights_restored.size() == 64:
			_check(is_equal_approx(weights_restored[7], weights_source[7]),
				"neural weight [7] must round-trip (%.3f vs %.3f)" % [weights_restored[7], weights_source[7]])

	# ── 2) 落盘：文件名里的非法字符要被替换 ──
	var path: String = str(LIBRARY.call("save", genome, PROBE_NAME))
	_check(not path.is_empty(), "save must return a path")
	_check(path.ends_with(".genome.json"), "saved file must use the .genome.json extension")
	# 只看**文件名**：路径本身含 `user://` 的双斜杠，不能拿整条路径判断。
	var file_name: String = path.get_file()
	_check(not file_name.contains(":"), "file name must not contain ':' (got %s)" % file_name)
	_check(not file_name.contains("/") and not file_name.contains("\\"), "file name must not contain slashes")
	_check(file_name.begins_with("probe_基因组库"), "file name must keep the readable prefix (got %s)" % file_name)

	# ── 3) 列表里能找到它 ──
	var entries: Array = LIBRARY.call("list") as Array
	var found: Dictionary = {}
	for entry in entries:
		if str((entry as Dictionary).get("path", "")) == path:
			found = entry as Dictionary
			break
	_check(not found.is_empty(), "saved genome must appear in the library listing")
	if not found.is_empty():
		# `modes` 在列表里存的是**数量**（int），不是数组。
		_check(int(found.get("modes", 0)) == 2,
			"listing must report the mode count (got %d, expected 2)" % int(found.get("modes", 0)))
		_check(bool(found.get("custom_weights", false)), "listing must report custom neural weights")

	# ── 4) 从磁盘读回来，值仍然一致 ──
	var reloaded: RefCounted = LIBRARY.call("load_file", path) as RefCounted
	_check(reloaded != null, "load_file must rebuild a genome from disk")
	if reloaded != null:
		_check(Array(reloaded.get("traits")) == Array(genome.get("traits")), "disk round-trip must keep traits")
		_check((reloaded.get("neural_weights") as PackedFloat32Array).size() == 64,
			"disk round-trip must keep all 64 neural weights")
		_check(int(reloaded.get("max_cells_per_organism")) == int(genome.get("max_cells_per_organism")),
			"disk round-trip must keep the organism cell cap")

	# ── 5) 删除 ──
	_check(bool(LIBRARY.call("remove", path)), "remove must delete the file")
	_check(not FileAccess.file_exists(path), "removed file must be gone")
	var after: Array = LIBRARY.call("list") as Array
	var still_there: bool = false
	for entry in after:
		if str((entry as Dictionary).get("path", "")) == path:
			still_there = true
	_check(not still_there, "removed genome must disappear from the listing")

	_finish()

## 刻意用「非默认值」构造：全 0 的基因组读回来即使漏字段也看不出来。
func _sample_genome() -> RefCounted:
	var genome: RefCounted = GENOME_SCRIPT.new() as RefCounted
	var constants: Dictionary = GENOME_SCRIPT.get_script_constant_map()
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)))
	genome.set("traits", PackedByteArray([0, 40, 0, 200, 7, 0, 255, 0]))
	genome.set("division_mass", 0.24)
	genome.set("max_cells_per_organism", 7)
	genome.set("transfer_rate", 0.35)
	genome.set("color_r", 0.11)
	genome.set("color_g", 0.22)
	genome.set("color_b", 0.33)
	genome.call("set_modes", GENOME_SCRIPT.call("morphology_modes", "chain"))
	var weights: PackedFloat32Array = PackedFloat32Array()
	weights.resize(64)
	for i in range(64):
		weights[i] = float(i) * 0.01 - 0.3
	genome.set("neural_weights", weights)
	return genome

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("GENOME_LIBRARY: FAIL %s" % message)

func _finish() -> void:
	print("GENOME_LIBRARY: checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
