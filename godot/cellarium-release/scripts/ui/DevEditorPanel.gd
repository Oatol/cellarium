extends Control
## 统一「细胞编辑」面板：参考 Cell Lab / Macro 的编辑器布局（基因槽 + 分化程序 +
## 指令参数 + 规格参考 + 发育时间轴），吸收原「发育编辑」页的全部功能。
## 唯一发育真相源：默认 FLAG_GENE_MODE 基因组（分裂质量 / 分裂即分化 / 黏附素连接），
## 对应 Cell Lab Gene.b/c/i/j + 黏附素。dev_program 仅保留给 v0.14.x 及更早存档读取。
## Cell Lab 专有的 40 Gene 槽 / 信号 lane / 95 算子只作只读证据展示；GNP1 已冻结，
## 不写入编码、不臆造字段。编辑只改 draft；Apply 经 signal → GameHUD → CommandBus 进入模拟。
## 本面板不碰模拟状态、不改 dt；v0.14.1 起「生成黏附素」写入 draft.flags bit0，
## v0.15.0 起基因模式写入 bit1，v0.16.0 起营养优先级/骨架强度/细胞大小/连接数/RGB 也写入 draft，
## 两者都会改变该基因组的 hash；其余 Macro 字段（split_mass/ratio/角度等）仍只展示。
## v0.17.0：改为逐模式编辑——一个基因组含多个模式槽，每个模式独立保存类型、行为、两子代与
## 特殊控制；发育预览中的细胞可点击跳到对应模式。GNP1 仍冻结，modes 只走 payload / 存档。
## v0.18.0：新增顶层个体最大细胞数（-1 无限）与逐模式连接数抑制分裂 / 端粒，均在此页设置。

signal draft_applied(genome: RefCounted, type_id: int)

const GENOME_SCRIPT: Script = preload("res://scripts/core/data/Genome.gd")
const VISUALS: RefCounted = preload("res://scripts/rendering/CellVisualCatalog.gd")
const GENOME_PREVIEW_SCENE: PackedScene = preload("res://scenes/ui/GenomePreview.tscn")

const TRAITS: Array[String] = ["速度", "感知", "外壳", "攻击", "繁殖", "代谢", "神经", "耐温"]
const OPCODE_NAMES: Array[String] = ["（旧存档）DIVIDE", "（旧存档）DIFFERENTIATE", "（旧存档）LINK · 已移除"]
const OPCODE_SHORT: Array[String] = ["DIVIDE", "DIFF", "LINK"]
const MAX_DEV_INSTRUCTIONS: int = 64
const CHANNEL_NAMES: Array[String] = ["营养0", "温度1", "氧气2", "光照3", "信号4"]
const GENE_SLOT_COUNT: int = 40
const RESPIRATION: Array[String] = ["兼性", "好氧", "厌氧"]
## v0.67.0：神经权重编辑器。输入 10 → 隐层 4 → 输出 6，共 64 个权重。
## 呈现方式：选一个隐层/输出节点，只显示它下面那一排权重（10 或 4 个），避免一屏 64 个滑块。
const NEURAL_INPUT_NAMES: Array[String] = [
	"营养", "温度", "氧气", "光照", "信号", "同类", "异类", "能量", "营养梯度", "信号梯度"]
const NEURAL_OUTPUT_NAMES: Array[String] = ["前进", "转向", "攻击", "吞噬", "分泌", "静止"]
const NEURAL_INPUT_COUNT: int = 10
const NEURAL_HIDDEN_COUNT: int = 4
const NEURAL_OUTPUT_COUNT: int = 6
const NEURAL_WEIGHT_COUNT: int = NEURAL_INPUT_COUNT * NEURAL_HIDDEN_COUNT + NEURAL_HIDDEN_COUNT * NEURAL_OUTPUT_COUNT

## v0.13.0：Macro 编辑器字段作为可编辑草案展示；只改本面板 Dictionary，
## 不进入 dev_program。v0.14.1 例外：make_glue 映射到已存在的 Genome.flags bit0。
## 控件提示保留静态反编译字段来源。
const MACRO_FIELD_KEYS: Array[String] = [
	"cell_type", "make_glue", "stay_alive", "initial",
	"child1_type", "child2_type", "child1_mode", "child2_mode",
	"child1_mirror", "child2_mirror",
	"child1_angle", "child2_angle", "division_mass", "invert_split_mass",
	"split_ratio", "mode_max_divisions", "nutrition_priority", "transfer_rate",
	"split_angle", "split_angle2", "ratio", "ratio2",
	"stiffness", "cell_size", "max_connections",
	"adhesion_strength", "adhesion_length", "adhesion_stretch",
	"color_r", "color_g", "color_b",
	"link_division_limit", "telomere",
]

@export var content_path: NodePath = ^"Panel/Content"

var draft: RefCounted = null
var _selected_instruction: int = 0
var _type_id: int = 0

var _content: VBoxContainer = null
var _tree_rows: VBoxContainer = null
var _tree_scroll: ScrollContainer = null
var _tree_fold_button: Button = null
var _tree_folded: bool = false
var _tree_counter: Label = null
var _param_opcode: OptionButton = null
var _param_a: SpinBox = null
var _param_b: SpinBox = null
var _param_c: SpinBox = null
var _param_hint: Label = null
var _trait_sliders: Array[HSlider] = []
var _trait_labels: Array[Label] = []
## v0.67.0 / v0.69.0：神经权重页。用 `NeuralGraphView` 画图，点节点展开它的权重。
## `_neural_column` 0 = 输入、1 = 隐层、2 = 输出；`_neural_index` 是该列内的序号。
var _neural_graph: Control = null
var _neural_rows: VBoxContainer = null
var _neural_hint: Label = null
var _neural_sliders: Array[HSlider] = []
var _neural_value_labels: Array[Label] = []
## v0.70.0：每个权重旁边加数值输入框，与滑块双向同步。
var _neural_spins: Array[SpinBox] = []
var _neural_column: int = 1
var _neural_index: int = 0
## v0.91.5：单条连线的选中状态（layer < 0 = 按节点看一组权重）。
## 64 条边只靠节点选不到「营养 → h2」这种具体一条。
var _neural_edge_layer: int = -1
var _neural_edge_from: int = 0
var _neural_edge_to: int = 0
var _neural_filter_button: Button = null
## 弱连接过滤阈值。0 = 全画；0.3 是设计稿的默认档。
var _neural_threshold: float = 0.3
var _timeline_rows: HBoxContainer = null
var _summary_label: Label = null
var _respiration_option: OptionButton = null
var _status_label: Label = null
var _gene_slot_labels: Array[Label] = []
var _macro_draft: Dictionary = {}
var _macro_controls: Dictionary = {}
var _genome_preview: Node = null
## v0.82.0：基因组问题列表 + 一键修复（D1）。
var _issue_label: Label = null
var _fix_button: Button = null
## 改 Macro 字段后延迟重建预览，避免拖动滑块时每个 value_changed 都跑一遍真实模拟。
var _preview_sync_timer: Timer = null
## v0.17.0：模式槽真相源。_macro_draft 只是当前选中模式的可编辑镜像。
var _modes: Array[Dictionary] = []
var _selected_mode: int = 0
var _mode_option: OptionButton = null
var _mode_name_edit: LineEdit = null
var _refreshing_modes: bool = false

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	_content = get_node_or_null(content_path) as VBoxContainer
	draft = (GENOME_SCRIPT as Script).new() as RefCounted
	_reset_draft()
	_build_ui()
	_hide_legacy_instruction_ui()
	_refresh_all()

## v0.15.0：新基因组一律基因模式，指令序列 UI 全部隐藏；
## 节点保留以便读取 v0.14.x 存档，但用户不再看到 DIVIDE/DIFFERENTIATE/LINK。
func _hide_legacy_instruction_ui() -> void:
	for node_name in ["TemplateRow", "InstructionHeader", "InstructionScroll", "InstructionActions",
			"DevTimelinePanel"]:
		var node: Node = find_child(node_name, true, false)
		if node != null and node is CanvasItem:
			(node as CanvasItem).visible = false
	var legacy_note: Node = find_child("DevLegacyNote", true, false)
	if legacy_note != null and legacy_note is CanvasItem:
		(legacy_note as CanvasItem).visible = false
	var params: Node = find_child("LegacyInstructionParams", true, false)
	if params != null and params is CanvasItem:
		(params as CanvasItem).visible = false

func _reset_draft() -> void:
	if draft == null:
		return
	draft.set("version", 1)
	var genome_script: Script = GENOME_SCRIPT as Script
	var gene_flag: int = int(genome_script.get_script_constant_map().get("FLAG_GENE_MODE", 2))
	draft.set("flags", gene_flag)
	draft.set("respiration", 1)
	draft.set("mutation_rate_exp", 0)
	draft.set("loci", PackedByteArray())
	draft.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	draft.call("set_development_program", default_dev_program())
	# v0.34.0：默认草案 = M1 光合自分裂单模式（保黏附、无分裂次数限制）。
	# 旧的 5 模式分化演示体仍保留在 Genome.demo_modes()，供回归测试与手动对比使用。
	_modes = GENOME_SCRIPT.call("solo_photo_modes") as Array[Dictionary]
	_selected_mode = 0
	_macro_draft = default_macro_draft()
	_sync_macro_to_draft()
	_selected_instruction = 0

static func default_macro_draft() -> Dictionary:
	var modes: Array = GENOME_SCRIPT.call("solo_photo_modes") as Array
	var draft_value: Dictionary = (modes[0] as Dictionary).duplicate(true)
	# 顶层 max_divisions 是个体细胞数上限；每个模式的层数用 mode_max_divisions 单独编辑。
	draft_value["max_divisions"] = 3
	# v0.34.0：M1 光合自分裂——保黏附、无连接抑制、无限端粒、0.05 分裂质量。
	draft_value["max_cells_per_organism"] = -1
	draft_value["link_division_limit"] = -1
	draft_value["telomere"] = -1
	draft_value["division_mass"] = 0.05
	draft_value["mode_max_divisions"] = int(GENOME_SCRIPT.get_script_constant_map().get("MAX_GENE_DIVISIONS", 8))
	draft_value["child3"] = 4
	draft_value["child4"] = 10
	draft_value["child3_angle"] = 0.5
	draft_value["child4_angle"] = 0.75
	draft_value["split_mass"] = 0.5
	return draft_value

