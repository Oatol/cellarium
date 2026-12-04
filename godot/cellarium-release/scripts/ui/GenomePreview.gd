extends PanelContainer
## 只读基因组发育预览（v0.97.0：固定时间轴 + 零步起点 + 增量续跑）。
signal mode_selected(mode_index: int)
## Cell Lab 证据：`GenomePreviewView` 用真实模拟类的独立实例（官方版 new CellWorld(true,env)、
## Macro 版 new SimulationWorld(env,true)），换实验室环境、固定种子 1337，从单合子跑真实
## 物理/分裂/代谢，再程序化绘制真实细胞 + 分裂指示器 + 平移缩放选中回调（见分析文档 §32）。
##
## 时间轴模型（对齐 Macro `GenomeEditorFragment.previewTimeHours`，`iMax` 由常量算出）：
##   - 只有一个连续时间滑块，范围固定 0..PREVIEW_TIMELINE_TICKS，**不再由「先跑完整段发育」反推**。
##   - **位置 0 = 合子、零步**：`set_program` 只把世界重置回合子，一次模拟都不跑。
##   - 向前拖 = 从当前状态增量续跑；向后拖 = 重置世界从合子重跑（Cell Lab J4 的 Z/T 缓存）。
##   - 世界一旦发育完成就静止（规模上限 / 连续无分裂 / 硬上限），滑块继续右移只推进时钟，
##     不再空转 tick —— 拖到最右是 O(1)。
##   - 每帧渲染该 tick 的真实快照：位置/半径/表型色/模式/连接/共享弦都来自真实 CellArray。
##   - 视图按当前细胞包围盒自适应居中缩放，避免真实皿坐标(250,250)把细胞画到画布外。

const VISUALS: RefCounted = preload("res://scripts/rendering/CellVisualCatalog.gd")
const GENOME_SCRIPT: Script = preload("res://scripts/core/data/Genome.gd")
const PREVIEW_WORLD: Script = preload("res://scripts/core/data/PreviewWorld.gd")
## 复用运行时的 Cell Lab 弦工具：物理与渲染共享同一组圆-圆相交弦端点。
const CHORDS: RefCounted = preload("res://scripts/rendering/CellContactChords.gd")

## v0.97.0：时间轴上限是**常量**，不是「跑完发育后的 tick」。Cell Lab 的 `iMax` 也由固定的
## `previewTimeHours` 算出。这样 `set_program` 可以是 O(1)，发育只在你拖动时才真实发生。
const PREVIEW_TIMELINE_TICKS: int = 900
## 长发育基因组的兜底上限（拖到右端仍未完成时按 1.5× 扩到这里为止）。
const MAX_TIMELINE_TICKS: int = 4000
## v0.53.0：原先上限 2.4 会把「装得下的个体」钉在 2.4×，单细胞只画到画布的 14%，
## 看起来就是「细胞 canvas 尺寸不对」。Cell Lab 的预览是把个体铺满画布，
## 所以这里只保留一个防极端的分母下限，缩放由「适配画布」决定。
const VIEW_SCALE_MAX: float = 64.0
const VIEW_SCALE_MIN: float = 0.12
const VIEW_MARGIN_PX: float = 12.0
## 发育完成的判据（下沉到 PreviewWorld，拖到完成之后就不再空转）：
## 连续 N tick 没有分裂就认为该草案不再发育。
const IDLE_STOP_TICKS: int = 240
## v0.96.0：预览跑到这么多细胞就收尾。上限只影响**时间轴长度**，不影响主世界。
## 不加这条时，`max_cells_per_organism = -1` 的基因组会一路分裂到 96 细胞上限，
## 跑满 4000 tick（实测 16.7 秒）—— 编辑任何参数都要等这么久。
const PREVIEW_STOP_CELLS: int = 12

var _world: RefCounted = null
var _pan: Vector2 = Vector2.ZERO
var _zoom: float = 1.0

## v0.21.0：对应 Cell Lab Macro `checkbox_show_split_indicators`。纯绘制，不写模拟状态。
@export var show_split_indicators: bool = true

@export var canvas_path: NodePath = ^"Margin/VBox/Canvas"
@export var caption_path: NodePath = ^"Margin/VBox/Caption"
@export var timeline_path: NodePath = ^"Margin/VBox/Timeline/Slider"
@export var time_label_path: NodePath = ^"Margin/VBox/Timeline/TimeLabel"

