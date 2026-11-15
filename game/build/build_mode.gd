class_name BuildMode
extends Node3D
## 건축 모드: 집, 정원, 공장을 한 가지 도구로 짓는다.
##   B 켜고 끄기 · Tab 탭 · 휠 종류 선택 · R 회전 · 좌클릭 설치 · 우클릭/Esc 취소
##   X 조준한 것 철거 · F 조준한 것과 같은 종류 선택 · Z 되돌리기
##   Q 색 고르기 · T 조준한 것 칠하기 · Y 영역 모서리 찍기(두 번) → X 일괄 철거 / T 일괄 칠하기 / U 청사진으로 복사
##   P 청사진 붙여넣기 모드(좌클릭으로 붙인다)
## 여기서는 미리보기와 요청만 한다. 설치할 수 있는지는 호스트가 다시 판단한다.

const REACH := 14.0
const UNDO_LIMIT := 20
## 지을 수 있는 것들. 탭은 데이터의 tab 값으로 나뉜다.
const CATALOG: Array[StringName] = [
	&"floor", &"wall", &"wall_door", &"wall_window", &"stairs", &"roof", &"roof_slope",
	&"belt", &"belt_fast", &"junction", &"miner", &"smelter", &"assembler", &"storage",
	&"bio_generator", &"solar_panel", &"wind_turbine", &"battery", &"power_pole", &"workbench", &"beacon",
	&"plot", &"sprinkler", &"harvester", &"planter", &"flower_bed", &"garden_tree", &"pond", &"fence", &"bench", &"lantern_post",
	&"chair", &"table", &"lamp", &"bed", &"sofa", &"rug", &"shelf",
]
const TAB_ORDER: Array[StringName] = [&"building", &"industry", &"nature", &"interior"]
const TAB_NAMES: Dictionary[StringName, String] = {
	&"building": "건물", &"industry": "산업", &"nature": "자연", &"interior": "인테리어",
}
const REASONS: Dictionary[String, String] = {
	"": "", "occupied": "자리가 차 있음", "no_support": "받침이 없음", "needs_node": "광맥 위에만 설치",
	"out_of_bounds": "범위 밖", "cannot_afford": "재료 부족", "no_permission": "권한 없음(방문자)",
	"too_far": "너무 멀다", "not_adjacent": "벨트가 이어지지 않음", "no_target": "설치할 곳을 조준하세요",
	"too_many": "장식이 너무 많음", "need_workbench": "작업대 근처에서만", "not_found": "대상이 없음",
	"bad_request": "잘못된 요청", "unknown_structure": "모르는 구조물", "full": "가득 참",
	"not_buildable": "건축할 수 없는 땅", "needs_site": "골짜기의 비콘 자리에만 설치", "not_ready": "아직 캘 수 없음",
	"too_steep": "높이 차이에 비해 벨트가 너무 짧음(한 칸에 1m씩 오른다)",
	"no_blueprint": "복사한 청사진이 없음 (Y로 영역을 고르고 U)", "nothing_selected": "영역 안에 구조물이 없음",
	"locked": "연구가 필요함 (작업대에서 연구)", "already_done": "이미 끝낸 연구", "needs_prerequisite": "선행 연구가 필요함",
}

var player: PlayerController
var hud: Hud
var active: bool = false
var tab: int = 0
var index: int = 0                          ## 탭 안에서의 순서
var rot: int = 0
var yaw_step: int = 0                       ## 장식 회전(15도 단위)
var reason: String = "no_target"            ## 지금 미리보기 자리에 설치할 수 없는 이유("" = 가능)