static func default_dev_program() -> Array[Dictionary]:
	# v0.15.0 默认基因模式：不写指令。连接由黏附素决定，分化由 child_types 决定。
	# 返回空数组；dev_program 仅用于读取 v0.14.x 及更早存档。
	return []

static func gene_help_text() -> String:
	return (
		"基因驱动发育（模仿 Cell Lab Macro，无指令序列）\n"
		+ "① 一个基因组由多个「模式」组成（左栏列表，默认 1 个 M1 光合自分裂模式）。每个模式独立保存细胞类型、行为、两个子代、连接/镜像/角度、分裂质量与特殊控制。\n"
		+ "② 分裂即分化：母细胞变成一个子代模式，新细胞是另一子代模式；每个模式只选择「子代 1 / 子代 2」。\n"
		+ "③ 发育预览里的细胞可点击，直接跳到它所属模式继续编辑。\n"
		+ "④ 连接由逐模式的黏附素与保留黏附素决定；连接传递率让相连细胞按能量差守恒转移，生态报告会显示转出/转入。\n"
		+ "⑤ v0.18.0：个体最大细胞数默认 -1（无限），不再有 8 细胞硬上限；全局仍受 8000 容量保护。逐模式可设连接数抑制分裂与端粒/谱系分裂次数。\n"
		+ "⑥ Macro 40 Gene 槽/完整行为总线未穷尽；本页字段只作为版本化追加写入 payload/schema，不进冻结 GNP1。"
	)

## 分裂模板：每条 DIVIDE 增加 1 个细胞；a=被分裂的母细胞索引，b=角度(0..255→0..360°)，
## c=亲子间距（世界单位，至少 2×静息半径，默认静态模板用 14）。
static func division_template(divide_count: int) -> Array[Dictionary]:
	var count: int = clampi(divide_count, 0, 8)
	var program: Array[Dictionary] = []
	# 始终从 0 号（合子）分裂，保持亲子链最短，避免引用还不存在的细胞索引。
	for i in range(count):
		program.append({"opcode": 0, "a": 0, "b": int(256 * i / maxi(1, count)) % 256, "c": 14})
	return program

static func instruction_help_text() -> String:
	return (
		"指令集（dev_program 从上到下按 tick 顺序执行，不做并行）\n"
		+ "① DIVIDE 分裂：a=被分裂的细胞索引（从 0 合子开始）；b=分裂角度 0–255（0=向右，64=向下，128=向左，192=向上）；c=亲子间距（世界单位，建议 14，太小会重叠）。每 1 条 DIVIDE 多 1 个细胞。\n"
		+ "② DIFFERENTIATE 分化：a=细胞索引；b=目标类型（光合 4、硝化 10 等，见右栏「细胞类型」）；c 保留。\n"
		+ "③ LINK 连接：a/b=两个细胞索引；c=连接静息长度（14 起）。不填连接也能分裂，只是不构成协作体。\n"
		+ "不会分裂最常见原因：dev_program 里没有 DIVIDE，或只改了草案没点「装载合成器」并在皿内点击放置。用上面「分裂×1」模板即可立刻验证。"
	)

func _make_button(text_value: String, tip: String) -> Button:
	var button: Button = Button.new()
	button.text = text_value
	button.tooltip_text = tip
	button.custom_minimum_size = Vector2(84, 28)
	return button

func _make_section_title(text_value: String) -> Label:
	var label: Label = Label.new()
	label.text = text_value
	label.add_theme_font_size_override("font_size", 14)
	return label

func _build_ui() -> void:
	if _content == null:
		return
	_preview_sync_timer = Timer.new()
	_preview_sync_timer.name = "PreviewSyncTimer"
	_preview_sync_timer.one_shot = true
	_preview_sync_timer.wait_time = 0.25
	_preview_sync_timer.timeout.connect(_sync_preview)
	add_child(_preview_sync_timer)
	var title: Label = _make_section_title("细胞编辑 · CELL EDITOR · 参考 Cell Lab / Macro")
	_content.add_child(title)

	# 顶部工具条：呼吸方式 + 模板 + Apply（写入仍只经 CommandBus）。
	# 表现类型不再单独选择：真相源是当前模式的「细胞类型」，由右栏 Macro Draft 编辑。
	var toolbar: HBoxContainer = HBoxContainer.new()
	toolbar.add_theme_constant_override("separation", 6)
	var respiration_label: Label = Label.new()
	respiration_label.text = "呼吸"
	_respiration_option = OptionButton.new()
	_respiration_option.custom_minimum_size = Vector2(84, 0)
	for name_value in RESPIRATION:
		_respiration_option.add_item(name_value)
	_respiration_option.selected = 1
	_respiration_option.item_selected.connect(_on_respiration_selected)
	toolbar.add_child(respiration_label)
	toolbar.add_child(_respiration_option)
	var template_row: HBoxContainer = HBoxContainer.new()
	template_row.name = "TemplateRow"
	template_row.add_theme_constant_override("separation", 6)
	var template_label: Label = Label.new()
	template_label.text = "模板"
	template_label.tooltip_text = "一键装载常用发育程序；装载后仍需点「装载合成器」并在皿内点击放置"
	template_row.add_child(template_label)
	var presets: Array = [
		["单细胞", "0 次分裂：只有合子，不会发育出多细胞", 0],
		["分裂×1", "1 条 DIVIDE → 2 细胞（最容易验证分裂）", 1],
		["分裂×2", "2 条 DIVIDE → 3 细胞", 2],
		["分裂×3", "3 条 DIVIDE → 4 细胞", 3],
	]
	for preset in presets:
		var preset_button: Button = _make_button(str(preset[0]), str(preset[1]))
		preset_button.name = "Preset_%d" % int(preset[2])
		preset_button.pressed.connect(_on_load_division_template.bind(int(preset[2])))
		template_row.add_child(preset_button)
	var template_button: Button = _make_button("4 细胞模板", "装载 4 细胞协作体 dev_program（含分化与连接）")
	template_button.pressed.connect(_on_load_template)
	template_row.add_child(template_button)
	_content.add_child(template_row)

	var apply_button: Button = _make_button("装载合成器", "写入草案 → GameHUD → CommandBus；皿内点击放置")
	apply_button.pressed.connect(_on_apply)
	var default_button: Button = _make_button("恢复默认", "恢复 4 细胞模板草案")
	default_button.pressed.connect(_on_default)
	var close_button: Button = _make_button("关闭", "关闭面板")
	close_button.pressed.connect(func() -> void: visible = false)
	for button in [apply_button, default_button, close_button]:
		toolbar.add_child(button)
	_content.add_child(toolbar)

	# 主体三栏（v0.27.0：删除顶部长篇说明，减少滚动；字段含义见各控件 tooltip）。
	var body: HSplitContainer = HSplitContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.custom_minimum_size = Vector2(0, 420)
	body.add_child(_build_left_panel())
	body.add_child(_build_center_panel())
	body.add_child(_build_right_panel())
	_content.add_child(body)

	# 底部时间轴。
	var timeline_panel: PanelContainer = PanelContainer.new()
	timeline_panel.name = "DevTimelinePanel"
	timeline_panel.custom_minimum_size = Vector2(0, 96)
	var timeline_margin: MarginContainer = MarginContainer.new()
	timeline_margin.add_theme_constant_override("margin_left", 8)
	timeline_margin.add_theme_constant_override("margin_top", 6)
	timeline_margin.add_theme_constant_override("margin_right", 8)
	timeline_margin.add_theme_constant_override("margin_bottom", 6)
	var timeline_box: VBoxContainer = VBoxContainer.new()
	var timeline_title: Label = Label.new()
	timeline_title.text = "DEV TIMELINE · 指令按 tick 顺序执行 · 仅 UI 表达，不缩放 dt"
	timeline_title.add_theme_font_size_override("font_size", 12)
	_timeline_rows = HBoxContainer.new()
	_timeline_rows.add_theme_constant_override("separation", 4)
	var timeline_scroll: ScrollContainer = ScrollContainer.new()
	timeline_scroll.name = "TimelineScroll"
	timeline_scroll.custom_minimum_size = Vector2(0, 52)
	timeline_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	timeline_scroll.add_child(_timeline_rows)
	timeline_box.add_child(timeline_title)
	timeline_box.add_child(timeline_scroll)
	timeline_margin.add_child(timeline_box)
	timeline_panel.add_child(timeline_margin)
	_content.add_child(timeline_panel)

	_status_label = Label.new()
	_status_label.text = "左栏基因槽/分化程序 → 中栏参数 → 右栏规格 → 底部时间轴；Apply 后经 CommandBus 落地。"
	_content.add_child(_status_label)

## v0.82.0 / D1+D2：形态模板 + 基因组问题列表。放在左栏最上方，编辑时随时可见。
func _build_template_and_check() -> Control:
	var box: VBoxContainer = VBoxContainer.new()
	box.add_child(_make_section_title("TEMPLATE · 形态模板（一键生成）"))
	var grid: GridContainer = GridContainer.new()
	grid.columns = 3
	for kind_value in GENOME_SCRIPT.call("morphology_kinds") as Array:
		var kind: String = str(kind_value)
		var button: Button = Button.new()
		button.text = str(GENOME_SCRIPT.call("morphology_label", kind))
		button.tooltip_text = "生成一个 %s 的基因模式表（含个体规模上限）" % button.text
		button.pressed.connect(_on_template_pressed.bind(kind))
		grid.add_child(button)
	box.add_child(grid)

	box.add_child(_make_section_title("CHECK · 基因组问题"))
	_issue_label = Label.new()
	_issue_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_issue_label.add_theme_font_size_override("font_size", 10)
	_issue_label.text = "未发现问题"
	box.add_child(_issue_label)
	_fix_button = Button.new()
	_fix_button.text = "一键修复"
	_fix_button.disabled = true
	_fix_button.pressed.connect(_on_fix_pressed)
	box.add_child(_fix_button)
	return box

