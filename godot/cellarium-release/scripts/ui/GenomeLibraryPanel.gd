extends PanelContainer
## v0.93.0：基因库（保存 / 列表 / 载入 / 删除）。
##
## 之前基因组只活在内存里，退出即失。数据层在 `GenomeLibrary.gd`（JSON + schema），
## 这里只是它的界面：
##   · 「保存当前」读编辑器草案 → 落盘为新条目
##   · 「载入」把条目装进编辑器草案（走编辑器既有的 `load_genome`）
##   · 「删除」/「刷新」/「打开目录」直接对文件操作
##
## 刻意没做缩略图：`GenomePreview` 是**真实模拟**（每个实例一个 PreviewWorld），
## 一屏放十几张卡片就是十几个并行世界。要看形态请选中后载入编辑器看发育预览。

signal genome_loaded(name: String)

const LIBRARY: Script = preload("res://scripts/core/data/GenomeLibrary.gd")

@export var editor_path: NodePath = ^"../CellEditorPanel"
@export var command_bus_path: NodePath = ^"/root/Main/Simulation/CommandBus"

var editor: Node = null
var command_bus: Node = null

var _list: ItemList = null
var _name_edit: LineEdit = null
var _detail: Label = null
var _status: Label = null
var _entries: Array[Dictionary] = []

func _ready() -> void:
	editor = _find_node(editor_path, "UI/HUD/CellEditorPanel")
	command_bus = _find_node(command_bus_path, "Simulation/CommandBus")
	_build()
	call_deferred("_place_left")
	refresh()

func _find_node(primary: NodePath, scene_relative: String) -> Node:
	var found: Node = get_node_or_null(primary)
	if found != null:
		return found
	var scene: Node = get_tree().current_scene
	if scene != null:
		found = scene.get_node_or_null(scene_relative)
		if found != null:
			return found
	return get_node_or_null("../" + scene_relative)

func _place_left() -> void:
	var viewport_rect: Rect2 = get_viewport_rect()
	var target: Vector2 = Vector2(460.0, minf(520.0, viewport_rect.size.y - 140.0))
	set_anchors_preset(Control.PRESET_TOP_LEFT)
	size = target
	position = Vector2(maxf(16.0, (viewport_rect.size.x - target.x) * 0.5), 110.0)

func _build() -> void:
	for child in get_children():
		if child.name != "ChromeRoot":
			child.queue_free()
	var margin: MarginContainer = MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_bottom", 10)
	var box: VBoxContainer = VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 6)

	# 保存行
	var save_row: HBoxContainer = HBoxContainer.new()
	_name_edit = LineEdit.new()
	_name_edit.placeholder_text = "条目名称（留空用「未命名基因组」）"
	_name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var save_button: Button = Button.new()
	save_button.text = "保存当前基因组"
	save_button.pressed.connect(_on_save_pressed)
	save_row.add_child(_name_edit)
	save_row.add_child(save_button)
	box.add_child(save_row)

	# 列表 + 详情
	_list = ItemList.new()
	_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list.custom_minimum_size = Vector2(0, 180)
	_list.item_selected.connect(_on_item_selected)
	box.add_child(_list)
	_detail = Label.new()
	_detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_detail.add_theme_font_size_override("font_size", 10)
	_detail.text = "（未选中条目）"
	box.add_child(_detail)

	# 操作行
	var actions: HBoxContainer = HBoxContainer.new()
	var load_button: Button = Button.new()
	load_button.text = "载入到编辑器"
	load_button.pressed.connect(_on_load_pressed)
	var delete_button: Button = Button.new()
	delete_button.text = "删除"
	delete_button.pressed.connect(_on_delete_pressed)
	var refresh_button: Button = Button.new()
	refresh_button.text = "刷新"
	refresh_button.pressed.connect(refresh)
	var open_button: Button = Button.new()
	open_button.text = "打开目录"
	open_button.pressed.connect(_on_open_directory)
	actions.add_child(load_button)
	actions.add_child(delete_button)
	actions.add_child(refresh_button)
	actions.add_child(open_button)
	box.add_child(actions)

	_status = Label.new()
	_status.add_theme_font_size_override("font_size", 9)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.text = "库目录：%s" % str(LIBRARY.call("directory_path"))
	box.add_child(_status)

	margin.add_child(box)
	add_child(margin)