var _canvas: Control = null
var _caption: Label = null
var _timeline: HSlider = null
var _time_label: Label = null
var _program_signature: String = ""
## 连续时间轴：`_current_tick` 为滑块位置，`_max_tick` 为固定上限（可被真实发育完成 tick 收窄）。
var _current_tick: int = 0
var _max_tick: int = PREVIEW_TIMELINE_TICKS
var _current_state: Dictionary = {}
var _genes: Array[Dictionary] = []
var _initial_slot: int = 0
var _syncing_timeline: bool = false
## 自适应视图变换（按当前快照细胞包围盒居中），由 _refresh_view_transform 计算。
var _view_center: Vector2 = Vector2.ZERO
var _view_scale: float = 1.0

func _ready() -> void:
	_canvas = get_node_or_null(canvas_path) as Control
	_caption = get_node_or_null(caption_path) as Label
	_timeline = get_node_or_null(timeline_path) as HSlider
	_time_label = get_node_or_null(time_label_path) as Label
	if _timeline != null:
		_timeline.value_changed.connect(_on_timeline_changed)
	if _canvas != null:
		_canvas.mouse_filter = Control.MOUSE_FILTER_STOP
		# v0.53.0：画布必须裁剪。Control 默认不裁剪子绘制，视图缩放没适配好时
		# 细胞会溢出到时间轴与说明文字上 —— 那正是「canvas 尺寸截取不对」的可见形态。
		_canvas.clip_contents = true
		if not _canvas.is_connected("draw", Callable(self, "_on_canvas_draw")):
			_canvas.draw.connect(_on_canvas_draw)
		if not _canvas.is_connected("gui_input", Callable(self, "_on_canvas_gui_input")):
			_canvas.gui_input.connect(_on_canvas_gui_input)
	_rebuild_default()

## 只读取 dev_program / 基因模式参数 / Macro 草案；相同参数重复调用不重置时间轴。
## 模式表的**行为签名**：按 key 排序、跳过纯展示字段（`name`）。
## 直接用 `str(modes)` 会把名字也算进去 —— 改个模式名就会触发一次完整重建。
static func _modes_signature(modes: Array) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for entry in modes:
		var mode: Dictionary = entry as Dictionary
		var keys: Array = mode.keys()
		keys.sort()
		var fields: PackedStringArray = PackedStringArray()
		for key in keys:
			if str(key) == "name":
				continue
			fields.append("%s=%s" % [str(key), str(mode[key])])
		parts.append("{" + ",".join(fields) + "}")
	return "|".join(parts)

func set_program(program: Array, macro_draft: Dictionary = {}, gene_mode: bool = false, modes: Array = []) -> void:
	var has_modes: bool = gene_mode and not modes.is_empty()
	var signature: String = str(program) + "|" + str(gene_mode)
	if has_modes:
		# v0.96.0：有模式表时，`macro_draft` 只是「当前正在编辑那一槽」的镜像，**已经在
		# `modes` 里**。把它也折进签名，会让「切换模式」（一个值都没改）也判定成程序变了，
		# 触发一次完整重建 —— 而重建要跑一整段真实发育模拟（实测 16.7 秒），切换直接卡死。
		signature += "|modes=" + _modes_signature(modes)
	elif gene_mode:
		signature += "|" + str(macro_draft.get("cell_type", 0)) + "|" + str(macro_draft.get("division_mass", 1.0))
		signature += "|" + str(macro_draft.get("max_divisions", 3)) + "|" + str(macro_draft.get("make_glue", false))
		signature += "|" + str(macro_draft.get("nutrition_priority", 0.5)) + "|" + str(macro_draft.get("stiffness", 0.5))
		signature += "|" + str(macro_draft.get("cell_size", 1.0)) + "|" + str(macro_draft.get("max_connections", 4))
		signature += "|" + str(macro_draft.get("color_r", 0.36))
		signature += "|" + str(macro_draft.get("color_g", 0.88)) + "|" + str(macro_draft.get("color_b", 0.75))
		for child_index in range(1, 5):
			signature += "|" + str(macro_draft.get("child%d" % child_index, 0)) + ":" + str(macro_draft.get("child%d_angle" % child_index, 0.0))
	else:
		signature += "|" + str(macro_draft.get("cell_type", 0))
	if signature == _program_signature and _world != null:
		return
	_program_signature = signature
	if gene_mode:
		if has_modes:
			_load_modes(macro_draft, modes)
		else:
			_load_gene_draft(macro_draft)
	else:
		_load_legacy_program(program, int(macro_draft.get("cell_type", 0)))