func _on_template_pressed(kind: String) -> void:
	if draft == null:
		return
	var modes: Array = GENOME_SCRIPT.call("morphology_modes", kind) as Array
	if modes.is_empty():
		return
	var constants: Dictionary = (GENOME_SCRIPT as Script).get_script_constant_map()
	draft.set("flags", int(draft.get("flags")) | int(constants.get("FLAG_GENE_MODE", 2)))
	draft.call("set_modes", modes)
	# 细胞数由个体规模上限钉死 —— 基因模式下 max_divisions 不是分裂闸门。
	draft.set("max_cells_per_organism", int(GENOME_SCRIPT.call("morphology_cell_cap", kind)))
	var empty_program: Array[Dictionary] = []
	draft.set("dev_program", empty_program)
	_selected_instruction = 0
	_refresh_all()
	if _status_label != null:
		_status_label.text = "已套用模板「%s」：%d 个模式槽，个体上限 %d 细胞。" % [
			str(GENOME_SCRIPT.call("morphology_label", kind)), modes.size(),
			int(draft.get("max_cells_per_organism"))]

func _on_fix_pressed() -> void:
	if draft == null:
		return
	var fixes: int = int(GENOME_SCRIPT.call("repair", draft))
	_refresh_all()
	if _status_label != null:
		_status_label.text = "一键修复完成：改动 %d 项。" % fixes

func _refresh_issues() -> void:
	if _issue_label == null:
		return
	if draft == null:
		_issue_label.text = "（未载入基因组）"
		if _fix_button != null:
			_fix_button.disabled = true
		return
	var issues: Array = GENOME_SCRIPT.call("collect_issues", draft) as Array
	if issues.is_empty():
		_issue_label.text = "未发现问题"
		_issue_label.modulate = Color(0.62, 0.92, 0.66)
		if _fix_button != null:
			_fix_button.disabled = true
		return
	var lines: Array[String] = []
	for issue in issues:
		lines.append("• " + str(issue))
	_issue_label.text = "\n".join(lines)
	_issue_label.modulate = Color(1.0, 0.78, 0.42)
	if _fix_button != null:
		_fix_button.disabled = false

func _build_left_panel() -> Control:
	var panel: PanelContainer = PanelContainer.new()
	# v0.91.0：左栏只放模式槽/基因槽/程序，不再放预览与神经图，收窄到 232。
	panel.custom_minimum_size = Vector2(232, 0)
	var margin: MarginContainer = MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 8)
	margin.add_theme_constant_override("margin_top", 6)
	margin.add_theme_constant_override("margin_right", 8)
	margin.add_theme_constant_override("margin_bottom", 6)
	var box: VBoxContainer = VBoxContainer.new()
	# v0.91.0：模式槽放最上 —— 切换模式是最频繁的操作。
	box.add_child(_make_section_title("MODE · 模式槽（点击预览细胞也可跳转）"))
	box.add_child(_build_mode_bar())
	box.add_child(_build_template_and_check())
	box.add_child(_make_section_title("GENE SLOTS · 40 槽（前 8 槽 = GNP1 八性状）"))
	box.add_child(_build_gene_slots())
	box.add_child(_make_section_title("DEV · 分化程序 / 指令序列"))
	_tree_counter = Label.new()
	_tree_counter.text = "指令 0 / %d" % MAX_DEV_INSTRUCTIONS
	# 标题行：折叠按钮 + 计数，避免指令很多时把面板撑到超出屏幕。
	var tree_header: HBoxContainer = HBoxContainer.new()
	tree_header.name = "InstructionHeader"
	_tree_fold_button = _make_button("折叠指令", "折叠/展开指令序列（内容始终保留，只是不占纵向空间）")
	_tree_fold_button.custom_minimum_size = Vector2(96, 24)
	_tree_fold_button.pressed.connect(_on_toggle_tree_fold)
	tree_header.add_child(_tree_fold_button)
	tree_header.add_child(_tree_counter)
	box.add_child(tree_header)
	_tree_scroll = ScrollContainer.new()
	_tree_scroll.name = "InstructionScroll"
	_tree_scroll.custom_minimum_size = Vector2(0, 150)
	_tree_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tree_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_tree_rows = VBoxContainer.new()
	_tree_rows.name = "InstructionRows"
	_tree_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tree_scroll.add_child(_tree_rows)
	box.add_child(_tree_scroll)
	var actions: HBoxContainer = HBoxContainer.new()
	actions.name = "InstructionActions"
	var add_button: Button = _make_button("+ 指令", "追加一条 DIVIDE（旧存档模式）")
	add_button.pressed.connect(_on_add_instruction)
	var up_button: Button = _make_button("↑", "上移选中指令")
	up_button.pressed.connect(_on_move_up)
	var down_button: Button = _make_button("↓", "下移选中指令")
	down_button.pressed.connect(_on_move_down)
	var remove_button: Button = _make_button("×", "删除选中指令")
	remove_button.pressed.connect(_on_remove_instruction)
	for button in [add_button, up_button, down_button, remove_button]:
		actions.add_child(button)
	box.add_child(actions)
	var note: Label = Label.new()
	note.name = "DevLegacyNote"
	note.text = "Cell Lab：Cell.I[40] 运行时 40 槽；本项目 GNP1 冻结，以基因模式为真相源。"
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.add_theme_font_size_override("font_size", 10)
	box.add_child(note)

	# v0.82.1：左栏/中栏原先没有滚动容器，内容高度会把整个面板撑到超出窗口
	# （窗口 1080×700 时面板被顶到 y<0，标题栏与关闭按钮直接看不见）。
	# 照右栏的做法包一层 ScrollContainer：内容在栏内滚动，面板本身跟随窗口。
	box.add_child(_make_section_title("PARAM · GNP1 八性状"))

	var legacy_params: VBoxContainer = VBoxContainer.new()
	legacy_params.name = "LegacyInstructionParams"
	_param_opcode = OptionButton.new()
	for name_value in OPCODE_NAMES:
		_param_opcode.add_item(name_value)
	_param_opcode.item_selected.connect(_on_opcode_changed)
	legacy_params.add_child(_param_opcode)
	_param_hint = Label.new()
	_param_hint.add_theme_font_size_override("font_size", 10)
	legacy_params.add_child(_param_hint)
	_param_a = _make_operand_spin("a", 255)
	_param_b = _make_operand_spin("b", 255)
	_param_c = _make_operand_spin("c", 1023)
	legacy_params.add_child(_labeled_spin("a", _param_a))
	legacy_params.add_child(_labeled_spin("b", _param_b))
	legacy_params.add_child(_labeled_spin("c", _param_c))
	box.add_child(legacy_params)
	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(box)
	margin.add_child(scroll)
	panel.add_child(margin)
	return panel

## v0.67.0：神经权重页。选中一个节点 → 显示它的输入权重（隐层 10 个 / 输出 4 个）。
## 权重存 `draft.neural_weights`，建细胞时 `CellBehavior.initialize_weights` 优先用它，
## 因此玩家设计的策略会遗传给子代（不进 GNP1，见 Genome 字段注释）。
func _build_neural_section() -> Control:
	var box: VBoxContainer = VBoxContainer.new()
	# v0.91.5：标题行右侧放「弱连接过滤」开关 —— 300 多像素高时 64 条线会糊成一片。
	var header: HBoxContainer = HBoxContainer.new()
	var title: Label = _make_section_title("神经权重（10 → 4 → 6）")
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	_neural_filter_button = Button.new()
	_neural_filter_button.toggle_mode = true
	_neural_filter_button.button_pressed = true
	_neural_filter_button.add_theme_font_size_override("font_size", 9)
	_neural_filter_button.tooltip_text = "隐藏 |权重| 低于阈值的连线。当前选中的那条始终保留"
	_neural_filter_button.toggled.connect(_on_neural_filter_toggled)
	header.add_child(_neural_filter_button)
	box.add_child(header)
	_refresh_neural_filter_button()
	var graph_script: Script = load("res://scripts/ui/NeuralGraphView.gd") as Script
	_neural_graph = graph_script.new() as Control
	# v0.91.0：设计稿定的是 700×400。给最小高度，宽度随中栏；窗口够大时按比例放大。
	_neural_graph.custom_minimum_size = Vector2(0, 320)
	_neural_graph.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_neural_graph.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_neural_graph.connect("node_selected", Callable(self, "_on_neural_node_selected"))
	_neural_graph.connect("edge_selected", Callable(self, "_on_neural_edge_selected"))
	_neural_graph.call("set_weight_threshold", _neural_threshold)
	box.add_child(_neural_graph)
	_neural_hint = Label.new()
	_neural_hint.add_theme_font_size_override("font_size", 9)
	_neural_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_neural_hint)
	_neural_rows = VBoxContainer.new()
	box.add_child(_neural_rows)
	_rebuild_neural_rows()
	return box

## v0.69.0：点图上的节点 → 展开与它相连的权重。
## 输入节点看 4 条出边（到 h0..h3）；隐层节点看 10 条入边（来自 i0..i9）；
## 输出节点看 4 条入边（来自 h0..h3）。隐层的出边通过点输出节点访问。
func _on_neural_node_selected(column: int, index: int) -> void:
	# 节点与连线两套选中互斥：点节点就回到「看这一组权重」。
	_neural_edge_layer = -1
	_neural_column = column
	_neural_index = index
	_rebuild_neural_rows()

## v0.91.5：点中一条连线 → 只显示这一条权重的滑块。
func _on_neural_edge_selected(layer: int, from_index: int, to_index: int) -> void:
	_neural_edge_layer = layer
	_neural_edge_from = from_index
	_neural_edge_to = to_index
	if layer >= 0:
		_neural_column = -1
		_neural_index = -1
	_rebuild_neural_rows()

func _on_neural_filter_toggled(pressed: bool) -> void:
	_neural_threshold = 0.3 if pressed else 0.0
	_refresh_neural_filter_button()
	if _neural_graph != null:
		_neural_graph.call("set_weight_threshold", _neural_threshold)

func _refresh_neural_filter_button() -> void:
	if _neural_filter_button == null:
		return
	_neural_filter_button.text = "过滤 |w|>0.3" if _neural_threshold > 0.0 else "显示全部"
	_neural_filter_button.tooltip_text = (
		"已隐藏 |权重| < 0.3 的连线（当前选中的那条始终保留）"
		if _neural_threshold > 0.0 else "显示全部 64 条连线")