func refresh() -> void:
	if _list == null:
		return
	_entries = LIBRARY.call("list") as Array[Dictionary]
	_list.clear()
	for entry in _entries:
		var modes: int = int(entry.get("modes", 0))
		var capacity: int = int(entry.get("capacity", -1))
		var capacity_text: String = "∞" if capacity < 0 else str(capacity)
		var label: String = "%s · %d 模式 · 上限 %s%s" % [
			str(entry.get("name", "?")), modes, capacity_text,
			" · 自定义权重" if bool(entry.get("custom_weights", false)) else ""]
		_list.add_item(label)
	_set_status("共 %d 个条目" % _entries.size())

func _selected_index() -> int:
	if _list == null:
		return -1
	var selected: PackedInt32Array = _list.get_selected_items()
	if selected.is_empty():
		return -1
	return int(selected[0])

func _on_item_selected(index: int) -> void:
	if index < 0 or index >= _entries.size():
		return
	var entry: Dictionary = _entries[index]
	var saved_at: int = int(entry.get("saved_at", 0))
	_detail.text = "名称：%s\n模式数：%d\n细胞上限：%s\n基因模式：%s\n自定义神经权重：%s\n保存于：%s\n文件：%s" % [
		str(entry.get("name", "?")),
		int(entry.get("modes", 0)),
		"无限" if int(entry.get("capacity", -1)) < 0 else str(entry.get("capacity", 0)),
		"是" if bool(entry.get("gene_mode", false)) else "否",
		"是" if bool(entry.get("custom_weights", false)) else "否",
		Time.get_datetime_string_from_unix_time(saved_at) if saved_at > 0 else "未知",
		str(entry.get("file", ""))]

func _on_save_pressed() -> void:
	if editor == null:
		_set_status("找不到细胞编辑器，无法读取当前基因组")
		return
	var genome: RefCounted = null
	if editor.has_method("get_draft"):
		genome = editor.call("get_draft") as RefCounted
	if genome == null:
		_set_status("编辑器还没有基因组草案")
		return
	var name: String = _name_edit.text.strip_edges()
	if name.is_empty():
		name = "未命名基因组"
	var path: String = str(LIBRARY.call("save", genome, name))
	if path.is_empty():
		_set_status("保存失败：写不进 %s" % str(LIBRARY.call("directory_path")))
		return
	refresh()
	_set_status("已保存：%s" % path.get_file())

func _on_load_pressed() -> void:
	var index: int = _selected_index()
	if index < 0:
		_set_status("先在列表里选一个条目")
		return
	if editor == null or not editor.has_method("load_genome"):
		_set_status("编辑器不支持载入基因组")
		return
	var entry: Dictionary = _entries[index]
	var genome: RefCounted = LIBRARY.call("load_file", str(entry.get("path", ""))) as RefCounted
	if genome == null:
		_set_status("读取失败：文件可能已损坏")
		return
	if not bool(editor.call("load_genome", genome)):
		_set_status("载入失败：编辑器拒绝了这份基因组")
		return
	_set_status("已载入「%s」到编辑器" % str(entry.get("name", "?")))
	genome_loaded.emit(str(entry.get("name", "")))

func _on_delete_pressed() -> void:
	var index: int = _selected_index()
	if index < 0:
		_set_status("先在列表里选一个条目")
		return
	var entry: Dictionary = _entries[index]
	if not bool(LIBRARY.call("remove", str(entry.get("path", "")))):
		_set_status("删除失败")
		return
	_set_status("已删除「%s」" % str(entry.get("name", "?")))
	_detail.text = "（未选中条目）"
	refresh()

func _on_open_directory() -> void:
	var path: String = str(LIBRARY.call("directory_path"))
	OS.shell_open(path)
	_set_status("已在文件管理器打开：%s" % path)

func _set_status(text_value: String) -> void:
	if _status != null:
		_status.text = text_value