var _ghost: Node3D
var _ghost_ok: StandardMaterial3D
var _ghost_bad: StandardMaterial3D
var _target: Dictionary = {}                ## 현재 미리보기: {"cell", "rot", "path", "pos"}
var _belt_start: Variant = null             ## 벨트 시작 칸(Vector3i). 아직 안 찍었으면 null
var _undo: Array[Dictionary] = []           ## 내가 한 일: {"op": "place", "id"} 또는 {"op": "remove", ...}
var _pending: Array[Dictionary] = []        ## 설치를 요청하고 결과를 기다리는 것
var _tabs: Array = []                       ## 탭마다의 구조물 ID 목록
var paint: int = 0                          ## 고른 색. 새로 짓는 건축 조각과 장식에 칠해진다(0 = 기본색)
var pasting: bool = false                   ## 청사진 붙여넣기 모드
var blueprint: Array[Dictionary] = []       ## 복사한 구조물들(원점 기준 상대 좌표). 이 세션 동안만 남는다
var _sel_a: Variant = null                  ## 영역의 첫 모서리(Vector3i)
var _sel_b: Variant = null                  ## 영역의 둘째 모서리. 아직 안 찍었으면 null
var _aim_cell: Vector3i = Vector3i.ZERO     ## 지금 조준한 칸(영역 선택과 붙여넣기에 쓴다)
var _aim_ok: bool = false
var _sel_box: MeshInstance3D


func _ready() -> void:
	for t in TAB_ORDER:
		var ids: Array[StringName] = []
		for id in CATALOG:
			if Registry.db.structures[id].tab == t:
				ids.append(id)
		_tabs.append(ids)
	_ghost = Node3D.new()
	_ghost.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	add_child(_ghost)
	_ghost_ok = _ghost_material(Color(0.3, 1.0, 0.5, 0.45))
	_ghost_bad = _ghost_material(Color(1.0, 0.3, 0.25, 0.45))
	World.structure_added.connect(_on_structure_added)
	_sel_box = MeshInstance3D.new()
	_sel_box.mesh = BoxMesh.new()
	_sel_box.material_override = _ghost_material(Color(0.4, 0.7, 1.0, 0.18))
	_sel_box.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_sel_box.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_sel_box.visible = false
	add_child(_sel_box)
	World.request_rejected.connect(func(why: String) -> void:
		# 응답은 요청한 순서대로 온다: 거절된 것은 기다리는 목록의 맨 앞이다.
		if not _pending.is_empty():
			_pending.pop_front()
		hud.toast(reason_text(why)))


static func reason_text(why: String) -> String:
	return REASONS.get(why, why)


func selected() -> StructureDef:
	var ids: Array[StringName] = _tabs[tab]
	return Registry.db.structures[ids[index % ids.size()]]


func set_active(on: bool) -> void:
	active = on
	player.suppress_combat = on
	_belt_start = null
	_ghost.visible = on
	if not on:
		hud.build_text = ""
		pasting = false
		clear_selection()


func select(def_id: StringName) -> void:
	for t in _tabs.size():
		var i := (_tabs[t] as Array[StringName]).find(def_id)
		if i >= 0:
			tab = t
			index = i
			_belt_start = null
			return


func _step(delta_index: int) -> void:
	var count := (_tabs[tab] as Array).size()
	index = posmod(index + delta_index, count)
	_belt_start = null


func next_tab() -> void:
	tab = (tab + 1) % _tabs.size()
	index = 0
	_belt_start = null


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"build_toggle") and player.input_enabled and not player.downed:
		set_active(not active)
		return
	if not active or not player.is_active():
		return
	if event.is_action_pressed(&"weapon_next"):
		_step(1)
	elif event.is_action_pressed(&"weapon_prev"):
		_step(-1)
	elif event.is_action_pressed(&"build_tab"):
		next_tab()
	elif event.is_action_pressed(&"pause"):
		set_active(false)
	elif event.is_action_pressed(&"reload"):
		rot = (rot + 1) & 3
		yaw_step = (yaw_step + 1) % 24
	elif event.is_action_pressed(&"fire"):
		if pasting:
			paste_at(paste_anchor())
		else:
			confirm()
	elif event.is_action_pressed(&"aim"):
		if pasting:
			pasting = false
		elif _sel_a != null:
			clear_selection()
		elif _belt_start != null:
			_belt_start = null
		else:
			set_active(false)
	elif event.is_action_pressed(&"dev_remove"):
		if _sel_b != null:
			remove_selection()
		else:
			remove_aimed()
	elif event.is_action_pressed(&"build_color"):
		cycle_paint()
	elif event.is_action_pressed(&"build_paint"):
		if _sel_b != null:
			paint_selection()
		else:
			paint_structure(StructureView.structure_id_of(_aim().get("collider")))
	elif event.is_action_pressed(&"build_area"):
		if _aim_ok:
			mark_corner(_aim_cell)
	elif event.is_action_pressed(&"build_copy"):
		var n := copy_selection()
		hud.toast("청사진으로 복사: %d개" % n if n > 0 else reason_text("nothing_selected"))
	elif event.is_action_pressed(&"build_paste"):
		if blueprint.is_empty():
			hud.toast(reason_text("no_blueprint"))
		else:
			pasting = not pasting
			clear_selection()
	elif event.is_action_pressed(&"build_pick"):
		pick_aimed()
	elif event.is_action_pressed(&"build_undo"):
		undo()
	else:
		return
	get_viewport().set_input_as_handled()