func _neural_edge_label() -> String:
	if _neural_edge_layer == 0:
		return "%s → h%d" % [NEURAL_INPUT_NAMES[_neural_edge_from], _neural_edge_to]
	if _neural_edge_layer == 1:
		return "h%d → %s" % [_neural_edge_from, NEURAL_OUTPUT_NAMES[_neural_edge_to]]
	return "—"

func _neural_weight_index(offset: int) -> int:
	# v0.91.5：选中单条连线时只有一行，索引与 offset 无关。
	if _neural_edge_layer == 0:
		return _neural_edge_to * NEURAL_INPUT_COUNT + _neural_edge_from
	if _neural_edge_layer == 1:
		return (NEURAL_HIDDEN_COUNT * NEURAL_INPUT_COUNT
			+ _neural_edge_to * NEURAL_HIDDEN_COUNT + _neural_edge_from)
	match _neural_column:
		0:
			# 输入 index → h{offset}
			return offset * NEURAL_INPUT_COUNT + _neural_index
		1:
			# 隐层 index ← i{offset}
			return _neural_index * NEURAL_INPUT_COUNT + offset
		_:
			# 输出 index ← h{offset}
			return NEURAL_HIDDEN_COUNT * NEURAL_INPUT_COUNT + _neural_index * NEURAL_HIDDEN_COUNT + offset

func _rebuild_neural_rows() -> void:
	if _neural_rows == null:
		return
	for child in _neural_rows.get_children():
		child.queue_free()
	_neural_sliders.clear()
	_neural_value_labels.clear()
	_neural_spins.clear()
	var edge_mode: bool = _neural_edge_layer >= 0
	var is_hidden: bool = _neural_column == 1
	var count: int = 1 if edge_mode else (NEURAL_INPUT_COUNT if is_hidden else NEURAL_HIDDEN_COUNT)
	if _neural_hint != null:
		if edge_mode:
			_neural_hint.text = "已选中单条连线「%s」— 拖滑块只改这一条；点空白处回到按节点查看" % _neural_edge_label()
		elif _neural_column == 0:
			_neural_hint.text = "输入「%s」到 4 个隐层节点的权重" % NEURAL_INPUT_NAMES[_neural_index]
		elif _neural_column == 1:
			_neural_hint.text = "隐层 h%d 从 10 个输入接收的权重" % _neural_index
		else:
			_neural_hint.text = "输出「%s」从 4 个隐层节点接收的权重" % NEURAL_OUTPUT_NAMES[_neural_index]
	for k in range(count):
		var row: HBoxContainer = HBoxContainer.new()
		var label: Label = Label.new()
		if edge_mode:
			label.text = _neural_edge_label()
		elif is_hidden:
			label.text = "← " + NEURAL_INPUT_NAMES[k]
		else:
			label.text = "→ h%d" % k
		label.custom_minimum_size = Vector2(110 if edge_mode else 84, 0)
		label.add_theme_font_size_override("font_size", 10)
		var slider: HSlider = HSlider.new()
		slider.min_value = -3.0
		slider.max_value = 3.0
		slider.step = 0.01
		slider.custom_minimum_size = Vector2(120, 0)
		slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		slider.value_changed.connect(_on_neural_slider_changed.bind(k))
		var spin: SpinBox = SpinBox.new()
		spin.min_value = -3.0
		spin.max_value = 3.0
		spin.step = 0.01
		spin.allow_greater = false
		spin.allow_lesser = false
		spin.custom_minimum_size = Vector2(76, 0)
		spin.value_changed.connect(_on_neural_spin_changed.bind(k))
		row.add_child(label)
		row.add_child(slider)
		row.add_child(spin)
		_neural_rows.add_child(row)
		_neural_sliders.append(slider)
		_neural_spins.append(spin)
	_refresh_neural_rows()

func _on_neural_slider_changed(value: float, offset: int) -> void:
	_apply_neural_weight(value, offset, true)

func _on_neural_spin_changed(value: float, offset: int) -> void:
	_apply_neural_weight(value, offset, false)

## v0.70.0：滑块与输入框双向同步。用 `set_value_no_signal` 打断回环，
## 否则两边互相触发会无限递归。
func _apply_neural_weight(value: float, offset: int, from_slider: bool) -> void:
	if draft == null:
		return
	var weights: PackedFloat32Array = draft.get("neural_weights")
	if weights.size() != NEURAL_WEIGHT_COUNT:
		weights.resize(NEURAL_WEIGHT_COUNT)
		weights.fill(0.0)
	weights[_neural_weight_index(offset)] = value
	draft.set("neural_weights", weights)
	if from_slider:
		if offset < _neural_spins.size():
			_neural_spins[offset].set_value_no_signal(value)
	else:
		if offset < _neural_sliders.size():
			_neural_sliders[offset].set_value_no_signal(value)
	if offset < _neural_value_labels.size():
		_neural_value_labels[offset].text = "%.2f" % value
	if _neural_graph != null:
		_neural_graph.call("set_weights", weights)

func _refresh_neural_rows() -> void:
	if draft == null:
		return
	var weights: PackedFloat32Array = draft.get("neural_weights")
	if _neural_graph != null:
		_neural_graph.call("set_weights", weights)
		_neural_graph.call("set_selection", _neural_column, _neural_index)
		_neural_graph.call("set_edge_selection", _neural_edge_layer, _neural_edge_from, _neural_edge_to)
	if _neural_sliders.is_empty():
		return
	for offset in range(_neural_sliders.size()):
		var index: int = _neural_weight_index(offset)
		var value: float = float(weights[index]) if index < weights.size() else 0.0
		_neural_sliders[offset].set_value_no_signal(value)
		if offset < _neural_spins.size():
			_neural_spins[offset].set_value_no_signal(value)
		if offset < _neural_value_labels.size():
			_neural_value_labels[offset].text = "%.2f" % value

## Cell Lab 的 40 Gene 槽在本项目只做可视化：前 8 槽对应 GNP1 八性状，
## 后 32 槽是只读占位（GNP1 冻结，不臆造字段、不写入编码）。
func _build_gene_slots() -> Control:
	var grid: GridContainer = GridContainer.new()
	grid.columns = 8
	grid.add_theme_constant_override("h_separation", 3)
	grid.add_theme_constant_override("v_separation", 3)
	for i in range(GENE_SLOT_COUNT):
		var slot: PanelContainer = PanelContainer.new()
		slot.custom_minimum_size = Vector2(28, 22)
		var label: Label = Label.new()
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.add_theme_font_size_override("font_size", 9)
		if i < TRAITS.size():
			label.text = TRAITS[i]
			label.tooltip_text = "GNP1 性状 %d · 在中栏滑块编辑" % i
		else:
			label.text = "—"
			label.tooltip_text = "GNP1 冻结：Cell Lab 专有第 %d 槽，本项目不写入" % i
		slot.add_child(label)
		_gene_slot_labels.append(label)
		grid.add_child(slot)
	return grid

func _refresh_gene_slots() -> void:
	if draft == null or _gene_slot_labels.is_empty():
		return
	var traits: PackedByteArray = draft.get("traits")
	for i in range(mini(_gene_slot_labels.size(), TRAITS.size())):
		_gene_slot_labels[i].text = "%s %d" % [TRAITS[i], int(traits[i]) if i < traits.size() else 0]

func _build_center_panel() -> Control:
	var panel: PanelContainer = PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var margin: MarginContainer = MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 8)
	margin.add_theme_constant_override("margin_top", 6)
	margin.add_theme_constant_override("margin_right", 8)
	margin.add_theme_constant_override("margin_bottom", 6)
	var box: VBoxContainer = VBoxContainer.new()
	box.add_child(_make_section_title("GENOME PREVIEW · 发育预览"))
	_genome_preview = (GENOME_PREVIEW_SCENE as PackedScene).instantiate()
	_genome_preview.name = "GenomePreview"
	if _genome_preview.has_signal("mode_selected") and not _genome_preview.is_connected("mode_selected", Callable(self, "_on_preview_mode_selected")):
		_genome_preview.connect("mode_selected", Callable(self, "_on_preview_mode_selected"))
	# v0.91.0：预览固定 300 高，占据中栏上半；下半留给神经权重。
	_genome_preview.custom_minimum_size = Vector2(0, 280)
	box.add_child(_genome_preview)
	box.add_child(_build_neural_section())
	# v0.82.1：左栏/中栏原先没有滚动容器，内容高度会把整个面板撑到超出窗口
	# （窗口 1080×700 时面板被顶到 y<0，标题栏与关闭按钮直接看不见）。
	# 照右栏的做法包一层 ScrollContainer：内容在栏内滚动，面板本身跟随窗口。
	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(box)
	margin.add_child(scroll)
	panel.add_child(margin)
	return panel

func _make_operand_spin(key: String, maximum: int) -> SpinBox:
	var spin: SpinBox = SpinBox.new()
	spin.min_value = 0.0
	spin.max_value = float(maximum)
	spin.step = 1.0
	spin.custom_minimum_size = Vector2(96, 0)
	spin.set_meta("operand_key", key)
	spin.value_changed.connect(_on_operand_changed.bind(key))
	return spin

func _labeled_spin(label_text: String, spin: SpinBox) -> HBoxContainer:
	var row: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	label.text = label_text
	label.custom_minimum_size = Vector2(24, 0)
	row.add_child(label)
	row.add_child(spin)
	return row