# ---------- 只读 API（探针/回归用；全部反映「当前 tick 的真实状态」） ----------
## v0.97.0：删除里程碑快照数组 `_states`。它当初只为「上一步/下一步」按钮存在，而按钮
## 在 v0.26.0 就换成了连续滑块；剩下的唯一价值是给探针一个可数的索引 —— 但那个索引混了
## 两种语义：里程碑里的 `splits` 是**累计分裂日志**，当前状态的 `splits` 是**每个细胞的
## 待分裂指示器**，同一个 getter 在两种 tick 上返回不同东西。现在只保留两个标量
## （累计分裂次数、第一次分裂角），其余一律读当前快照，语义只有一种。
func get_division_count() -> int:
	return 0 if _world == null else int(_world.call("get_division_count"))

## 第一次分裂的记录角（0..TAU）。注意它由**分裂后**母朝向派生，仅供计数与范围断言，
## **不要拿去渲染**；真实分裂轴的正确性由 `tools/SplitAxisProbe.gd` 保证。
func get_first_split_angle() -> float:
	return -1.0 if _world == null else float(_world.call("get_first_split_angle"))

func get_current_cell_count() -> int:
	return (_current_state.get("cells", []) as Array).size()

func get_current_link_count() -> int:
	return (_current_state.get("links", []) as Array).size()

## 当前细胞的分裂指示器数量（Cell Lab j4.I() 逐细胞派生，不是历史累计）。
func get_current_split_count() -> int:
	return (_current_state.get("splits", []) as Array).size()

func get_current_cell_type(cell_index: int) -> int:
	var cells: Array = _current_state.get("cells", []) as Array
	if cell_index < 0 or cell_index >= cells.size():
		return -1
	return int((cells[cell_index] as Dictionary).get("type", -1))

func get_current_cell_mode(cell_index: int) -> int:
	var cells: Array = _current_state.get("cells", []) as Array
	if cell_index < 0 or cell_index >= cells.size():
		return -1
	return int((cells[cell_index] as Dictionary).get("mode", -1))

func get_caption() -> String:
	return "" if _caption == null else _caption.text

func get_current_tick() -> int:
	return _current_tick

func get_max_tick() -> int:
	return _max_tick

## 探针用的拖动入口（等价于用户拖滑块）。
func seek_to_tick(tick_value: int) -> void:
	_seek_to(tick_value)

# ---------- 构建真实模拟（只重置到合子，不预跑） ----------
func _rebuild_default() -> void:
	var default_gene: Dictionary = GENOME_SCRIPT.call("normalized_mode", {}, 0)
	_reset_world([default_gene], 0)

func _load_modes(draft: Dictionary, raw_modes: Array) -> void:
	var modes: Array[Dictionary] = []
	for i in range(raw_modes.size()):
		modes.append(GENOME_SCRIPT.call("normalized_mode", raw_modes[i], i))
	if modes.is_empty():
		_load_gene_draft(draft)
		return
	var initial_slot: int = 0
	for i in range(modes.size()):
		if bool((modes[i] as Dictionary).get("initial", false)):
			initial_slot = i
			break
	_reset_world(modes, initial_slot)

## 换基因组：只重建隔离世界并停在合子（零步）。真正的发育由拖动时间轴触发 ——
## 所以改任何参数都不再需要跑完整段模拟，这是「切换模式卡顿」的根因所在。
func _reset_world(genes: Array[Dictionary], initial_slot: int) -> void:
	# v0.51.0：改设置后重跑预览，但**保留时间轴位置**（Cell Lab 的发育预览刷新后不会跳回 t=0，
	# 否则每改一个滑块都要重新拖时间刻度）。超出新范围时由 _init_timeline 钳到末态。
	var previous_tick: int = _current_tick
	_genes = []
	for g in genes:
		_genes.append((g as Dictionary).duplicate(true))
	_initial_slot = clampi(initial_slot, 0, maxi(0, _genes.size() - 1))
	_world = PREVIEW_WORLD.new()
	_world.setup(_genes, _initial_slot)
	# 预览环境是均匀静态的，场扩散是空操作 —— 跳过它，拖动才不至于卡几秒。
	_world.set("field_tick_enabled", false)
	# 发育完成的判据下沉到内核：到规模上限、或连续 IDLE_STOP_TICKS 没有分裂就静止。
	_world.set("settle_cell_limit", PREVIEW_STOP_CELLS)
	_world.set("settle_idle_ticks", IDLE_STOP_TICKS)
	_max_tick = PREVIEW_TIMELINE_TICKS
	_init_timeline(previous_tick)