func _process(_delta: float) -> void:
	if not active or World.sim == null:
		return
	var aim := _aim()
	update_target(aim.get("position", Vector3.ZERO), aim.get("normal", Vector3.UP), not aim.is_empty())
	_aim_ok = not aim.is_empty()
	if _aim_ok:
		var ap: Vector3 = aim["position"] + (aim["normal"] as Vector3) * 0.02
		_aim_cell = Vector3i(floori(ap.x), floori(ap.y), floori(ap.z))
	_draw_ghost()
	_draw_selection()
	var def := selected()
	var cost := World.sim.build_cost(def, (_target.get("path", []) as Array).size())
	var parts: PackedStringArray = []
	for item: int in cost:
		parts.append("%s %d/%d" % [Registry.db.item_def(item).display_name, World.sim.inv_count(World.my_key(), item), cost[item]])
	var hint := ""
	if def.kind == StructureDef.Kind.BELT:
		hint = "끝점을 클릭" if _belt_start != null else "시작점을 클릭"
	var tab_line: PackedStringArray = []
	for t in TAB_ORDER.size():
		tab_line.append(("[%s]" if t == tab else "%s") % TAB_NAMES[TAB_ORDER[t]])
	var extra := "색(Q): %s" % StructureView.PAINT_NAMES[paint]
	if pasting:
		var total := blueprint_cost()
		var need: PackedStringArray = []
		for item: int in total:
			need.append("%s %d/%d" % [Registry.db.item_def(item).display_name, World.sim.inv_count(World.my_key(), item), total[item]])
		extra = "청사진 붙여넣기: %d개 · 비용 %s · 좌클릭 붙이기 · 우클릭 취소" % [blueprint.size(), ", ".join(need)]
	elif _sel_b != null:
		extra = "영역 안 %d개 · X 일괄 철거 · T 일괄 칠하기 · U 청사진 복사 · 우클릭 해제" % selection_ids().size()
	elif _sel_a != null:
		extra = "영역: 반대쪽 모서리를 조준하고 Y"
	hud.build_text = "%s   (Tab)\n%s  %d/%d   비용: %s\n%s%s\n%s" % [
		"  ".join(tab_line), _display_name(def), index + 1, (_tabs[tab] as Array).size(), ", ".join(parts),
		_reason_line(def), "  ·  " + hint if hint != "" else "", extra]


# ---------------------------------------------------------------------------
# 미리보기 자리 계산 (화면 없이도 부를 수 있다)
# ---------------------------------------------------------------------------