func _build_right_panel() -> Control:
	var panel: PanelContainer = PanelContainer.new()
	# v0.91.0：右栏接管八性状 + 全部模式参数。
	panel.custom_minimum_size = Vector2(348, 0)
	var margin: MarginContainer = MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 8)
	margin.add_theme_constant_override("margin_top", 6)
	margin.add_theme_constant_override("margin_right", 8)
	margin.add_theme_constant_override("margin_bottom", 6)
	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.name = "MacroReferenceScroll"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var box: VBoxContainer = VBoxContainer.new()
	box.add_child(_make_section_title("GNP1 八性状（染色体组型）"))
	for i in range(TRAITS.size()):
		var row: HBoxContainer = HBoxContainer.new()
		var label: Label = Label.new()
		label.text = TRAITS[i]
		label.custom_minimum_size = Vector2(64, 0)
		var slider: HSlider = HSlider.new()
		slider.min_value = 0.0
		slider.max_value = 255.0
		slider.step = 1.0
		slider.custom_minimum_size = Vector2(180, 0)
		slider.value_changed.connect(_on_trait_changed.bind(i))
		var value_label: Label = Label.new()
		value_label.custom_minimum_size = Vector2(36, 0)
		row.add_child(label)
		row.add_child(slider)
		row.add_child(value_label)
		box.add_child(row)
		_trait_sliders.append(slider)
		_trait_labels.append(value_label)

	box.add_child(_make_section_title("MACRO DRAFT · 发育字段草案（不写 GNP1）"))
	var note: Label = Label.new()
	note.text = "以下控件对应 Cell Lab Macro 的 Gene 字段与子代设置；当前仅存本页草案，Apply 不会写入冻结 GNP1 或确定性 hash。"
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.add_theme_font_size_override("font_size", 10)
	box.add_child(note)

	box.add_child(_make_section_title("SCALE · 个体规模 / 谱系限制（v0.18.0）"))
	box.add_child(_make_macro_slider("max_cells_per_organism", "个体最大细胞数", -1.0, 64.0, 1.0,
		"-1 = 无限；>=2 才作为个体上限。全局仍受 8000 细胞容量保护。", 0))
	box.add_child(_make_macro_slider("link_division_limit", "连接数抑制分裂", -1.0, 16.0, 1.0,
		"当前模式细胞连接数 >= 该值即停止分裂；-1 = 不抑制（旧行为）。", 0))
	box.add_child(_make_macro_slider("telomere", "端粒 / 谱系分裂次数", -1.0, 80.0, 1.0,
		"-1 = 无限；有限值只允许 5/10/20/40/80。每次分裂母子同减，归零死亡。", 0))

	box.add_child(_make_section_title("TYPE / ADHESIN · 当前模式类型与黏附"))
	box.add_child(_make_macro_type_option("cell_type", "细胞类型", "spinner_types → Gene.C"))
	box.add_child(_make_macro_check("make_glue", "生成黏附素", "checkbox_make_glue → Gene.E；本项目 v0.14.1 写入 flags bit0：子代自动连接，无需 LINK 指令"))
	box.add_child(_make_macro_check("link_keep_mother", "旧连接归母", "Gene.m：分裂时按方向点积把旧连接重分配给母细胞（v0.29.0）"))
	box.add_child(_make_macro_check("link_keep_child", "旧连接归子", "Gene.n：分裂时按方向点积把旧连接重分配给新细胞（v0.29.0）"))
	box.add_child(_make_macro_check("stay_alive", "保持存活", "checkbox_stay_alive → Gene.H"))
	box.add_child(_make_macro_check("initial", "初始细胞", "radio_initial → Gene.I"))

	box.add_child(_make_section_title("CHILD 1 / 2 · 子代模式（类型跟随目标模式）"))
	for child_index in range(1, 3):
		# Cell Lab Gene 没有独立「子代类型」：f778r/s 指向 Gene 槽，子代类型 = 目标槽的 o0。
		box.add_child(_make_macro_mode_option("child%d_mode" % child_index, "子代 %d 模式" % child_index, "选择该子代进入哪个模式槽；类型取该模式的「细胞类型」"))
		# v0.51.0：分裂后朝向是「这一个子代」的属性，放进各自的子代段，不再堆在最下面。
		box.add_child(_make_macro_check("child%d_glue" % child_index, "子代 %d 额外建连" % child_index,
			"版本化追加开关，缺省关闭。黏附以「生成黏附素」（Gene.l）为准；勾选后即使未生成黏附素也为该子代建连"))
		box.add_child(_make_macro_check("child%d_mirror" % child_index, "子代 %d 镜像角度" % child_index,
			"子代 %d 的朝向与分裂轴取相反方向（Gene.q/r 语义）" % child_index))
		if child_index == 1:
			box.add_child(_make_macro_slider("split_angle", "子代1分裂后朝向（Gene.e）", 0.0, 360.0, 1.0,
				"子代1（留在母细胞索引、进入「子代1模式」的那一个）分裂后朝向 = 分裂轴 + 该偏转。只旋转朝向，不改变两个子代的位置排布。", 0, 360.0))
		else:
			box.add_child(_make_macro_slider("split_angle2", "子代2分裂后朝向（Gene.f）", 0.0, 360.0, 1.0,
				"子代2（新建细胞、进入「子代2模式」的那一个）分裂后朝向 = 分裂轴 + 该偏转。只旋转朝向，不改变两个子代的位置排布。", 0, 360.0))

	box.add_child(_make_section_title("GENE · 当前模式分裂规则（无指令序列）"))
	box.add_child(_make_macro_slider("child2_angle", "分裂轴角度（Gene.d）", 0.0, 360.0, 1.0,
		"相对**母细胞当前朝向**的分裂轴偏转。0° = 沿母细胞朝向直分，链条会延续成一条长带；90° = 转直角。", 0, 360.0))
	box.add_child(_make_macro_slider("division_mass", "分裂质量（能量阈值）", 0.05, 100.0, 0.05,
		"Gene.b：该模式细胞能量达到该值即分裂。", 2))
	box.add_child(_make_macro_slider("split_ratio", "分裂质量比（母细胞保留）", 0.05, 0.95, 0.01,
		"Gene.c：亲子能量按此比例分配，子代获得 1-ratio。", 2))
	box.add_child(_make_macro_slider("mode_max_divisions", "本模式最大分裂层数", 0.0, 8.0, 1.0,
		"该模式最多再分裂几层；0 表示终末模式。个体总细胞数由上方「个体最大细胞数」约束。", 0))

	box.add_child(_make_section_title("SPLIT · Macro 参考字段（仅草案）"))
	box.add_child(_make_macro_slider("split_mass", "分裂质量（Macro 比例）", 0.0, 1.0, 0.01, "seek_mass → splitMassFraction(Gene)，仅草案", 2))
	box.add_child(_make_macro_check("invert_split_mass", "反转分裂质量", "check_invert_split_mass → Gene.f768h，仅草案"))

	box.add_child(_make_section_title("PHENOTYPE · Macro 表型字段（v0.16.0 基因模式生效）"))
	box.add_child(_make_macro_slider("nutrition_priority", "营养优先级", 0.0, 1.0, 0.01,
		"seek_prio → Gene.f773m（运行时消费点未证实）；本项目调异养/光合摄能权重，0.5 等价旧版。", 2))
	box.add_child(_make_macro_slider("transfer_rate", "连接传递率", 0.0, 1.0, 0.01,
		"v0.17.0：按当前模式决定连接内能量流速度；0 关闭转移，默认 0.12。", 2))
	box.add_child(_make_macro_slider("ratio", "子代比例 1", 0.0, 1.0, 0.01, "seek_ratio → Gene.f769i（仅草案；运行时用上方「分裂质量比」）", 2))
	box.add_child(_make_macro_slider("ratio2", "子代比例 2", 0.0, 1.0, 0.01, "seek_ratio2 → Gene.C（仅草案；运行时用上方「分裂质量比」）", 2))

	box.add_child(_make_section_title("PHYSICAL / COLOR · v0.16.0 已落地"))
	box.add_child(_make_macro_slider("stiffness", "细胞骨架强度", 0.0, 1.0, 0.01,
		"seek_stiff → Gene.f774n / Cell.a(6)：本项目映射接触分离系数，0.5 等价旧版。", 2))
	box.add_child(_make_macro_slider("cell_size", "细胞大小", 0.5, 2.0, 0.01,
		"Gene.z/A[6] 0.5–2；本项目为逐细胞半径倍率，物理与渲染共用。", 2))
	box.add_child(_make_macro_slider("max_connections", "最大连接数", 0.0, 16.0, 1.0,
		"Macro `Cell.l` 上限：分裂建连要求母/子各自 `< 20`；本项目取 0–16 且 0 表示禁止连接。", 0))
	box.add_child(_make_macro_slider("adhesion_strength", "黏附素强度", 0.0, 1.0, 0.01,
		"Macro 截图字段；本项目以连接存在与传递率表达，强度值仅草案/hash。", 2))
	box.add_child(_make_macro_slider("adhesion_length", "黏附素长度", 0.0, 1.0, 0.01,
		"Macro 截图字段；静息长度当前由亲子间距派生。", 2))
	box.add_child(_make_macro_slider("adhesion_stretch", "黏附素拉伸", 0.0, 1.0, 0.01,
		"Macro 截图字段；当前仅存模式草案，不臆造弹簧语义。", 2))
	box.add_child(_make_macro_slider("color_r", "颜色 R", 0.0, 1.0, 0.01, "Gene.a[3]：基因模式直接作为细胞基色（仅视图）。", 2))
	box.add_child(_make_macro_slider("color_g", "颜色 G", 0.0, 1.0, 0.01, "Gene.a[3]：基因模式直接作为细胞基色（仅视图）。", 2))
	box.add_child(_make_macro_slider("color_b", "颜色 B", 0.0, 1.0, 0.01, "Gene.a[3]：基因模式直接作为细胞基色（仅视图）。", 2))

	box.add_child(_make_section_title("REFERENCE · 证据边界"))
	var reference: Label = Label.new()
	reference.text = "\n".join([
		"40 Gene 槽：Cell.I[40]；仅前 8 槽映射 GNP1 八性状。",
		"信号 lane / 95 突变算子：APK 静态证据，未在本页展开编辑。",
		"On contact(Cell/Wall/Split)、Secretion：同属 Macro 专有字段。",
		"GNP1 / dev_program 仍是本项目唯一可落地真相源。",
	])
	reference.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	reference.add_theme_font_size_override("font_size", 10)
	box.add_child(reference)

	box.add_child(_make_section_title("发育规则摘要（来自 dev_program）"))
	var summary: Label = Label.new()
	summary.name = "RuleSummary"
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	summary.add_theme_font_size_override("font_size", 10)
	box.add_child(summary)
	_summary_label = summary
	scroll.add_child(box)
	margin.add_child(scroll)
	panel.add_child(margin)
	_refresh_macro_controls()
	return panel

func _make_macro_section_label(text_value: String) -> Label:
	return _make_section_title(text_value)