func _init_timeline(target_tick: int = 0) -> void:
	var restore: int = clampi(target_tick, 0, _max_tick)
	if _timeline != null:
		_timeline.min_value = 0.0
		_timeline.max_value = float(maxi(1, _max_tick))
		_timeline.step = 1.0
		_syncing_timeline = true
		_timeline.value = float(restore)
		_syncing_timeline = false
	_seek_to(restore)

func _on_timeline_changed(value: float) -> void:
	if _syncing_timeline:
		return
	_seek_to(int(round(value)))

## 定位到某个 tick：向前增量续跑，向后重置重跑（Cell Lab J4 的 Z/T 缓存）。
## 世界发育完成后状态静止，`advance_to` 只推进时钟，所以拖到最右不花时间。
func _seek_to(tick_value: int) -> void:
	_current_tick = clampi(tick_value, 0, _max_tick)
	if _world != null:
		_world.advance_to(_current_tick)
		_fit_timeline_to_development()
	# Cell Lab j4.I() 逐当前细胞派生指示点；不再累积历史分裂（否则绿点越堆越多）。
	var current_splits: Array[Dictionary] = []
	if _world != null:
		current_splits = _world.snapshot_split_indicators()
	_current_state = _make_snapshot(current_splits)
	_sync_caption()
	if _canvas != null:
		_canvas.queue_redraw()

## 时间轴范围自适应：**只在用户已把滑块拖到右端时**调整，避免范围在手底下抖动。
##   - 已发育完成 → 收到真实完成 tick（此刻滑块本就在最右，视觉上不跳）；
##   - 到右端仍未完成 → 扩 1.5×，让长发育基因组也能看全。
func _fit_timeline_to_development() -> void:
	if _world == null or _current_tick < _max_tick:
		return
	if bool(_world.call("is_settled")):
		var settle_tick: int = int(_world.call("get_settle_tick"))
		if settle_tick > 0 and settle_tick < _max_tick:
			_max_tick = maxi(1, settle_tick)
			_current_tick = _max_tick
		return
	if _max_tick < MAX_TIMELINE_TICKS:
		_max_tick = mini(MAX_TIMELINE_TICKS, int(round(float(_max_tick) * 1.5)))

func _sync_caption() -> void:
	_sync_timeline()
	if _caption == null:
		return
	var cells: Array = _current_state.get("cells", []) as Array
	if _world != null and bool(_world.call("is_settled")):
		_caption.text = "真实模拟 · t=%d · %d 细胞 · 发育完成于 t=%d" % [
			_current_tick, cells.size(), int(_world.call("get_settle_tick"))]
	else:
		_caption.text = "真实模拟 · t=%d · %d 细胞（拖动时间轴观察发育）" % [_current_tick, cells.size()]

func _sync_timeline() -> void:
	if _timeline == null:
		return
	if not is_equal_approx(_timeline.max_value, float(maxi(1, _max_tick))):
		_timeline.max_value = float(maxi(1, _max_tick))
	_syncing_timeline = true
	_timeline.value = float(_current_tick)
	_syncing_timeline = false
	if _time_label != null:
		var cells: Array = _current_state.get("cells", []) as Array
		_time_label.text = "t=%d · %d胞" % [_current_tick, cells.size()]

func _make_snapshot(splits: Array[Dictionary]) -> Dictionary:
	var cells: Array[Dictionary] = []
	var links: Array[Dictionary] = []
	var tick: int = 0
	if _world != null:
		for c in _world.snapshot_cells():
			cells.append((c as Dictionary).duplicate(true))
		links = _world.snapshot_links()
		tick = int(_world.get_tick())
	return {"cells": cells, "links": links, "splits": splits, "tick": tick}