## 조준점에서 설치 자리를 정하고, 그 자리에 설치할 수 있는지 판단한다.
func update_target(hit_pos: Vector3, hit_normal: Vector3, has_hit: bool) -> void:
	_target = {}
	if not has_hit:
		reason = "no_target"
		return
	var def := selected()
	var sim := World.sim
	var p := hit_pos + hit_normal * 0.02
	# 그 자리의 지면 높이(건축 구역의 단). 구역 밖이면 0으로 두고, 설치 가능 여부는 아래에서 걸러진다.
	var base := sim.ground_y(floori(p.x), floori(p.z))
	if base == SimWorld.NO_GROUND:
		base = 0
	var c := Vector3i(floori(p.x), maxi(floori(p.y), base), floori(p.z))
	var key := World.my_key()
	match def.kind:
		StructureDef.Kind.FLOOR:
			var cell := Vector3i(floori(p.x / 4.0) * 4, base + maxi(roundi((p.y - base) / 4.0), 0) * 4, floori(p.z / 4.0) * 4)
			_target = {"cell": cell, "rot": 0}
			reason = sim.can_place(def.id, cell, 0)
		StructureDef.Kind.WALL:
			# 바라보는 방향과 직각으로 선다. R을 누르면 방향을 바꾼다.
			var facing_z := absf(sin(player.yaw)) < 0.7071
			var along_x := facing_z != (rot & 1 == 1)
			var y := base + maxi(floori((p.y - base) / 4.0), 0) * 4
			var cell := Vector3i(floori(p.x / 4.0) * 4, y, roundi(p.z / 4.0) * 4) if along_x \
					else Vector3i(roundi(p.x / 4.0) * 4, y, floori(p.z / 4.0) * 4)
			_target = {"cell": cell, "rot": 0 if along_x else 1}
			reason = sim.can_place(def.id, cell, _target["rot"])
		StructureDef.Kind.STAIRS:
			var corner := Vector3i(floori(p.x / 4.0) * 4, base + maxi(floori((p.y - base) / 4.0), 0) * 4, floori(p.z / 4.0) * 4)
			# 회전해도 같은 4×4 자리를 차지하도록 원점을 옮긴다.
			const STAIR_OFFSETS: Array[Vector3i] = [Vector3i.ZERO, Vector3i(3, 0, 0), Vector3i(3, 0, 3), Vector3i(0, 0, 3)]
			var cell: Vector3i = corner + STAIR_OFFSETS[rot]
			_target = {"cell": cell, "rot": rot}
			reason = sim.can_place(def.id, cell, rot)
		StructureDef.Kind.DECOR:
			var pos_mm := Vector3i((p * 1000.0).round())
			_target = {"pos": pos_mm, "yaw": yaw_step * 15}
			reason = sim.can_place_free(def.id, pos_mm)
		StructureDef.Kind.BELT:
			if _belt_start == null:
				_target = {"path": [c] as Array[Vector3i]}
				reason = sim.can_place_belt([c] as Array[Vector3i], 0)
			else:
				# 끝점의 높이가 다르면 경사 벨트가 된다(2층 바닥을 조준하면 2층으로 올라간다).
				var path := belt_path(_belt_start, c)
				_target = {"path": path}
				reason = "too_steep" if path[-1].y != c.y else sim.can_place_belt(path, rot if path.size() == 1 else -1)
		StructureDef.Kind.BEACON:
			# 비콘은 정해진 자리에만 선다. 그 근처를 조준하면 자리에 맞춰 준다.
			var cell := c
			for z in Registry.db.zones:
				if Vector3(z.beacon_site + Vector3i(1, 0, 1)).distance_to(p) < 8.0:
					cell = z.beacon_site
			_target = {"cell": cell, "rot": 0}
			reason = sim.can_place(def.id, cell, 0)
		_:
			var half := Vector3i(def.footprint.x / 2, 0, def.footprint.z / 2)
			var cell := c - SimWorld.rotate_cell(half, rot)
			_target = {"cell": cell, "rot": rot}
			reason = sim.can_place(def.id, cell, rot)
	if reason == "" and not sim.structure_unlocked(def):
		reason = "locked"
	if reason == "" and not Net.may_build(Net.my_id()):
		reason = "no_permission"
	if reason == "" and not sim.can_afford(key, sim.build_cost(def, (_target.get("path", []) as Array).size())):
		reason = "cannot_afford"


## 시작 칸에서 끝 칸까지 ㄱ자 벨트 경로. 양 끝이 포트 앞이면 포트에서 곧게 나오고 들어가는 쪽을 고른다.
func belt_path(from: Vector3i, to: Vector3i) -> Array[Vector3i]:
	var options: Array = [_leg_path(from, to, true), _leg_path(from, to, false)]
	var sim := World.sim
	var out_dir := sim.port_dir_at(from, true)
	var in_dir := sim.port_dir_at(to, false)
	var best: Array[Vector3i] = options[0]
	var best_score := -1
	for o: Array[Vector3i] in options:
		if o.size() < 2:
			return o
		var score := 0
		if out_dir >= 0 and out_dir == SimWorld.belt_step_dir(o[0], o[1]):
			score += 1
		if in_dir >= 0 and (in_dir + 2) & 3 == SimWorld.belt_step_dir(o[-2], o[-1]):
			score += 1
		if score > best_score:
			best_score = score
			best = o
	return best