## v0.17.0：模式槽列表。每次切换先把当前控件值写回槽，再载入另一槽，避免串数据。
func _build_mode_bar() -> Control:
	var box: VBoxContainer = VBoxContainer.new()
	var row: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	label.text = "模式"
	label.custom_minimum_size = Vector2(34, 0)
	_mode_option = OptionButton.new()
	_mode_option.custom_minimum_size = Vector2(150, 0)
	_mode_option.item_selected.connect(_on_mode_selected)
	row.add_child(label)
	row.add_child(_mode_option)
	var add_button: Button = _make_button("+ 模式", "追加一个模式槽（最多 %d）" % int(GENOME_SCRIPT.get_script_constant_map().get("MAX_GENOME_MODES", 16)))
	add_button.pressed.connect(_on_add_mode)
	var remove_button: Button = _make_button("− 模式", "删除当前模式槽（至少保留一个）")
	remove_button.pressed.connect(_on_remove_mode)
	row.add_child(add_button)
	row.add_child(remove_button)
	box.add_child(row)
	var name_row: HBoxContainer = HBoxContainer.new()
	var name_label: Label = Label.new()
	name_label.text = "名称"
	name_label.custom_minimum_size = Vector2(34, 0)
	_mode_name_edit = LineEdit.new()
	_mode_name_edit.custom_minimum_size = Vector2(150, 0)
	_mode_name_edit.text_changed.connect(_on_mode_name_changed)
	name_row.add_child(name_label)
	name_row.add_child(_mode_name_edit)
	box.add_child(name_row)
	_refresh_mode_bar()
	return box

func _make_macro_mode_option(key: String, label_text: String, tip: String) -> HBoxContainer:
	var row: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	label.text = label_text
	label.custom_minimum_size = Vector2(104, 0)
	label.tooltip_text = tip
	var option: OptionButton = OptionButton.new()
	option.custom_minimum_size = Vector2(130, 0)
	option.tooltip_text = tip
	option.item_selected.connect(_on_macro_option_changed.bind(key))
	_macro_controls[key] = {"mode_option": option}
	row.add_child(label)
	row.add_child(option)
	return row

func _make_macro_check(key: String, label_text: String, tip: String) -> CheckBox:
	var check: CheckBox = CheckBox.new()
	check.text = label_text
	check.tooltip_text = tip
	check.set_meta("macro_key", key)
	check.toggled.connect(_on_macro_bool_changed.bind(key))
	_macro_controls[key] = {"check": check}
	return check

func _make_macro_type_option(key: String, label_text: String, tip: String) -> HBoxContainer:
	var row: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	label.text = label_text
	label.custom_minimum_size = Vector2(104, 0)
	label.tooltip_text = tip
	var option: OptionButton = OptionButton.new()
	option.custom_minimum_size = Vector2(130, 0)
	option.tooltip_text = tip
	for entry in VISUALS.call("entries"):
		option.add_item("%d %s" % [int(entry.get("id", 0)), str(entry.get("label", "?"))])
	option.set_meta("macro_key", key)
	option.item_selected.connect(_on_macro_option_changed.bind(key))
	_macro_controls[key] = {"option": option}
	row.add_child(label)
	row.add_child(option)
	return row

## v0.51.0：`scale` 把「draft 存储单位」换成「UI 显示单位」。
## 分裂角度在 draft 里存 0..1 的 TAU 分数（Gene.d/e/f 语义），UI 用 0..360°，scale = 360。
func _make_macro_slider(key: String, label_text: String, minimum: float, maximum: float, step: float, tip: String, digits: int, scale: float = 1.0) -> HBoxContainer:
	var row: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	label.text = label_text
	label.custom_minimum_size = Vector2(104, 0)
	label.tooltip_text = tip
	var slider: HSlider = HSlider.new()
	slider.min_value = minimum
	slider.max_value = maximum
	slider.step = step
	slider.custom_minimum_size = Vector2(126, 0)
	slider.tooltip_text = tip
	slider.set_meta("macro_key", key)
	slider.value_changed.connect(_on_macro_value_changed.bind(key))
	var value_label: Label = Label.new()
	value_label.custom_minimum_size = Vector2(42, 0)
	_macro_controls[key] = {"slider": slider, "value_label": value_label, "digits": digits, "scale": scale}
	row.add_child(label)
	row.add_child(slider)
	row.add_child(value_label)
	return row

func _refresh_mode_bar() -> void:
	_refreshing_modes = true
	if _mode_option != null:
		_mode_option.clear()
		for i in range(_modes.size()):
			_mode_option.add_item(str((_modes[i] as Dictionary).get("name", "M%d" % (i + 1))))
		_selected_mode = clampi(_selected_mode, 0, maxi(0, _modes.size() - 1))
		if _modes.is_empty():
			_mode_option.add_item("M1")
		_mode_option.select(_selected_mode)
	if _mode_name_edit != null:
		_mode_name_edit.text = str(_macro_draft.get("name", "M%d" % (_selected_mode + 1)))
	_refreshing_modes = false

func _on_mode_selected(index: int) -> void:
	_load_mode(index)

func _on_add_mode() -> void:
	var maximum: int = int(GENOME_SCRIPT.get_script_constant_map().get("MAX_GENOME_MODES", 16))
	if _modes.size() >= maximum:
		return
	_commit_current_mode()
	var created: Dictionary = GENOME_SCRIPT.call("default_mode", _modes.size())
	created["name"] = "M%d_Photo" % (_modes.size() + 1)
	_modes.append(created)
	_load_mode(_modes.size() - 1, false)
	_set_macro_status("mode")

func _on_remove_mode() -> void:
	if _modes.size() <= 1:
		return
	_commit_current_mode()
	var removed_index: int = _selected_mode
	_modes.remove_at(removed_index)
	# 子代模式引用按删除后的数组重编号：指向被删槽的回退到 0，后续槽索引前移。
	for mode_index in range(_modes.size()):
		var mode: Dictionary = _modes[mode_index]
		for key in ["child1_mode", "child2_mode"]:
			var reference: int = int(mode.get(key, 0))
			if reference == removed_index:
				mode[key] = 0
			elif reference > removed_index:
				mode[key] = reference - 1
	# 槽已删除，不能再提交旧 _macro_draft：否则会把旧槽写回越界索引并闪退。
	_load_mode(clampi(removed_index, 0, _modes.size() - 1), false)
	_set_macro_status("mode")

func _on_mode_name_changed(value: String) -> void:
	if _refreshing_modes:
		return
	_macro_draft["name"] = value
	if not _modes.is_empty():
		_modes[_selected_mode]["name"] = value
	_sync_macro_to_draft()
	_refresh_mode_bar()
	_sync_preview()
	_set_macro_status("mode")

## 供 GenomePreview 点击回调使用：跳到细胞所属模式槽。
func select_mode(index: int) -> void:
	_load_mode(index)

func _load_mode(index: int, commit_current: bool = true) -> void:
	if commit_current and not _modes.is_empty():
		_commit_current_mode()
	# 增删槽后不再提交旧草稿，但仍要把最新模式列表同步进 Genome 草案。
	if draft != null and not _modes.is_empty():
		draft.call("set_modes", _modes)
	_selected_mode = clampi(index, 0, maxi(0, _modes.size() - 1))
	if _modes.is_empty():
		_macro_draft = default_macro_draft()
	else:
		_macro_draft = (_modes[_selected_mode] as Dictionary).duplicate(true)
		_macro_draft["max_divisions"] = 3
		_macro_draft["mode_max_divisions"] = int((_modes[_selected_mode] as Dictionary).get("max_divisions", 1))
		_macro_draft["stiffness"] = float(_macro_draft.get("cell_stiffness", 0.5))
		var draft_cap: int = int(draft.get("max_cells_per_organism")) if draft != null else -1
		_macro_draft["max_cells_per_organism"] = clampi(draft_cap, -1, 64)
		for legacy_key in ["child3", "child4", "child3_angle", "child4_angle", "split_mass"]:
			if not _macro_draft.has(legacy_key):
				_macro_draft[legacy_key] = default_macro_draft().get(legacy_key, 0)
	_refresh_mode_bar()
	_refresh_macro_controls()
	_sync_preview()
	if _status_label != null:
		_status_label.text = "已切换到模式 %d：%s（点击预览细胞可直接跳到对应模式）" % [
			_selected_mode + 1, str(_macro_draft.get("name", "?"))]

func _on_preview_mode_selected(mode_index: int) -> void:
	if mode_index < 0 or mode_index >= _modes.size():
		return
	select_mode(mode_index)

func _refresh_macro_controls() -> void:
	for key in MACRO_FIELD_KEYS:
		if not _macro_draft.has(key) or not _macro_controls.has(key):
			continue
		var control: Dictionary = _macro_controls[key]
		var value: Variant = _macro_draft[key]
		if control.has("check"):
			(control["check"] as CheckBox).set_pressed_no_signal(bool(value))
		elif control.has("mode_option"):
			var option: OptionButton = control["mode_option"] as OptionButton
			option.clear()
			for i in range(maxi(1, _modes.size())):
				option.add_item(str((_modes[i] as Dictionary).get("name", "M%d" % (i + 1))) if i < _modes.size() else "M%d" % (i + 1))
			option.select(clampi(int(value), 0, option.item_count - 1))
		elif control.has("option"):
			(control["option"] as OptionButton).select(clampi(int(value), 0, (control["option"] as OptionButton).item_count - 1))
		elif control.has("slider"):
			var slider: HSlider = control["slider"] as HSlider
			var unit_scale: float = float(control.get("scale", 1.0))
			var shown: float = float(value) * unit_scale
			slider.set_value_no_signal(shown)
			(control["value_label"] as Label).text = _format_macro_value(key, shown, int(control.get("digits", 2)))
	# v0.18.0：个体上限不在 MACRO_FIELD_KEYS（它是 Genome 顶层字段），单独刷新。
	_refresh_scale_control()

## v0.18.0：个体上限是 Genome 顶层字段，不属于模式槽，需单独刷新控件。
func _refresh_scale_control() -> void:
	var key: String = "max_cells_per_organism"
	var control: Dictionary = _macro_controls.get(key, {})
	if not control.has("slider"):
		return
	var value: float = float(_macro_draft.get(key, -1))
	(control["slider"] as HSlider).set_value_no_signal(value)
	(control["value_label"] as Label).text = _format_macro_value(key, value, int(control.get("digits", 0)))

const INTEGER_MACRO_KEYS: Array[String] = ["max_connections", "mode_max_divisions", "max_cells_per_organism", "link_division_limit", "telomere"]
const DEGREE_KEYS: Array[String] = ["child2_angle", "split_angle", "split_angle2"]