func _load_gene_draft(draft: Dictionary) -> void:
	var genes: Array[Dictionary] = []
	var n_modes: int = 2
	for i in range(n_modes):
		var gene: Dictionary = {
			"cell_type": int(draft.get("cell_type", 0)) if i == 0 else int(draft.get("child%d" % (i + 1), draft.get("cell_type", 0))),
			"division_mass": float(draft.get("division_mass", 0.05)),
			"split_ratio": float(draft.get("split_ratio", 0.5)),
			"child1_mode": 0, "child2_mode": 1,
			"child1_angle": float(draft.get("child1_angle", 0.0)),
			"child2_angle": float(draft.get("child2_angle", 0.25)),
			"child1_mirror": bool(draft.get("child1_mirror", false)),
			"child2_mirror": bool(draft.get("child2_mirror", false)),
			"split_angle": float(draft.get("split_angle", 0.0)),
			"split_angle2": float(draft.get("split_angle2", 0.25)),
			"make_glue": bool(draft.get("make_glue", true)),
			"telomere": -1,
			"max_connections": int(draft.get("max_connections", 16)),
			"nutrition_priority": float(draft.get("nutrition_priority", 0.5)),
			"cell_size": float(draft.get("cell_size", 1.0)),
			"initial": i == 0,
		}
		genes.append(GENOME_SCRIPT.call("normalized_mode", gene, i))
	_reset_world(genes, 0)

## 旧 dev_program 指令路径（新基因组为基因模式，基本不走）；保留只读兼容。
func _load_legacy_program(_program: Array, cell_type: int) -> void:
	var genes: Array[Dictionary] = [GENOME_SCRIPT.call("normalized_mode", {"cell_type": cell_type, "division_mass": 0.05}, 0)]
	_reset_world(genes, 0)

# ---------- 交互 ----------
func _on_canvas_gui_input(event: InputEvent) -> void:
	if _canvas == null:
		return
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_zoom_at(mb.position, 1.15); _canvas.accept_event(); return
		if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_zoom_at(mb.position, 1.0 / 1.15); _canvas.accept_event(); return
		if mb.button_index in [MOUSE_BUTTON_MIDDLE, MOUSE_BUTTON_RIGHT]:
			_dragging = mb.pressed
			_drag_last = mb.position
			_canvas.accept_event(); return
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			_select_cell_at(mb.position)
	elif event is InputEventMouseMotion and _dragging:
		var mm: InputEventMouseMotion = event
		_pan += mm.position - _drag_last
		_drag_last = mm.position
		_canvas.queue_redraw()
		_canvas.accept_event()

var _dragging: bool = false
var _drag_last: Vector2 = Vector2.ZERO

func _zoom_at(anchor: Vector2, factor: float) -> void:
	var old_zoom: float = _zoom
	var new_zoom: float = clampf(_zoom * factor, VIEW_SCALE_MIN, VIEW_SCALE_MAX)
	if abs(log(new_zoom / old_zoom)) > 0.3:
		new_zoom = old_zoom * exp(0.3 if factor > 1.0 else -0.3)
	var center: Vector2 = _canvas.size * 0.5
	var world_anchor: Vector2 = (anchor - center - _pan) / (_view_scale * old_zoom)
	_pan = anchor - center - world_anchor * _view_scale * new_zoom
	_zoom = new_zoom
	_canvas.queue_redraw()

func _select_cell_at(local_position: Vector2) -> void:
	var cells: Array = _current_state.get("cells", []) as Array
	if cells.is_empty():
		return
	var best_index: int = -1
	var best_distance: float = INF
	for cell_index in range(cells.size()):
		var cell: Dictionary = cells[cell_index] as Dictionary
		var screen_pos: Vector2 = _to_screen(cell.get("pos", Vector2.ZERO))
		var distance_value: float = local_position.distance_to(screen_pos)
		if distance_value < best_distance:
			best_distance = distance_value
			best_index = cell_index
	if best_index < 0:
		return
	var cell_radius_px: float = float((cells[best_index] as Dictionary).get("radius", 7.0)) * _view_scale * _zoom
	if best_distance > cell_radius_px + 8.0:
		return
	var mode_index: int = int((cells[best_index] as Dictionary).get("mode", -1))
	if mode_index >= 0:
		mode_selected.emit(mode_index)
		_canvas.accept_event()