func _leg_path(from: Vector3i, to: Vector3i, x_first: bool) -> Array[Vector3i]:
	var out: Array[Vector3i] = [from]
	var cur := from
	for axis: int in ([0, 2] if x_first else [2, 0]):
		while cur[axis] != to[axis]:
			cur[axis] += signi(to[axis] - cur[axis])
			# 높이가 다르면 수평으로 한 칸 갈 때마다 한 칸씩 오르내린다.
			if cur.y != to.y:
				cur.y += signi(to.y - cur.y)
			out.append(cur)
	return out


# ---------------------------------------------------------------------------
# 동작
# ---------------------------------------------------------------------------

## 지금 미리보기 자리에 설치를 요청한다. 요청을 보냈으면 true.
func confirm() -> bool:
	var def := selected()
	if def.kind == StructureDef.Kind.BELT and _belt_start == null:
		if reason != "" or _target.is_empty():
			hud.toast(reason_text(reason))
			return false
		_belt_start = (_target["path"] as Array)[0]
		return false
	if reason != "" or _target.is_empty():
		hud.toast(reason_text(reason))
		return false
	_pending.append({"def": def.id, "color": paint if SimWorld.paintable(def) else 0})
	match def.kind:
		StructureDef.Kind.BELT:
			var path: Array[Vector3i] = _target["path"]
			World.request_place_belt(def.id, path, rot if path.size() == 1 else -1)
			_belt_start = null
		StructureDef.Kind.DECOR:
			World.request("free", [String(def.id), _target["pos"], _target["yaw"]])
		_:
			World.request_place(def.id, _target["cell"], _target["rot"])
	return true


func remove_aimed() -> bool:
	var id := StructureView.structure_id_of(_aim().get("collider"))
	return remove(id)


func remove(id: int) -> bool:
	var s: SimStructure = World.sim.structures.get(id)
	if s == null:
		return false
	_push_undo({"op": "remove", "def": s.def.id, "cell": s.cell, "rot": s.rot, "path": s.cells.duplicate(),
		"dir": s.dir_out, "pos": s.free_pos, "yaw": s.free_yaw})
	World.request_remove(id)
	return true


func pick_aimed() -> void:
	var s: SimStructure = World.sim.structures.get(StructureView.structure_id_of(_aim().get("collider")))
	if s != null:
		select(s.def.id)
		rot = s.rot


## 내가 방금 한 설치나 철거를 되돌린다. 그 사이 상황이 바뀌었으면 호스트가 거절한다.
func undo() -> bool:
	if _undo.is_empty():
		hud.toast("되돌릴 것이 없습니다")
		return false
	var u: Dictionary = _undo.pop_back()
	if u["op"] == "place":
		if not World.sim.structures.has(u["id"]):
			hud.toast("이미 없어졌습니다")
			return false
		World.request_remove(u["id"])
		return true
	var def: StructureDef = Registry.db.structures[u["def"]]
	match def.kind:
		StructureDef.Kind.BELT:
			var path: Array[Vector3i] = []
			path.assign(u["path"])
			World.request_place_belt(def.id, path, u["dir"])
		StructureDef.Kind.DECOR:
			World.request("free", [String(def.id), u["pos"], u["yaw"]])
		_:
			World.request_place(def.id, u["cell"], u["rot"])
	return true


func undo_count() -> int:
	return _undo.size()


func _reason_line(def: StructureDef) -> String:
	if reason == "":
		return "설치 가능"
	if reason == "locked" and def.unlock_tech >= 0:
		return "연구 필요: %s (작업대)" % Registry.db.techs[def.unlock_tech].display_name
	return reason_text(reason)


func _on_structure_added(s: SimStructure) -> void:
	# 내가 요청한 설치가 받아들여졌다. 되돌리기 목록에 올린다.
	if s.placed_by != World.my_key() or _pending.is_empty():
		return
	for i in _pending.size():
		if _pending[i]["def"] == s.def.id:
			var color: int = _pending[i].get("color", 0)
			_pending.remove_at(i)
			_push_undo({"op": "place", "id": s.id})
			if color > 0:
				World.request("paint", [s.id, color])
			return


func _push_undo(u: Dictionary) -> void:
	_undo.append(u)
	if _undo.size() > UNDO_LIMIT:
		_undo.pop_front()