func _format_macro_value(key: String, value: float, digits: int) -> String:
	if key in DEGREE_KEYS:
		return "%s°" % String.num(value, digits)
	return String.num(value, digits)

func _on_macro_bool_changed(value: bool, key: String) -> void:
	_macro_draft[key] = value
	_sync_macro_to_draft()
	_set_macro_status(key)
	_queue_preview_sync()

func _queue_preview_sync() -> void:
	if _preview_sync_timer != null and is_instance_valid(_preview_sync_timer):
		_preview_sync_timer.start()

## v0.17.0：把当前模式控件写回模式槽，并同步顶层兼容字段。
## bit0 = 黏附素自动连接；bit1 = 基因模式。modes 只在基因模式下参与 hash。
func _sync_macro_to_draft() -> void:
	if draft == null:
		return
	_commit_current_mode()

func _commit_current_mode() -> void:
	if draft == null:
		return
	var constants: Dictionary = (GENOME_SCRIPT as Script).get_script_constant_map()
	var global_divisions: int = clampi(int(round(float(_macro_draft.get("max_divisions", 3)))), 0, 8)
	var mode_data: Dictionary = _macro_draft.duplicate(true)
	mode_data["max_divisions"] = clampi(int(round(float(_macro_draft.get("mode_max_divisions", 1)))), 0, int(constants.get("MAX_GENE_DIVISIONS", 8)))
	if _macro_draft.has("stiffness"):
		mode_data["cell_stiffness"] = _macro_draft["stiffness"]
	var normalized: Dictionary = GENOME_SCRIPT.call("normalized_mode", mode_data, _selected_mode)
	if _modes.is_empty():
		_modes.append(normalized)
	else:
		_modes[_selected_mode] = normalized
	draft.call("set_modes", _modes)
	for key in normalized:
		if key != "max_divisions":
			_macro_draft[key] = normalized[key]
	_macro_draft["max_divisions"] = global_divisions
	_macro_draft["mode_max_divisions"] = int(normalized.get("max_divisions", 1))
	_macro_draft["stiffness"] = float(normalized.get("cell_stiffness", 0.5))

	var glue_flag: int = int(constants.get("FLAG_GLUE_LINKS", 1))
	var gene_flag: int = int(constants.get("FLAG_GENE_MODE", 2))
	var flags_value: int = gene_flag
	if bool(normalized.get("make_glue", false)):
		flags_value |= glue_flag
	draft.set("flags", flags_value)
	# 顶层字段保留给 v0.14–v0.16 存档/GNP1 兼容路径；运行时优先读当前模式槽。
	draft.set("division_mass", float(normalized.get("division_mass", 1.0)))
	draft.set("split_ratio", float(normalized.get("split_ratio", 0.5)))
	draft.set("max_divisions", global_divisions)
	# v0.18.0：个体规模是顶层字段，不属于任何模式槽；-1 表示无限，>=2 才作为上限。
	var cell_cap: int = clampi(int(round(float(_macro_draft.get("max_cells_per_organism", -1)))), -1, 64)
	draft.set("max_cells_per_organism", -1 if cell_cap < 2 else cell_cap)
	var child_types: PackedByteArray = PackedByteArray()
	var split_angles: PackedByteArray = PackedByteArray()
	# Cell Lab Gene.f778r/s/t/u 是 4 个子代 Gene 槽索引，没有独立子代类型；
	# 子代类型 = 目标模式自身的 o0/cell_type。旧 child_types 字节数组只作兼容投影。
	var child_slots: Array[int] = [
		clampi(int(normalized.get("child1_mode", 0)), 0, maxi(0, _modes.size() - 1)),
		clampi(int(normalized.get("child2_mode", 0)), 0, maxi(0, _modes.size() - 1)),
		clampi(int(normalized.get("child3_mode", 0)), 0, maxi(0, _modes.size() - 1)),
		clampi(int(normalized.get("child4_mode", 0)), 0, maxi(0, _modes.size() - 1)),
	]
	for slot in child_slots:
		var target_mode: Dictionary = GENOME_SCRIPT.call("get_mode", draft, slot)
		child_types.append(clampi(int(target_mode.get("cell_type", 0)), 0, 255))
	for child_index in range(1, 5):
		split_angles.append(clampi(int(round(clampf(float(_macro_draft.get("child%d_angle" % child_index, 0.0)), 0.0, 1.0) * 255.0)), 0, 255))
	draft.set("child_types", child_types)
	draft.set("split_angles", split_angles)
	draft.set("nutrition_priority", float(normalized.get("nutrition_priority", 0.5)))
	draft.set("cell_stiffness", float(normalized.get("cell_stiffness", 0.5)))
	draft.set("cell_size", float(normalized.get("cell_size", 1.0)))
	draft.set("max_connections", int(normalized.get("max_connections", 4)))
	draft.set("color_r", float(normalized.get("color_r", 0.36)))
	draft.set("color_g", float(normalized.get("color_g", 0.88)))
	draft.set("color_b", float(normalized.get("color_b", 0.75)))
	draft.set("transfer_rate", clampf(float(normalized.get("transfer_rate", 0.12)), 0.0, 1.0))
	# 基因模式下 dev_program 恒为空，指令仅存在于旧存档。
	draft.call("set_development_program", [])

func _on_macro_option_changed(index: int, key: String) -> void:
	_macro_draft[key] = index
	_sync_macro_to_draft()
	_set_macro_status(key)
	_queue_preview_sync()

func _on_macro_value_changed(value: float, key: String) -> void:
	var control: Dictionary = _macro_controls.get(key, {})
	# v0.51.0：滑块 UI 单位可以是度数（scale=360），draft 仍存 0..1 的 TAU 分数。
	var unit_scale: float = float(control.get("scale", 1.0))
	var stored_value: float = value / unit_scale if unit_scale != 1.0 else value
	if key in INTEGER_MACRO_KEYS:
		_macro_draft[key] = int(round(stored_value))
	else:
		_macro_draft[key] = stored_value
	if control.has("value_label"):
		(control["value_label"] as Label).text = _format_macro_value(key, value, int(control.get("digits", 2)))
	_sync_macro_to_draft()
	_set_macro_status(key)
	_queue_preview_sync()

func _set_macro_status(key: String) -> void:
	if _status_label == null:
		return
	if key == "make_glue":
		var on: bool = bool(_macro_draft.get("make_glue", false))
		_status_label.text = "生成黏附素%s：子代自动连接（写入 flags bit0，影响该基因组 hash）。" % ("已开启" if on else "已关闭")
		return
	if key == "mode" or key.begins_with("child") and (key.ends_with("_mode") or key.ends_with("_glue") or key.ends_with("_mirror")):
		_status_label.text = "模式槽已改：%s · 当前模式 %d，影响 hash；预览细胞可点击跳转。" % [key, _selected_mode + 1]
		return
	if key == "transfer_rate":
		_status_label.text = "连接传递率已改：%.2f · 相连细胞按能量差守恒转移，生态报告可看转出/转入。" % float(_macro_draft.get("transfer_rate", 0.0))
		return
	if key == "max_cells_per_organism":
		_status_label.text = "个体最大细胞数已改：%d · -1 无限；全局仍受 8000 细胞容量保护。" % int(_macro_draft.get(key, -1))
		return
	if key == "link_division_limit" or key == "telomere":
		_status_label.text = "谱系限制已改：%s=%d · 写入当前模式，影响 hash。" % [key, int(_macro_draft.get(key, -1))]
		return
	if key == "division_mass" or key == "split_ratio" or key == "max_divisions" or key.begins_with("child"):
		_status_label.text = "基因模式参数已改：%s · 写入 Genome（Cell Lab Gene.b/c/i/j），影响 hash。" % key
		return
	if key == "nutrition_priority" or key == "stiffness" or key == "cell_size" or key.begins_with("max_conn") or key.begins_with("min_conn") or key.begins_with("color_"):
		_status_label.text = "v0.16.0 表型已改：%s · 写入 Genome（不进 GNP1），影响 hash。" % key
		return
	_status_label.text = "Macro 草案已改：%s · 仅本页展示，不写 GNP1 / 确定性 hash。" % key

func get_macro_draft() -> Dictionary:
	return (_macro_draft as Dictionary).duplicate(true)

func get_modes() -> Array:
	return (_modes as Array).duplicate(true)

func get_selected_mode() -> int:
	return _selected_mode

func _refresh_all() -> void:
	_refresh_issues()
	_refresh_tree()
	_refresh_params()
	_refresh_traits()
	_refresh_macro_controls()
	_refresh_timeline()
	_refresh_summary()
	_sync_preview()

func _sync_preview() -> void:
	if _genome_preview == null or not _genome_preview.has_method("set_program"):
		return
	var gene_mode: bool = draft != null and bool((GENOME_SCRIPT as Script).call("is_gene_mode", draft))
	_genome_preview.call("set_program", _program(), _macro_draft, gene_mode, _modes)

func _program() -> Array:
	return [] if draft == null else draft.get("dev_program")

func _write_program(program: Array) -> void:
	if draft == null or not bool(draft.call("set_development_program", program)):
		return
	_selected_instruction = clampi(_selected_instruction, 0, maxi(0, program.size() - 1))
	_refresh_all()

func _on_toggle_tree_fold() -> void:
	_tree_folded = not _tree_folded
	if _tree_scroll != null:
		_tree_scroll.visible = not _tree_folded
	if _tree_fold_button != null:
		_tree_fold_button.text = "展开指令" if _tree_folded else "折叠指令"

func _refresh_tree() -> void:
	if _tree_rows == null:
		return
	if _tree_counter != null:
		_tree_counter.text = "指令 %d / %d" % [_program().size(), MAX_DEV_INSTRUCTIONS]
	if _tree_folded:
		# 折叠时不重建行内容：下次展开时 _refresh_tree 会按最新 program 重画。
		return
	for child in _tree_rows.get_children():
		child.queue_free()
	var program: Array = _program()
	if _tree_counter != null:
		_tree_counter.text = "指令 %d / %d" % [program.size(), MAX_DEV_INSTRUCTIONS]
	for i in range(program.size()):
		var instruction: Dictionary = program[i]
		var opcode: int = clampi(int(instruction.get("opcode", 0)), 0, OPCODE_SHORT.size() - 1)
		var button: Button = Button.new()
		button.text = "%02d · %s  a%d b%d c%d" % [i, OPCODE_SHORT[opcode],
			int(instruction.get("a", 0)), int(instruction.get("b", 0)), int(instruction.get("c", 0))]
		button.toggle_mode = true
		button.set_pressed_no_signal(i == _selected_instruction)
		button.set_meta("instruction_index", i)
		button.pressed.connect(_on_tree_selected.bind(i))
		_tree_rows.add_child(button)
	if program.is_empty():
		var empty_label: Label = Label.new()
		empty_label.text = "（无指令 · 单细胞合子）"
		_tree_rows.add_child(empty_label)