## 自适应居中缩放：按当前快照细胞包围盒计算，真实皿坐标平移后在此居中，避免画到画布外。
func _refresh_view_transform() -> void:
	var cells: Array = _current_state.get("cells", []) as Array
	if cells.is_empty():
		_view_center = Vector2.ZERO
		_view_scale = 1.0
		return
	var centroid: Vector2 = Vector2.ZERO
	for item in cells:
		centroid += (item as Dictionary).get("pos", Vector2.ZERO)
	centroid /= float(cells.size())
	var extent: float = 8.0
	for item in cells:
		var cell: Dictionary = item as Dictionary
		extent = maxf(extent, centroid.distance_to(cell.get("pos", Vector2.ZERO)) + float(cell.get("radius", 7.0)))
	var half: float = mini(_canvas.size.x, _canvas.size.y) * 0.5 - VIEW_MARGIN_PX
	_view_center = centroid
	_view_scale = clampf(maxf(1.0, half) / extent, VIEW_SCALE_MIN, VIEW_SCALE_MAX)

func _to_screen(world_pos: Vector2) -> Vector2:
	return _canvas.size * 0.5 + _pan + (world_pos - _view_center) * _view_scale * _zoom

func _on_canvas_draw() -> void:
	if _canvas == null or _current_state.is_empty():
		return
	_refresh_view_transform()
	var cells: Array = _current_state.get("cells", []) as Array
	var links: Array = _current_state.get("links", []) as Array
	_canvas.draw_rect(Rect2(Vector2.ZERO, _canvas.size), Color(0.02, 0.06, 0.055, 1.0))
	for link in links:
		var pair: Dictionary = link as Dictionary
		var a_index: int = int(pair.get("a", -1))
		var b_index: int = int(pair.get("b", -1))
		if a_index < 0 or b_index < 0 or a_index >= cells.size() or b_index >= cells.size():
			continue
		var a_pos: Vector2 = _to_screen((cells[a_index] as Dictionary).get("pos", Vector2.ZERO))
		var b_pos: Vector2 = _to_screen((cells[b_index] as Dictionary).get("pos", Vector2.ZERO))
		_canvas.draw_line(a_pos, b_pos, Color(0.36, 0.88, 0.75, 0.85), 2.0 * _zoom)
	for item in cells:
		var cell: Dictionary = item as Dictionary
		var pos: Vector2 = _to_screen(cell.get("pos", Vector2.ZERO))
		var world_radius: float = float(cell.get("radius", 7.0))
		var radius: float = world_radius * _view_scale * _zoom
		var type_id: int = int(cell.get("type", 0))
		var cell_color: Variant = cell.get("color", null)
		var base_color: Color = (cell_color as Color) if cell_color is Color else (VISUALS.call("role_color", type_id) as Color)
		var fill: Color = base_color
		fill.a = 0.55
		var membrane: Color = base_color.lightened(0.22)
		membrane.a = 1.0
		_draw_membrane(cell, pos, radius, world_radius, fill, membrane)
	# Cell Lab j4.I() 逐方法等价的分裂指示器。
	if not show_split_indicators:
		return
	var splits: Array = _current_state.get("splits", []) as Array
	for entry in splits:
		_draw_split_indicator(entry as Dictionary)

## 分裂预览的纯几何（像素坐标）。**所有点都必须落在细胞圆内** —— 官方版没有外置标记，
## 那条虚线是「分裂面」本身（弦），不是把两个子代画到外面。
##   plane_a/plane_b : 虚线弦的两端，长度 = 2*sqrt(r² - offset²)
##   offset          : 弦到圆心的距离，沿分裂轴；ratio=0.5 时为 0（过圆心）
##   arrow_tip       : 分裂轴箭头尖，沿 +dir（子代 2 侧）
func split_indicator_geometry(center: Vector2, radius_px: float, dir: Vector2, ratio: float) -> Dictionary:
	var perp: Vector2 = Vector2(-dir.y, dir.x)
	var safe_ratio: float = clampf(ratio, 0.05, 0.95)
	var offset: float = radius_px * (2.0 * safe_ratio - 1.0)
	var half_chord: float = sqrt(maxf(0.0, radius_px * radius_px - offset * offset))
	var plane_center: Vector2 = center + dir * offset
	return {
		"center": center,
		"offset": offset,
		"plane_a": plane_center - perp * half_chord,
		"plane_b": plane_center + perp * half_chord,
		"arrow_tip": center + dir * radius_px * 0.92,
	}