func _aim() -> Dictionary:
	var from := player.camera.global_position
	var q := PhysicsRayQueryParameters3D.create(from, from - player.camera.global_basis.z * REACH, 1)
	q.exclude = [player.get_rid()]
	return get_world_3d().direct_space_state.intersect_ray(q)


func _draw_ghost() -> void:
	for c in _ghost.get_children():
		c.queue_free()
	if pasting:
		_draw_paste_ghost()
		return
	if _target.is_empty():
		return
	var def := selected()
	var path: Array[Vector3i] = []
	path.assign(_target.get("path", []))
	var shapes := StructureView.shapes_for(def, _target.get("cell", Vector3i.ZERO), _target.get("rot", 0),
		path, _target.get("pos", Vector3i.ZERO), _target.get("yaw", 0))
	for shape: Array in shapes:
		var mesh := BoxMesh.new()
		mesh.size = (shape[1] as Vector3) + Vector3.ONE * 0.02
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = _ghost_ok if reason == "" else _ghost_bad
		mi.transform = shape[0]
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_ghost.add_child(mi)
	# 입력·출력 포트가 어느 쪽인지 설치 전에 보여 준다.
	for marker: Array in StructureView.port_markers(def, _target.get("cell", Vector3i.ZERO), _target.get("rot", 0)):
		_ghost.add_child(StructureView.port_marker_node(marker))


# ---------------------------------------------------------------------------
# 색, 영역 선택, 일괄 철거, 청사진
# ---------------------------------------------------------------------------

func cycle_paint() -> void:
	paint = (paint + 1) % SimWorld.PAINT_COUNT


## 구조물 하나를 고른 색으로 칠한다. 요청을 보냈으면 true.
func paint_structure(id: int) -> bool:
	var s: SimStructure = World.sim.structures.get(id)
	if s == null or not SimWorld.paintable(s.def) or s.color == paint:
		return false
	World.request("paint", [id, paint])
	return true


## 영역의 모서리를 찍는다. 두 번 찍으면 영역이 정해지고, 세 번째는 새로 시작한다.
func mark_corner(cell: Vector3i) -> void:
	if _sel_a == null or _sel_b != null:
		_sel_a = cell
		_sel_b = null
	else:
		_sel_b = cell


func clear_selection() -> void:
	_sel_a = null
	_sel_b = null
	if _sel_box != null:
		_sel_box.visible = false


## 영역(두 모서리 사이의 사각형, 높이는 전부) 안의 구조물 ID들. 비콘은 고르지 않는다.
func selection_ids() -> PackedInt32Array:
	var out := PackedInt32Array()
	if _sel_a == null or _sel_b == null:
		return out
	var a: Vector3i = _sel_a
	var b: Vector3i = _sel_b
	var lo := Vector2i(mini(a.x, b.x), mini(a.z, b.z))
	var hi := Vector2i(maxi(a.x, b.x), maxi(a.z, b.z))
	var ids := World.sim.structures.keys()
	ids.sort()
	for id: int in ids:
		var s: SimStructure = World.sim.structures[id]
		if s.kind == StructureDef.Kind.BEACON:
			continue
		var cells: Array[Vector3i] = [s.cell]
		if s.kind == StructureDef.Kind.BELT:
			cells = s.cells
		elif s.kind == StructureDef.Kind.DECOR:
			cells = [Vector3i(floori(s.free_pos.x / 1000.0), 0, floori(s.free_pos.z / 1000.0))]
		for c in cells:
			if c.x >= lo.x and c.x <= hi.x and c.z >= lo.y and c.z <= hi.y:
				out.append(id)
				break
	return out


## 영역 안의 것을 한 번에 철거한다. 보낸 개수를 돌려준다.
func remove_selection() -> int:
	var ids := selection_ids()
	if ids.is_empty():
		hud.toast(reason_text("nothing_selected"))
		return 0
	var sent := 0
	for start in range(0, ids.size(), World.MAX_BULK):
		var chunk := ids.slice(start, start + World.MAX_BULK)
		World.request("remove_many", [chunk])
		sent += chunk.size()
	clear_selection()
	return sent


func paint_selection() -> int:
	var n := 0
	for id in selection_ids():
		if paint_structure(id):
			n += 1
	return n