func _refresh_params() -> void:
	var program: Array = _program()
	if _selected_instruction < 0 or _selected_instruction >= program.size():
		if _param_opcode != null:
			_param_opcode.selected = -1
		return
	var instruction: Dictionary = program[_selected_instruction]
	var opcode: int = clampi(int(instruction.get("opcode", 0)), 0, OPCODE_NAMES.size() - 1)
	if _param_opcode != null:
		_param_opcode.set_item_text(opcode, OPCODE_NAMES[opcode])
		if _param_opcode.selected != opcode:
			_param_opcode.selected = opcode
	if _param_hint != null:
		_param_hint.text = _operand_hint(opcode) + "（a/b 0–255 · c 0–1023）"
	if _param_a != null:
		_param_a.set_value_no_signal(float(int(instruction.get("a", 0))))
	if _param_b != null:
		_param_b.set_value_no_signal(float(int(instruction.get("b", 0))))
	if _param_c != null:
		_param_c.set_value_no_signal(float(int(instruction.get("c", 0))))

func _operand_hint(opcode: int) -> String:
	match opcode:
		0: return "DIVIDE：a 母细胞索引 · b 角度(0..255) · c 亲子间距(建议14)"
		1: return "DIFFERENTIATE：a 细胞索引 · b 目标类型 · c 保留"
		2: return "LINK：a 细胞 A · b 细胞 B · c 静息长度"
		_: return "a / b / c"

func _refresh_traits() -> void:
	if draft == null:
		return
	var traits: PackedByteArray = draft.get("traits")
	for i in range(_trait_sliders.size()):
		var value: int = int(traits[i]) if i < traits.size() else 0
		_trait_sliders[i].set_value_no_signal(float(value))
		_trait_labels[i].text = str(value)
	# v0.67.0：换基因组时神经权重页也要跟着刷新。
	_refresh_neural_rows()
	_refresh_gene_slots()

func _refresh_timeline() -> void:
	if _timeline_rows == null:
		return
	for child in _timeline_rows.get_children():
		child.queue_free()
	var program: Array = _program()
	for i in range(program.size()):
		var instruction: Dictionary = program[i]
		var opcode: int = clampi(int(instruction.get("opcode", 0)), 0, OPCODE_SHORT.size() - 1)
		var button: Button = Button.new()
		button.text = "t=%d %s" % [i + 1, OPCODE_SHORT[opcode]]
		button.custom_minimum_size = Vector2(88, 26)
		button.toggle_mode = true
		button.set_pressed_no_signal(i == _selected_instruction)
		button.pressed.connect(_on_tree_selected.bind(i))
		_timeline_rows.add_child(button)

func _refresh_summary() -> void:
	var summary: Label = _summary_label
	if summary == null:
		summary = _find_label_by_name("RuleSummary")
	if summary == null:
		return
	var program: Array = _program()
	var divides: int = 0
	var diffs: int = 0
	var links: int = 0
	for instruction in program:
		match int(instruction.get("opcode", -1)):
			0: divides += 1
			1: diffs += 1
			2: links += 1
	summary.text = "分裂 %d 条 → 预期细胞数 %d\n分化 %d 条 · 连接 %d 条\n发育完成需 %d tick（1× 下 %d 秒）\n成熟后由自主生命周期按能量继续分裂。" % [
		divides, 1 + divides, diffs, links, program.size(), program.size()
	]

func _find_label_by_name(node_name: String) -> Label:
	if _content == null:
		return null
	for candidate in _content.find_children("*", "Label", true, false):
		if candidate.name == node_name:
			return candidate as Label
	return null

func _on_tree_selected(index: int) -> void:
	_selected_instruction = clampi(index, 0, maxi(0, _program().size() - 1))
	_refresh_tree()
	_refresh_params()
	_refresh_timeline()

func _on_opcode_changed(index: int) -> void:
	var program: Array = _program()
	if _selected_instruction < 0 or _selected_instruction >= program.size():
		return
	program[_selected_instruction]["opcode"] = clampi(index, 0, 2)
	draft.set("dev_program", program)
	_refresh_tree()
	_refresh_timeline()
	_refresh_summary()
	_refresh_params()

func _on_operand_changed(value: float, key_or_index: Variant, maybe_key: String = "") -> void:
	# 兼容两种调用：中栏 SpinBox (value, key) 与旧版快速表 (value, instruction_index, key)。
	var instruction_index: int = _selected_instruction
	var key: String = str(key_or_index)
	if not maybe_key.is_empty():
		instruction_index = int(key_or_index)
		key = maybe_key
	var program: Array = _program()
	if instruction_index < 0 or instruction_index >= program.size():
		return
	program[instruction_index][key] = clampi(int(round(value)), 0, 1023 if key == "c" else 255)
	draft.set("dev_program", program)
	_refresh_tree()
	_refresh_timeline()
	_refresh_summary()

func _on_respiration_selected(index: int) -> void:
	if draft != null:
		draft.set("respiration", clampi(index, 0, RESPIRATION.size() - 1))

func _on_trait_changed(value: float, index: int) -> void:
	if draft == null or index < 0 or index >= TRAITS.size():
		return
	var traits: PackedByteArray = draft.get("traits")
	traits[index] = clampi(int(round(value)), 0, 255)
	draft.set("traits", traits)
	if index < _trait_labels.size():
		_trait_labels[index].text = str(int(traits[index]))
	_refresh_gene_slots()

func _on_add_instruction() -> void:
	var program: Array = _program()
	if program.size() >= MAX_DEV_INSTRUCTIONS:
		return
	program.append({"opcode": 0, "a": 0, "b": 0, "c": 14})
	_selected_instruction = program.size() - 1
	_write_program(program)

func _on_remove_instruction(instruction_index: int = -1) -> void:
	var program: Array = _program()
	if program.is_empty():
		return
	var target: int = clampi(instruction_index if instruction_index >= 0 else _selected_instruction, 0, program.size() - 1)
	program.remove_at(target)
	_selected_instruction = clampi(target, 0, maxi(0, program.size() - 1))
	_write_program(program)

func _on_move_up() -> void:
	var program: Array = _program()
	if _selected_instruction <= 0 or _selected_instruction >= program.size():
		return
	var temp: Dictionary = program[_selected_instruction]
	program[_selected_instruction] = program[_selected_instruction - 1]
	program[_selected_instruction - 1] = temp
	_selected_instruction -= 1
	_write_program(program)

func _on_move_down() -> void:
	var program: Array = _program()
	if _selected_instruction < 0 or _selected_instruction >= program.size() - 1:
		return
	var temp: Dictionary = program[_selected_instruction]
	program[_selected_instruction] = program[_selected_instruction + 1]
	program[_selected_instruction + 1] = temp
	_selected_instruction += 1
	_write_program(program)

func _on_load_division_template(divide_count: int) -> void:
	_write_program(division_template(divide_count))
	_selected_instruction = 0
	_refresh_all()
	if _status_label != null:
		_status_label.text = "已装载「分裂×%d」模板：%d 条 DIVIDE → %d 细胞；点「装载合成器」后在皿内点击放置" % [divide_count, divide_count, divide_count + 1]

func _on_load_template() -> void:
	_write_program(default_dev_program())
	_selected_instruction = 0
	_refresh_all()

func _on_clear_program() -> void:
	_write_program([])

func _on_default() -> void:
	_reset_draft()
	_refresh_all()

func _on_apply() -> void:
	_sync_macro_to_draft()
	if draft == null or not bool(draft.call("is_valid")):
		if _status_label != null:
			_status_label.text = "草案无效：指令数超过 %d 或操作数越界" % MAX_DEV_INSTRUCTIONS
		return
	_type_id = _current_type_id()
	draft_applied.emit(draft.duplicate_genome(), _type_id)
	visible = false

## 供 GameHUD / 测试读取当前草案（与旧细胞编辑页同 API）。
func get_draft() -> RefCounted:
	return draft

## v0.93.0：从基因库载入基因组，覆盖当前草案并重建全部控件。
## 拒绝空模式表的基因组 —— 没有模式槽的个体永远不分裂，载进来只会让人以为坏了。
func load_genome(genome: RefCounted) -> bool:
	if genome == null:
		return false
	var modes_raw: Array = genome.get("modes") as Array
	if modes_raw.is_empty():
		return false
	draft = genome
	_modes = []
	for entry in modes_raw:
		_modes.append((entry as Dictionary).duplicate(true))
	_selected_mode = 0
	_macro_draft = (_modes[0] as Dictionary).duplicate(true)
	_selected_instruction = 0
	_refresh_mode_bar()
	_refresh_all()
	return true

func get_dev_program() -> Array:
	return _program()

func set_dev_program(program: Array) -> bool:
	_write_program(program)
	return true

## 表现类型下拉已删除；类型真相源是当前模式的 cell_type（右栏 Macro Draft）。
func _current_type_id() -> int:
	return clampi(int(_macro_draft.get("cell_type", 0)), 0, 17)

func get_type_id() -> int:
	return _current_type_id()

## 供 GameHUD 读取当前草案摘要（反馈用）。
func draft_summary() -> String:
	var mass_text: String = str(_macro_draft.get("division_mass", 1.0))
	var divisions: int = int(round(float(_macro_draft.get("max_divisions", 3))))
	var glue_text: String = " · 黏附连接" if bool(_macro_draft.get("make_glue", false)) else ""
	return "多模式(%d)：当前 %s · 分裂质量 %s · 最多 %d 次分裂 · 传递率 %.2f%s" % [
		_modes.size(), str(_macro_draft.get("name", "?")), mass_text, divisions,
		float(_macro_draft.get("transfer_rate", 0.0)), glue_text]
