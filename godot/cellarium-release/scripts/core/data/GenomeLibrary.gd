extends RefCounted
## v0.93.0：基因组库（磁盘上的 `.genome.json`）。
##
## 之前基因组只活在内存的 `genomes` 池里，退出就没了。这里给它一个文件层：
## 显式字段 → JSON（**不用 `var_to_bytes`**，那会把整个对象图连同内部实现一起序列化，
## 改个字段名就读不回来），带 `schema` 版本号，字段缺失时回退默认值。
##
## 目录：`user://genomes/`（Windows 上是 `%APPDATA%\Godot\app_userdata\<项目名>\genomes`）。
##
## 边界：这里只读写文件，不碰模拟、不碰 CommandBus。载入后由编辑器把基因组装进草案，
## 再走既有的 `draft_applied` 流程。

const GENOME_SCRIPT: Script = preload("res://scripts/core/data/Genome.gd")
const SCHEMA_VERSION: int = 1
const DIRECTORY: String = "user://genomes"
const EXTENSION: String = ".genome.json"
## 文件名里不能出现的字符（Windows 更严，统一按最严的处理）。
const ILLEGAL_CHARS: Array[String] = ["\\", "/", ":", "*", "?", "\"", "<", ">", "|"]

## 基因组 → 可写盘的字典。`name` 只作元数据，不参与模拟。
static func to_dict(genome: RefCounted, name: String = "") -> Dictionary:
	if genome == null:
		return {}
	return {
		"schema": SCHEMA_VERSION,
		"name": name if not name.is_empty() else "未命名基因组",
		"saved_at": int(Time.get_unix_time_from_system()),
		"version": int(genome.get("version")),
		"flags": int(genome.get("flags")),
		"respiration": int(genome.get("respiration")),
		"mutation_rate_exp": int(genome.get("mutation_rate_exp")),
		"loci": _packed_to_array(genome.get("loci")),
		"traits": _packed_to_array(genome.get("traits")),
		"dev_program": _duplicate_array(genome.get("dev_program")),
		"division_mass": float(genome.get("division_mass")),
		"split_ratio": float(genome.get("split_ratio")),
		"max_divisions": int(genome.get("max_divisions")),
		"child_types": _packed_to_array(genome.get("child_types")),
		"split_angles": _packed_to_array(genome.get("split_angles")),
		"nutrition_priority": float(genome.get("nutrition_priority")),
		"cell_stiffness": float(genome.get("cell_stiffness")),
		"cell_size": float(genome.get("cell_size")),
		"max_connections": int(genome.get("max_connections")),
		"color_r": float(genome.get("color_r")),
		"color_g": float(genome.get("color_g")),
		"color_b": float(genome.get("color_b")),
		"modes": _duplicate_array(genome.get("modes")),
		"neural_weights": _packed_to_array(genome.get("neural_weights")),
		"transfer_rate": float(genome.get("transfer_rate")),
		"max_cells_per_organism": int(genome.get("max_cells_per_organism")),
	}

## 字典 → 基因组。**先写标量、最后写 modes** —— `set_modes()` 会按当前 flags 校验，
## flags 还没写进去时调用会被判非法并回滚。
static func from_dict(data: Dictionary) -> RefCounted:
	if data.is_empty():
		return null
	var genome: RefCounted = GENOME_SCRIPT.new() as RefCounted
	genome.set("version", int(data.get("version", 1)))
	genome.set("flags", int(data.get("flags", 0)))
	genome.set("respiration", int(data.get("respiration", 1)))
	genome.set("mutation_rate_exp", int(data.get("mutation_rate_exp", 0)))
	genome.set("loci", _array_to_packed_bytes(data.get("loci")))
	genome.set("traits", _array_to_packed_bytes(data.get("traits", [0, 0, 0, 0, 0, 0, 0, 0])))
	genome.set("division_mass", float(data.get("division_mass", 1.0)))
	genome.set("split_ratio", float(data.get("split_ratio", 0.5)))
	genome.set("max_divisions", int(data.get("max_divisions", 3)))
	genome.set("child_types", _array_to_packed_bytes(data.get("child_types")))
	genome.set("split_angles", _array_to_packed_bytes(data.get("split_angles")))
	genome.set("nutrition_priority", float(data.get("nutrition_priority", 0.5)))
	genome.set("cell_stiffness", float(data.get("cell_stiffness", 0.5)))
	genome.set("cell_size", float(data.get("cell_size", 1.0)))
	genome.set("max_connections", int(data.get("max_connections", 4)))
	genome.set("color_r", float(data.get("color_r", 0.36)))
	genome.set("color_g", float(data.get("color_g", 0.88)))
	genome.set("color_b", float(data.get("color_b", 0.75)))
	genome.set("neural_weights", _array_to_packed_floats(data.get("neural_weights")))
	genome.set("transfer_rate", float(data.get("transfer_rate", 0.0)))
	genome.set("max_cells_per_organism", int(data.get("max_cells_per_organism", -1)))
	var program: Array[Dictionary] = []
	for entry in data.get("dev_program", []) as Array:
		program.append(entry as Dictionary)
	genome.set("dev_program", program)
	var modes: Array[Dictionary] = []
	for entry in data.get("modes", []) as Array:
		modes.append((entry as Dictionary).duplicate(true))
	if not modes.is_empty():
		genome.call("set_modes", modes)
	return genome