## 영역 안의 것을 청사진으로 복사한다. 복사한 개수를 돌려준다.
## 원점은 영역의 가장 낮은 높이, 4m 격자에 맞춘 모서리다(붙일 때 바닥과 벽이 격자에 맞도록).
func copy_selection() -> int:
	var ids := selection_ids()
	if ids.is_empty():
		return 0
	var lo := Vector3i(1 << 30, 1 << 30, 1 << 30)
	for id in ids:
		var s: SimStructure = World.sim.structures[id]
		var cells: Array[Vector3i] = s.cells if s.kind == StructureDef.Kind.BELT else ([s.cell] as Array[Vector3i])
		if s.kind == StructureDef.Kind.DECOR:
			cells = [Vector3i(floori(s.free_pos.x / 1000.0), floori(s.free_pos.y / 1000.0), floori(s.free_pos.z / 1000.0))]
		for c in cells:
			lo = Vector3i(mini(lo.x, c.x), mini(lo.y, c.y), mini(lo.z, c.z))
	var origin := Vector3i(floori(lo.x / 4.0) * 4, lo.y, floori(lo.z / 4.0) * 4)
	blueprint.clear()
	for id in ids:
		var s: SimStructure = World.sim.structures[id]
		var path: Array[Vector3i] = []
		for c in s.cells:
			path.append(c - origin)
		blueprint.append({"def": s.def.id, "cell": s.cell - origin, "rot": s.rot, "path": path, "dir": s.dir_out,
			"pos": s.free_pos - origin * 1000, "yaw": s.free_yaw, "color": s.color})
	# 받침이 먼저 서도록 순서를 정한다: 건축 조각을 낮은 것부터, 그다음 설비, 벨트, 장식.
	blueprint.sort_custom(func(x: Dictionary, y: Dictionary) -> bool:
		return _paste_order(x) < _paste_order(y))
	clear_selection()
	return blueprint.size()


func _paste_order(e: Dictionary) -> int:
	var def: StructureDef = Registry.db.structures[e["def"]]
	var y: int = (e["cell"] as Vector3i).y
	match def.kind:
		StructureDef.Kind.FLOOR: return y * 10
		StructureDef.Kind.WALL: return y * 10 + 1
		StructureDef.Kind.STAIRS: return y * 10 + 2
		StructureDef.Kind.BELT: return 200000
		StructureDef.Kind.DECOR: return 300000
	return 100000 + y


## 청사진 전체의 설치 비용(아이템 인덱스 → 수량).
func blueprint_cost() -> Dictionary[int, int]:
	var total: Dictionary[int, int] = {}
	for e in blueprint:
		var def: StructureDef = Registry.db.structures[e["def"]]
		var cost := World.sim.build_cost(def, (e["path"] as Array).size())
		for item: int in cost:
			total[item] = int(total.get(item, 0)) + cost[item]
	return total


## 붙여넣을 원점: 조준한 칸을 4m 격자에 맞춘다. 높이는 그 자리의 층(지면 또는 4m 단위의 위층).
func paste_anchor() -> Vector3i:
	var base := World.sim.ground_y(_aim_cell.x, _aim_cell.z)
	if base == SimWorld.NO_GROUND:
		base = 0
	return Vector3i(floori(_aim_cell.x / 4.0) * 4, base + maxi(floori((_aim_cell.y - base) / 4.0), 0) * 4, floori(_aim_cell.z / 4.0) * 4)


## 그 원점에 붙일 수 없으면 이유를 돌려준다. 받침은 앞선 조각이 만들어 줄 수 있으므로 여기서는 보지 않는다.
func paste_reason(anchor: Vector3i) -> String:
	if blueprint.is_empty():
		return "no_blueprint"
	if not Net.may_build(Net.my_id()):
		return "no_permission"
	var sim := World.sim
	for e in blueprint:
		var def: StructureDef = Registry.db.structures[e["def"]]
		var why := ""
		match def.kind:
			StructureDef.Kind.BELT:
				var path: Array[Vector3i] = []
				for c: Vector3i in e["path"]:
					path.append(c + anchor)
				why = sim.can_place_belt(path, e["dir"])
			StructureDef.Kind.DECOR:
				why = sim.can_place_free(def.id, (e["pos"] as Vector3i) + anchor * 1000)
			_:
				why = sim.can_place(def.id, (e["cell"] as Vector3i) + anchor, e["rot"])
		if why != "" and why != "no_support" and why != "not_adjacent":
			return why
		if not sim.structure_unlocked(def):
			return "locked"
	if not sim.can_afford(World.my_key(), blueprint_cost()):
		return "cannot_afford"
	return ""