func _draw_split_indicator(indicator: Dictionary) -> void:
	# 对齐 Cell Lab 官方版（`cell lab官方版分裂预览.mp4` 逐帧确认）：
	#   - 一条**虚线弦** = 分裂面，垂直于分裂轴，长度 = 该位置的实际弦长（≈ 直径），
	#     它**不在圆心**：沿分裂轴偏移 `r*(2*ratio1-1)`，于是两侧面积比 = 子代质量比。
	#   - 一条**实线箭头**从圆心沿分裂轴指向子代 2（+dir），箭头尖接近膜。
	#   - 圆心一个小圆点。
	# 官方版没有「①/② 标记」。之前的实现把带编号的标记放在 ±(1-ratio)*2.14r 处，
	# 那两个点会跑出细胞轮廓，看起来像「标记在移动」而不是「细胞要被切开」。
	var split_center: Vector2 = _to_screen(indicator.get("pos", Vector2.ZERO))
	var angle: float = float(indicator.get("angle", 0.0))
	var dir: Vector2 = Vector2(cos(angle), sin(angle))
	var perp: Vector2 = Vector2(-dir.y, dir.x)
	var unit: float = _view_scale * _zoom
	var world_radius: float = maxf(0.001, float(indicator.get("radius", 7.0)))
	var ratio: float = clampf(float(indicator.get("ratio", 0.5)), 0.05, 0.95)
	var radius_px: float = world_radius * unit
	var geometry: Dictionary = split_indicator_geometry(split_center, radius_px, dir, ratio)
	var plane_color: Color = Color(0.06, 0.07, 0.08, 0.95)
	var plane_width: float = maxf(1.0, 0.09 * radius_px)
	_canvas.draw_dashed_line(geometry["plane_a"], geometry["plane_b"], plane_color, plane_width,
		maxf(2.0, 0.20 * radius_px), true, true)
	# 分裂轴箭头：圆心 → 子代 2 侧，尖端停在膜内侧一点。
	var axis_color: Color = Color(0.06, 0.07, 0.08, 0.95)
	var tip: Vector2 = geometry["arrow_tip"]
	var shaft_width: float = maxf(1.0, 0.10 * radius_px)
	_canvas.draw_line(split_center, tip, axis_color, shaft_width, true)
	var head_len: float = maxf(2.0, 0.28 * radius_px)
	var head_half: float = head_len * 0.42
	_canvas.draw_colored_polygon(PackedVector2Array([
		tip,
		tip - dir * head_len + perp * head_half,
		tip - dir * head_len - perp * head_half,
	]), axis_color)
	_canvas.draw_circle(split_center, maxf(1.5, 0.10 * radius_px), axis_color)

## Cell Lab a(FFFF)/d(int) 复刻：物理与渲染共享同一组圆-圆相交弦端点。
func _draw_membrane(cell: Dictionary, screen_pos: Vector2, radius: float, world_radius: float,
		fill: Color, membrane: Color) -> void:
	var world_chords: Array = cell.get("chords", []) as Array
	var cell_center: Vector2 = cell.get("pos", Vector2.ZERO)
	var outline_points: PackedVector2Array = PackedVector2Array()
	if not world_chords.is_empty():
		var unit_chords: Array = CHORDS.call("make_unit_chords", world_chords, cell_center, 0.0, world_radius)
		var prepared: Array = CHORDS.call("prepare_for_render", unit_chords)
		outline_points = CHORDS.call("clip_unit_circle", prepared, 48)
	if outline_points.size() >= 3:
		var world_poly: PackedVector2Array = PackedVector2Array()
		for point in outline_points:
			world_poly.append(screen_pos + point * radius)
		_canvas.draw_colored_polygon(world_poly, fill)
		var closed: PackedVector2Array = world_poly.duplicate()
		closed.append(world_poly[0])
		_canvas.draw_polyline(closed, membrane, 2.0, true)
	else:
		_canvas.draw_circle(screen_pos, radius, fill)
		_canvas.draw_arc(screen_pos, radius, 0.0, TAU, 32, membrane, 2.0, true)
	_canvas.draw_circle(screen_pos, radius * 0.25, Color(0.9, 0.96, 0.92, 0.85))