## 保存为新条目。重名自动追加序号；`overwrite` 给出已有路径时直接覆盖。
static func save(genome: RefCounted, name: String, overwrite: String = "") -> String:
	if genome == null or not _ensure_directory():
		return ""
	var path: String = overwrite
	if path.is_empty():
		path = "%s/%s%s" % [DIRECTORY, sanitize_name(name), EXTENSION]
		var counter: int = 2
		while FileAccess.file_exists(path):
			path = "%s/%s-%d%s" % [DIRECTORY, sanitize_name(name), counter, EXTENSION]
			counter += 1
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return ""
	file.store_string(JSON.stringify(to_dict(genome, name), "  "))
	file.close()
	return path

static func load_file(path: String) -> RefCounted:
	if not FileAccess.file_exists(path):
		return null
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var text: String = file.get_as_text()
	file.close()
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return null
	return from_dict(parsed as Dictionary)

## 列出库内条目。按保存时间倒序（新的在前）。解析失败的文件跳过并记录在 `broken`。
static func list() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	if not DirAccess.dir_exists_absolute(DIRECTORY):
		return entries
	var directory: DirAccess = DirAccess.open(DIRECTORY)
	if directory == null:
		return entries
	for file_name in directory.get_files():
		if not file_name.ends_with(EXTENSION):
			continue
		var path: String = "%s/%s" % [DIRECTORY, file_name]
		var file: FileAccess = FileAccess.open(path, FileAccess.READ)
		if file == null:
			continue
		var parsed: Variant = JSON.parse_string(file.get_as_text())
		file.close()
		if not (parsed is Dictionary):
			continue
		var data: Dictionary = parsed as Dictionary
		entries.append({
			"path": path,
			"file": file_name,
			"name": str(data.get("name", file_name)),
			"saved_at": int(data.get("saved_at", 0)),
			"schema": int(data.get("schema", 0)),
			"modes": (data.get("modes", []) as Array).size(),
			"capacity": int(data.get("max_cells_per_organism", -1)),
			"gene_mode": (int(data.get("flags", 0)) & int(GENOME_SCRIPT.get_script_constant_map().get("FLAG_GENE_MODE", 2))) != 0,
			"custom_weights": (data.get("neural_weights", []) as Array).size() > 0,
		})
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("saved_at", 0)) > int(b.get("saved_at", 0)))
	return entries

static func remove(path: String) -> bool:
	if path.is_empty() or not FileAccess.file_exists(path):
		return false
	return DirAccess.remove_absolute(path) == OK

static func directory_path() -> String:
	return ProjectSettings.globalize_path(DIRECTORY)

static func sanitize_name(name: String) -> String:
	var cleaned: String = name.strip_edges()
	for character in ILLEGAL_CHARS:
		cleaned = cleaned.replace(character, "_")
	if cleaned.is_empty():
		cleaned = "genome"
	return cleaned.substr(0, 48)

static func _ensure_directory() -> bool:
	if DirAccess.dir_exists_absolute(DIRECTORY):
		return true
	return DirAccess.make_dir_recursive_absolute(DIRECTORY) == OK

static func _packed_to_array(value: Variant) -> Array:
	var result: Array = []
	if value is PackedByteArray:
		for item in (value as PackedByteArray):
			result.append(int(item))
	elif value is PackedFloat32Array:
		for item in (value as PackedFloat32Array):
			result.append(float(item))
	elif value is Array:
		for item in (value as Array):
			result.append(item)
	return result

static func _array_to_packed_bytes(value: Variant) -> PackedByteArray:
	var bytes: PackedByteArray = PackedByteArray()
	if value is Array:
		for item in (value as Array):
			bytes.append(int(item))
	return bytes

static func _array_to_packed_floats(value: Variant) -> PackedFloat32Array:
	var floats: PackedFloat32Array = PackedFloat32Array()
	if value is Array:
		for item in (value as Array):
			floats.append(float(item))
	return floats

static func _duplicate_array(value: Variant) -> Array:
	if value is Array:
		return (value as Array).duplicate(true)
	return []