## 청사진을 그 원점에 붙인다(조각마다 설치 요청을 보낸다. 호스트가 하나씩 다시 확인한다). 보낸 요청 수를 돌려준다.
func paste_at(anchor: Vector3i) -> int:
	var why := paste_reason(anchor)
	if why != "":
		hud.toast(reason_text(why))
		return 0
	for e in blueprint:
		var def: StructureDef = Registry.db.structures[e["def"]]
		_pending.append({"def": def.id, "color": e["color"]})
		match def.kind:
			StructureDef.Kind.BELT:
				var path: Array[Vector3i] = []
				for c: Vector3i in e["path"]:
					path.append(c + anchor)
				World.request_place_belt(def.id, path, e["dir"])
			StructureDef.Kind.DECOR:
				World.request("free", [String(def.id), (e["pos"] as Vector3i) + anchor * 1000, e["yaw"]])
			_:
				World.request_place(def.id, (e["cell"] as Vector3i) + anchor, e["rot"])
	return blueprint.size()


func _draw_paste_ghost() -> void:
	if not _aim_ok:
		return
	var anchor := paste_anchor()
	var mat := _ghost_ok if paste_reason(anchor) == "" else _ghost_bad
	var drawn := 0
	for e in blueprint:
		var def: StructureDef = Registry.db.structures[e["def"]]
		var path: Array[Vector3i] = []
		for c: Vector3i in e["path"]:
			path.append(c + anchor)
		for shape: Array in StructureView.shapes_for(def, (e["cell"] as Vector3i) + anchor, e["rot"], path,
				(e["pos"] as Vector3i) + anchor * 1000, e["yaw"]):
			drawn += 1
			if drawn > 400:
				return
			var mesh := BoxMesh.new()
			mesh.size = (shape[1] as Vector3) + Vector3.ONE * 0.02
			var mi := MeshInstance3D.new()
			mi.mesh = mesh
			mi.material_override = mat
			mi.transform = shape[0]
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			_ghost.add_child(mi)


func _draw_selection() -> void:
	_sel_box.visible = _sel_a != null and (_sel_b != null or _aim_ok)
	if not _sel_box.visible:
		return
	var a: Vector3i = _sel_a
	var b: Vector3i = _sel_b if _sel_b != null else _aim_cell
	var lo := Vector3(mini(a.x, b.x), mini(a.y, b.y) - 0.5, mini(a.z, b.z))
	var hi := Vector3(maxi(a.x, b.x) + 1, maxi(a.y, b.y) + 9.0, maxi(a.z, b.z) + 1)
	(_sel_box.mesh as BoxMesh).size = hi - lo
	_sel_box.global_position = (lo + hi) * 0.5


func _ghost_material(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	return m


static func _display_name(def: StructureDef) -> String:
	const NAMES: Dictionary[StringName, String] = {
		&"floor": "바닥", &"wall": "벽", &"wall_door": "문틀 벽", &"wall_window": "창문 벽", &"roof_slope": "경사 지붕", &"stairs": "계단", &"roof": "지붕", &"belt": "벨트",
		&"junction": "분배/합류기", &"miner": "채굴기", &"smelter": "제련기", &"assembler": "조립기",
		&"storage": "저장소", &"bio_generator": "바이오 발전기", &"power_pole": "전력 중계 기둥",
		&"workbench": "작업대", &"plot": "밭", &"belt_fast": "고속 벨트", &"solar_panel": "태양광 패널",
		&"wind_turbine": "풍력 발전기", &"battery": "축전지", &"sprinkler": "관수기", &"harvester": "자동 수확기", &"chair": "의자", &"table": "탁자", &"lamp": "등불",
		&"bed": "침대", &"sofa": "소파", &"rug": "깔개", &"shelf": "선반", &"bench": "벤치", &"flower_bed": "꽃밭",
		&"garden_tree": "정원수", &"pond": "연못", &"lantern_post": "가로등",
		&"planter": "화분", &"fence": "울타리", &"beacon": "복원 비콘",
	}
	return NAMES.get(def.id, String(def.id))
