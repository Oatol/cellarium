extends SceneTree
## v0.93.0：基因库面板闸门（保存 → 列表 → 载入 → 删除）。
##
## 数据层已由 `GenomeLibraryProbe` 覆盖，这里验的是**面板与编辑器接起来**：
## 保存读的是编辑器草案、载入写回编辑器草案、删除后列表同步。

const MAIN_SCENE: String = "res://scenes/main.tscn"
const GENOME_SCRIPT: Script = preload("res://scripts/core/data/Genome.gd")
const LIBRARY: Script = preload("res://scripts/core/data/GenomeLibrary.gd")
const PROBE_NAME: String = "probe_ui_基因库"

var _checks: int = 0
var _failures: int = 0

func _initialize() -> void:
	await process_frame
	var scene: Node = (load(MAIN_SCENE) as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame

	var panel: Node = scene.get_node_or_null("UI/HUD/GenomeLibraryPanel")
	var editor: Node = scene.get_node_or_null("UI/HUD/CellEditorPanel")
	_check(panel != null, "main scene must contain UI/HUD/GenomeLibraryPanel")
	_check(editor != null, "main scene must contain UI/HUD/CellEditorPanel")
	if panel == null or editor == null:
		_finish(scene)
		return
	_check(panel.get("editor") != null, "library panel must resolve the cell editor")

	# 先清掉上次跑剩下的探针条目（含中途失败留下的），否则计数会被历史文件干扰。
	# 按**文件名前缀**清理：`save` 会做字符替换，名字与文件名不一定逐字相同。
	for entry in LIBRARY.call("list") as Array:
		var file_name: String = str((entry as Dictionary).get("file", ""))
		if file_name.begins_with("probe"):
			LIBRARY.call("remove", str((entry as Dictionary).get("path", "")))
	panel.call("refresh")
	_check((panel.get("_entries") as Array).is_empty(),
		"library must be empty before the probe starts (leftover files?)")

	# 造一份特征明显的草案，装进编辑器，再从面板保存。
	var sample: RefCounted = _sample_genome()
	_check(bool(editor.call("load_genome", sample)), "editor must accept a genome with modes")
	_check(int((editor.call("get_draft") as RefCounted).get("max_cells_per_organism")) == 7,
		"editor draft must be the loaded genome")

	var name_edit: LineEdit = panel.get("_name_edit") as LineEdit
	_check(name_edit != null, "panel must build the name field")
	if name_edit != null:
		name_edit.text = PROBE_NAME
	panel.call("_on_save_pressed")

	var entries: Array = panel.get("_entries") as Array
	_check(entries.size() == 1, "saving once must produce exactly one entry (got %d)" % entries.size())
	var list: ItemList = panel.get("_list") as ItemList
	_check(list != null and list.item_count == 1, "list must show the saved entry")

	# 清空编辑器草案，再从库载入回来。
	editor.set("draft", GENOME_SCRIPT.new() as RefCounted)
	if list != null and list.item_count > 0:
		list.select(0)
		panel.call("_on_item_selected", 0)
		panel.call("_on_load_pressed")
	var loaded: RefCounted = editor.call("get_draft") as RefCounted
	_check(loaded != null and Array(loaded.get("traits")) == Array(sample.get("traits")),
		"loading must restore the traits into the editor draft")
	_check(loaded != null and int(loaded.get("max_cells_per_organism")) == 7,
		"loading must restore the organism cell cap")

	# 删除后列表同步清空。
	if list != null and list.item_count > 0:
		list.select(0)
		panel.call("_on_item_selected", 0)
	panel.call("_on_delete_pressed")
	_check((panel.get("_entries") as Array).is_empty(), "deleting must empty the entry list")
	_check(list != null and list.item_count == 0, "deleting must clear the visible list")

	_finish(scene)

func _sample_genome() -> RefCounted:
	var genome: RefCounted = GENOME_SCRIPT.new() as RefCounted
	var constants: Dictionary = GENOME_SCRIPT.get_script_constant_map()
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)))
	genome.set("traits", PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8]))
	genome.set("max_cells_per_organism", 7)
	genome.call("set_modes", GENOME_SCRIPT.call("morphology_modes", "chain"))
	return genome

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("GENOME_LIBRARY_UI: FAIL %s" % message)

func _finish(scene: Node) -> void:
	print("GENOME_LIBRARY_UI: checks=%d failures=%d" % [_checks, _failures])
	scene.queue_free()
	quit(0 if _failures == 0 else 1)
