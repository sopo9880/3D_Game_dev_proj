extends Node3D
## 개발용 샌드박스: 멀티플레이 뼈대와 공장 시뮬레이션을 눈으로 확인하는 회색 상자 맵.
## 건축 모드(M2)가 생기기 전까지 쓰는 임시 조작:
##   B 조준한 칸에 저장소 · N 기준 생산 라인 한 벌 건설 · X 조준한 구조물 철거
## 실행 인자 `--nettest=host|client|late|visitor` 는 자동 통합 점검용이다(tools/net_test.sh).

const GRID_SHADER := preload("res://game/range/grid.gdshader")
const MAIN_SCENE := "res://game/main.tscn"
const STATE_INTERVAL := 0.05
const NETTEST_END_TICK := 250

var player: PlayerController
var hud: Hud
var view: StructureView
var remotes: RemotePlayers

var _state_timer: float = 0.0
var _last_reject: String = ""
var _nettest: String = ""
var _nettest_start: int = -1
var _nettest_died: int = 0
var _nettest_was_downed: bool = false
var _node_markers: Node3D
var yard: CombatYard
var map: SliceMap
var _env: Environment
var _gather_timer: float = 0.0
var _goal_timer: float = 0.0
var combat_view: CombatView
var wildlife: Wildlife
var build: BuildMode
var panel: StructurePanel
var pause: PauseMenu


func _ready() -> void:
	InputSetup.register()
	_build_environment()
	map = SliceMap.new()
	add_child(map)
	map.set_environment(_env)
	yard = CombatYard.new()
	add_child(yard)
	wildlife = Wildlife.new()
	wildlife.map = map
	add_child(wildlife)
	_node_markers = Node3D.new()
	add_child(_node_markers)
	view = StructureView.new()
	add_child(view)
	remotes = RemotePlayers.new()
	add_child(remotes)

	var sfx := Sfx.new()
	add_child(sfx)
	var fx := Fx.new()
	add_child(fx)
	player = PlayerController.new()
	player.sfx = sfx
	player.fx = fx
	player.use_world_ammo = true
	add_child(player)
	wildlife.player = player
	# 전에 있던 자리에서 시작한다. 처음이면 접속한 순서대로 조금씩 떨어진 자리.
	var spawn := World.saved_spawn(World.my_key()) if Net.is_host() else World.my_spawn
	if spawn.is_empty():
		player.teleport(Vector3(float(Net.players.size() - 1) * 1.5, 0.05, 0), 0.0)
	else:
		player.teleport(spawn[0], spawn[1])
	World.spawn_assigned.connect(func(pos: Vector3, yaw: float) -> void: player.teleport(pos, yaw))
	Save.saved.connect(func(ok: bool, message: String) -> void:
		hud.toast("저장했습니다" if ok else "저장 실패: %s" % message))

	var layer := CanvasLayer.new()
	add_child(layer)
	hud = Hud.new()
	hud.player = player
	hud.help_lines = [
		"WASD 이동 · Shift 달리기 · Space 점프 (턱 앞에서 앞으로 밀면 올라타기) · Ctrl 앉기/슬라이딩",
		"좌클릭 사격 · 우클릭 조준 · R 재장전 · V 근접 공격 · 1/2/3 무기 · G 수류탄 · 4 연고(체력 +40) · E 동료 일으키기",
		"높은 턱은 붙잡고 매달린다 (W 오르기 · A/D 옆걸음 · S 놓기 · 벽을 등지고 점프하면 차고 나가기)",
		"벽 옆에서 달리며 점프 = 벽 달리기, 다시 점프 = 벽 차기",
		"E: 광맥·결정 캐기(누르고 있기), 설비·작업대·밭·비콘 열기 · 북쪽(앞)으로 가면 메마른 골짜기",
		"뒤쪽(+Z) 담장 안은 훈련장 — K를 누르면 연습용 적이 나온다(호스트)",
		"B 건축 모드 (Tab 탭 · 휠 선택 · R 회전 · 좌클릭 설치 · X 철거 · F 같은 것 고르기 · Z 되돌리기 · Esc 닫기) · E 설비 열기",
		"건축 모드: Q 색 고르기 · T 칠하기 · Y 영역 모서리 찍기(두 번) → X 일괄 철거 / U 청사진 복사 · P 청사진 붙여넣기",
		"노란 띠 안쪽이 건축 구역. 화살표는 설비의 입력(파랑)과 출력(주황)",
		"N 기준 생산 라인 한 벌 · F9 부하 시험(설비 504개를 한 번에, 프레임 측정용) — 개발용, 호스트만 · Esc 마우스 풀기",
		"Esc 메뉴(설정, 저장, 나가기) · F6 저장 · F7 난이도(호스트) · 5분마다 자동 저장",
	]
	layer.add_child(hud)
	hud.collapse_help()
	player.hit_confirmed.connect(hud.on_hit)

	build = BuildMode.new()
	build.player = player
	build.hud = hud
	add_child(build)
	panel = StructurePanel.new()
	layer.add_child(panel)
	pause = PauseMenu.new()
	layer.add_child(pause)
	pause.resumed.connect(func() -> void: player.input_enabled = true)
	pause.leave_requested.connect(func() -> void: Net.leave())
	Settings.changed.connect(_apply_settings)
	_apply_settings()
	combat_view = CombatView.new()
	combat_view.player = player
	combat_view.hud = hud
	combat_view.fx = fx
	combat_view.sfx = sfx
	combat_view.yard = yard
	add_child(combat_view)
	# 길찾기 메시는 적을 움직이는 호스트만 필요하다.
	var nav_map := RID()
	if Net.is_host():
		yard.bake()
		nav_map = map.bake()
	Combat.bind_scene(self, Vector3.ZERO, nav_map, map.config(), player.get_rid())
	World.zone_progress_changed.connect(_on_zone_progress)
	World.tech_researched.connect(func(tech_id: StringName, by: String) -> void:
		var tech := Registry.db.tech_by_id(tech_id)
		hud.toast("연구 완료: %s (%s)" % [tech.display_name if tech != null else String(tech_id), by])
		player.refresh_mods())
	World.boss_defeated.connect(func(zone: int) -> void:
		var area := map.area_of_zone(zone)
		var boss_def := Combat.enemy_def(area.boss) if area != null else null
		hud.toast("%s을(를) 쓰러뜨렸습니다. 에너지 코어를 얻었습니다" % (boss_def.display_name if boss_def != null else "우두머리"))
		sfx.play(&"kill", 0.02))

	World.reset.connect(_refresh_nodes)
	World.request_rejected.connect(func(reason: String) -> void: _last_reject = reason)
	Net.disconnected.connect(_on_disconnected)
	_refresh_nodes()

	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--nettest="):
			_nettest = arg.trim_prefix("--nettest=")
			player.force_active = true
			World.settings["difficulty"] = "easy"
			Combat.auto_spawn = false
			Combat.enemy_died.connect(func(_i: int, _p: Vector3, _k: int) -> void: _nettest_died += 1)
			if _nettest == "host":
				Net.role_overrides["visitor"] = Net.Role.VISITOR
			World.ticked.connect(_nettest_tick)
		elif arg.begins_with("--yardshot="):
			_yard_shot(arg.trim_prefix("--yardshot="))
		elif arg.begins_with("--savetest="):
			_save_test(arg.trim_prefix("--savetest="))
		elif arg.begins_with("--buildshot="):
			_build_shot(arg.trim_prefix("--buildshot="))
		elif arg.begins_with("--loadtest="):
			_load_test(arg.trim_prefix("--loadtest="))
		elif arg == "--zonetest":
			_zone_test.call_deferred()
		elif arg == "--slicetest":
			_slice_test()
		elif arg.begins_with("--valleyshot="):
			_valley_shot(arg.trim_prefix("--valleyshot="))
		elif arg == "--buildtest":
			_build_test()
		elif arg == "--combattest":
			_combat_test()
		elif arg.begins_with("--shot="):
			_shot(arg.trim_prefix("--shot="))


func _on_disconnected(reason: String) -> void:
	if OS.get_cmdline_user_args().has("--droptest"):
		# 호스트가 사라졌을 때 클라이언트가 멈추지 않고 빠져나오는지 보는 점검.
		print("DROPTEST client left the world: %s" % reason)
		get_tree().quit(0)
		return
	if _nettest != "":
		print("NETTEST %s disconnected: %s" % [_nettest, reason])
		get_tree().quit(1)
		return
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	MainMenu.remember_disconnect(reason)
	get_tree().change_scene_to_file(MAIN_SCENE)


func _unhandled_input(event: InputEvent) -> void:
	if panel.visible:
		if event.is_action_pressed(&"interact") or event.is_action_pressed(&"pause"):
			_close_panel()
			get_viewport().set_input_as_handled()
		return
	if pause.visible:
		if event.is_action_pressed(&"pause"):
			pause.close()
			get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed(&"pause"):
		player.input_enabled = false
		pause.open()
	elif event.is_action_pressed(&"cycle_difficulty"):
		if Net.is_host():
			World.cycle_difficulty()
			hud.toast("난이도: %s (새로 나오는 적부터 적용)" % World.difficulty_name())
		else:
			hud.toast("난이도는 호스트가 바꿉니다")
	elif event is InputEventMouseButton and event.pressed and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed(&"toggle_help"):
		hud.toggle_help()
	elif event.is_action_pressed(&"save_game"):
		if not Net.is_host():
			hud.toast("저장은 호스트가 합니다")
		elif not Save.save_now():
			hud.toast("이미 저장하는 중입니다")
	elif event.is_action_pressed(&"save_and_exit"):
		Net.leave()
	elif event.is_action_pressed(&"dev_stress"):
		if not Net.is_host():
			hud.toast("부하 시험은 호스트만 (개발용)")
		else:
			var built := World.dev_stress()
			hud.toast("부하 시험: 설비 %d개를 지었습니다. 왼쪽 위 FPS를 보세요" % built if built > 0 else "부하 시험 공장은 이미 지어져 있습니다")
			player.teleport(Vector3(0, 12, 84), PI)
	elif event.is_action_pressed(&"toggle_fullscreen"):
		var full := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED if full else DisplayServer.WINDOW_MODE_FULLSCREEN)
	elif not player.is_active():
		return
	elif event.is_action_pressed(&"interact") and not build.active and not combat_view.reviving():
		var aim := _aim()
		if not aim.is_empty() and (aim["position"] as Vector3).distance_to(player.global_position) < 6.0:
			open_panel(StructureView.structure_id_of(aim["collider"]))
	elif event.is_action_pressed(&"dev_wave"):
		if Net.is_host():
			for spec: Array in [[&"crawler", -6.0], [&"crawler", 6.0], [&"spitter", 0.0]]:
				Combat.spawn_enemy(spec[0], Vector3(spec[1], 0.2, 66.0))
			hud.toast("훈련장에 연습용 적이 나왔습니다")
	elif event.is_action_pressed(&"dev_build_line"):
		build_next_line()


func _apply_settings() -> void:
	player.sens_mult = float(Settings.get_value("sens"))
	player.base_fov = float(Settings.get_value("fov"))


func _on_zone_progress(zone: int, progress: int) -> void:
	var zone_name := Registry.db.zones[zone].display_name
	if progress >= 100:
		hud.toast("%s이(가) 되살아났습니다! 이제 이곳에도 지을 수 있습니다" % zone_name)
		_refresh_nodes()   # 새로 열린 건축 구역의 경계를 그린다
		var rewards := PackedStringArray()
		var zd := Registry.db.zones[zone]
		for i in zd.reward_items.size():
			rewards.append("%s %d" % [Registry.db.item_def(zd.reward_items[i]).display_name, zd.reward_counts[i]])
		if not rewards.is_empty():
			hud.toast("복원 보상: %s" % ", ".join(rewards))
	else:
		hud.toast("%s 복원 %d%%" % [zone_name, progress])


## 지금 할 일 한 줄(화면 위쪽). 월드의 상태만 보고 정한다.
func current_goal() -> String:
	var sim := World.sim
	var zone := map.zone_index
	if zone < 0:
		return ""
	var has := {"plot": false, "gen": false, "smelter": false, "smelted": false, "miner": false}
	for p in sim.plots:
		if p.crop >= 0:
			has["plot"] = true
	has["gen"] = not sim.generators.is_empty()
	for m in sim.crafters:
		if m.def.id == &"smelter":
			has["smelter"] = true
			if m.produced_total > 0:
				has["smelted"] = true
		elif m.def.id == &"miner" and m.produced_total > 0 and not m.out_lines.is_empty():
			has["miner"] = true
	var steps: Array = [
		[has["plot"] or has["gen"], "밭을 놓고(B → 자연 탭) E로 빛잎 씨앗을 심으세요"],
		[has["gen"] and has["smelter"], "작업대(E)에서 빛잎으로 바이오 연료를 만들고, 발전기와 제련기를 지으세요"],
		[has["smelted"], "광맥을 E로 캐서 제련기에 넣고, 발전기에 연료를 넣어 주괴를 만드세요"],
		[has["miner"], "채굴기 → 분배기 → 제련기 → 저장소를 벨트로 이어 자동으로 돌리세요"],
		[sim.boss_defeated(zone), "북쪽 골짜기 끝의 수호체를 쓰러뜨려 에너지 코어를 얻으세요"],
		[sim.beacon_of(zone) != null, "골짜기 한가운데에 복원 비콘을 세우세요 (에너지 코어 1, 철 주괴 30, 정밀 부품 4)"],
		[sim.zone_restored(zone), "정화 캡슐(오염 결정 1 + 빛잎 2)을 만들어 비콘에 넣으세요 — 복원 %d%%" % sim.zone_progress(zone)],
	]
	# 뒤 단계를 이미 해냈으면 앞 단계는 건너뛴 것으로 본다.
	var next := 0
	for i in steps.size():
		if steps[i][0]:
			next = i + 1
	# 골짜기를 끝냈으면 다음 구역으로 이어진다.
	if next >= steps.size() and map.areas.size() > 1 and map.areas[1].index >= 0:
		var z2 := map.areas[1].index
		var zd := Registry.db.zones[z2]
		var cost2 := Registry.db.item_def(zd.capsule_item).display_name
		steps = [
			[sim.boss_defeated(z2) or sim.beacon_of(z2) != null, "정원 동쪽에 %s 입구가 열렸습니다. 동쪽 끝의 채석 거신을 쓰러뜨리세요 (포탑은 엄폐물로 사선을 끊으세요)" % zd.display_name],
			[sim.beacon_of(z2) != null, "%s 한가운데에 복원 비콘을 세우세요 (에너지 코어 1, 철 주괴 30, 정밀 부품 4)" % zd.display_name],
			[sim.zone_restored(z2), "%s을 비콘에 넣으세요 — %s 복원 %d%%" % [cost2, zd.display_name, sim.zone_progress(z2)]],
		]
		next = 0
		for i in steps.size():
			if steps[i][0]:
				next = i + 1
	if next >= steps.size():
		return "목표 완료: 모든 구역이 되살아났습니다. 자유롭게 짓고 가꾸세요"
	return "목표 %d/%d  %s" % [next + 1, steps.size(), steps[next][1]]


func open_panel(id: int) -> bool:
	if not panel.open(id):
		return false
	player.input_enabled = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	return true


func _close_panel() -> void:
	panel.close()
	player.input_enabled = true
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _aim() -> Dictionary:
	var from := player.camera.global_position
	var q := PhysicsRayQueryParameters3D.create(from, from - player.camera.global_basis.z * 15.0)
	q.exclude = [player.get_rid()]
	return get_world_3d().direct_space_state.intersect_ray(q)


## 아직 비어 있는 첫 번째 광맥 자리에 기준 생산 라인을 짓는다. 지었으면 true.
func build_next_line() -> bool:
	for origin in World.DEV_LINE_ORIGINS:
		if not World.sim.occupancy.has(origin + (ReferenceLine.MACHINES[0][1] as Vector3i)):
			build_line(origin)
			return true
	_last_reject = "빈 광맥 자리가 없음"
	return false


## 개발용(호스트만): 재료를 지급받고 기준 생산 라인을 한 번에 짓는다.
func build_line(origin: Vector3i) -> void:
	if not Net.is_host():
		_last_reject = "기준 라인 건설은 호스트만 (개발용)"
		return
	World.grant(1, {"iron_ingot": 80, "biofuel": 10})
	for m in ReferenceLine.MACHINES:
		World.request_place(m[0], origin + (m[1] as Vector3i), 0)
	for i in ReferenceLine.BELTS.size():
		World.request_place_belt(&"belt", ReferenceLine.belt_path(origin, i))
	var gen: int = World.sim.occupancy.get(origin + ReferenceLine.GENERATOR_CELL, 0)
	if gen != 0:
		# 멀리서 넣는 것이므로 거리 검사를 거치지 않고 이벤트로 직접 넣는다.
		World._emit_event("insert", [gen, "biofuel", 10, World.my_key()])


func _process(delta: float) -> void:
	_state_timer += delta
	if _state_timer >= STATE_INTERVAL:
		_state_timer = 0.0
		World.send_player_state(player.global_position, player.yaw, player.pitch, player.crouching)
	if player.global_position.y < -20.0:
		player.teleport(Vector3(0, 0.05, 0), 0.0)
	if World.sim == null:
		return
	map.update_atmosphere(player.global_position, delta)
	# E를 누르고 있으면 조준한 광맥·결정을 계속 캔다.
	_gather_timer -= delta
	if _gather_timer <= 0.0 and player.is_active() and not build.active and Input.is_action_pressed(&"interact"):
		var aim := _aim()
		if not aim.is_empty() and (aim["collider"] as Object).has_meta(&"gather_cell") \
				and (aim["position"] as Vector3).distance_to(player.global_position) < World.GATHER_RANGE:
			_gather_timer = 0.25
			World.request("gather", [(aim["collider"] as Object).get_meta(&"gather_cell")])
			player.viewmodel.dip(0.4)
	_goal_timer -= delta
	if _goal_timer <= 0.0:
		_goal_timer = 0.5
		hud.goal_text = current_goal()
	var role: String = ["소유자", "건설자", "방문자"][Net.role_of(Net.my_id())]
	var mode := "호스트" if Net.is_host() else "참가자"
	hud.message = "%s · %s · 접속 %d명 · 난이도 %s · 구조물 %d · 적 %d%s%s" % [
		mode, role, Net.players.size(), World.difficulty_name() if Net.is_host() else "호스트 설정", World.sim.structures.size(), Combat.enemies.size(),
		" · 재동기화 %d회" % World.resync_count if World.resync_count > 0 else "",
		" · 거절: %s" % _last_reject if _last_reject != "" else ""]


func _refresh_nodes() -> void:
	for c in _node_markers.get_children():
		c.queue_free()
	if World.sim == null:
		return
	# 광맥과 결정 덩어리: 조준하고 E로 캔다. 채굴기를 올릴 수 있게 낮고 납작하다.
	for cell: Vector3i in World.sim.nodes:
		var crystal := Registry.db.item_ids[World.sim.nodes[cell]] == &"taint_crystal"
		var body := StaticBody3D.new()
		body.set_meta(&"gather_cell", cell)
		body.position = Vector3(cell) + Vector3(0.5, 0.0, 0.5)
		var mi := MeshInstance3D.new()
		var mat := StandardMaterial3D.new()
		var shape := CylinderShape3D.new()
		if crystal:
			var prism := PrismMesh.new()
			prism.size = Vector3(1.4, 2.0, 1.4)
			mi.mesh = prism
			mi.position.y = 1.0
			mat.albedo_color = Color(0.62, 0.3, 0.85)
			mat.emission_enabled = true
			mat.emission = Color(0.45, 0.15, 0.7)
			shape.radius = 0.7
			shape.height = 2.0
		else:
			var lump := CylinderMesh.new()
			lump.top_radius = 1.3
			lump.bottom_radius = 1.6
			lump.height = 0.35
			mi.mesh = lump
			mi.position.y = 0.175
			mat.albedo_color = Color(0.5, 0.35, 0.25)
			shape.radius = 1.5
			shape.height = 0.35
		mi.material_override = mat
		var col := CollisionShape3D.new()
		col.shape = shape
		col.position.y = shape.height * 0.5
		body.add_child(mi)
		body.add_child(col)
		_node_markers.add_child(body)
	# 건축 구역: 높은 단은 실제 지형(발판과 경사로)으로, 가장자리는 띠로 표시한다.
	for zone in World.sim.build_zones:
		var zx := float(zone[0])
		var zz := float(zone[1])
		var w := float(zone[2])
		var d := float(zone[3])
		var gy := float(zone[4])
		if gy > 0.0:
			_zone_box(Vector3(zx + w * 0.5, gy * 0.5, zz + d * 0.5), Vector3(w, gy, d), Color(0.4, 0.46, 0.38), Vector3.ZERO, true)
			var run := gy * 2.0
			_zone_box(Vector3(zx - run * 0.5, gy * 0.5 - 0.15, zz + d * 0.5), Vector3(sqrt(run * run + gy * gy), 0.3, 6.0),
				Color(0.5, 0.46, 0.4), Vector3(0, 0, rad_to_deg(atan2(gy, run))), true)
		var edge := Color(0.95, 0.85, 0.35)
		var y := gy + 0.03
		_zone_box(Vector3(zx + w * 0.5, y, zz), Vector3(w, 0.06, 0.25), edge, Vector3.ZERO, false)
		_zone_box(Vector3(zx + w * 0.5, y, zz + d), Vector3(w, 0.06, 0.25), edge, Vector3.ZERO, false)
		_zone_box(Vector3(zx, y, zz + d * 0.5), Vector3(0.25, 0.06, d), edge, Vector3.ZERO, false)
		_zone_box(Vector3(zx + w, y, zz + d * 0.5), Vector3(0.25, 0.06, d), edge, Vector3.ZERO, false)


func _zone_box(pos: Vector3, size: Vector3, color: Color, rot_deg: Vector3, solid: bool) -> void:
	var mesh := BoxMesh.new()
	mesh.size = size
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	var mat := ShaderMaterial.new()
	mat.shader = GRID_SHADER
	mat.set_shader_parameter(&"base_color", color)
	mat.set_shader_parameter(&"line_color", color.darkened(0.25))
	mi.material_override = mat
	var holder: Node3D = StaticBody3D.new() if solid else Node3D.new()
	holder.position = pos
	holder.rotation_degrees = rot_deg
	holder.add_child(mi)
	if solid:
		var shape := BoxShape3D.new()
		shape.size = size
		var col := CollisionShape3D.new()
		col.shape = shape
		holder.add_child(col)
	_node_markers.add_child(holder)


func _build_environment() -> void:
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.25, 0.45, 0.75)
	sky_mat.sky_horizon_color = Color(0.72, 0.8, 0.85)
	sky_mat.ground_bottom_color = Color(0.2, 0.25, 0.22)
	sky_mat.ground_horizon_color = Color(0.72, 0.8, 0.85)
	var sky := Sky.new()
	sky.sky_material = sky_mat
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.9
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var world_env := WorldEnvironment.new()
	world_env.environment = env
	add_child(world_env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -35, 0)
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 120.0
	add_child(sun)
	_env = env


# ---------------------------------------------------------------------------
# 자동 통합 점검. 모든 프로세스가 같은 틱에 상태 해시를 출력하고, 스크립트가 비교한다.
# ---------------------------------------------------------------------------

func _nettest_tick(tick: int) -> void:
	if _nettest_start < 0:
		_nettest_start = tick
	var since := tick - _nettest_start
	match _nettest:
		"host":
			if tick == 20:
				build_line(World.DEV_LINE_ORIGINS[0])
			elif tick == 30:
				# 누구의 감지 범위에도 들지 않는 먼 곳에 과녁용 적을 하나 둔다.
				Combat.spawn_enemy(&"spitter", Vector3(0, 0.1, 68))
			elif tick == 150:
				Combat.damage_player(_peer_named("late"), 9999.0)
			elif tick == 120:
				build_line(World.DEV_LINE_ORIGINS[1])
				# 가동 중인 첫 라인의 벨트 하나를 철거한다.
				var belt_cell := ReferenceLine.belt_path(World.DEV_LINE_ORIGINS[0], 5)[0]
				World.request_remove(World.sim.occupancy.get(belt_cell, 0))
		"client":
			if since == 30:
				World.request_place(&"storage", Vector3i(-20, 0, -10), 0)
				# 클라이언트가 보내는 다른 종류의 요청들: 장식 놓기, 탄약 쓰기, 밭 만들고 심기.
				World.request_place_free(&"lamp", player.global_position + Vector3(1, 0, 1), 30)
				World.request("consume", ["rifle_ammo", 10])
				World.request_place(&"plot", Vector3i(4, 0, 4), 0)
			elif since == 40:
				World.request("plant", [World.sim.occupancy.get(Vector3i(4, 0, 4), 0), "glowleaf_seed"])
			elif since >= 110 and since < 130 and since % 2 == 0 and not Combat.enemies.is_empty():
				# 적을 맞혔다고 보고한다(체력 40, 먼 거리 몸통 7.2 → 6발).
				Combat.begin_shot(&"rifle", player.global_position, Vector3(0, 1, 68))
				Combat.queue_hit(Combat.enemies.keys()[0], false)
			elif since == 150:
				Combat.request_revive(_peer_named("late"))
		"visitor":
			if since == 10:
				World.request_place(&"storage", Vector3i(-25, 0, -10), 0)
				# 한 프레임에 세 번 보고: 첫 번째만 받아들여져야 한다.
				for i in 3:
					Combat._req_hits.rpc_id(1, "rifle", PackedInt32Array([1]), PackedInt32Array([0]))
	var mine := Combat.my_vitals()
	if mine != null and mine.state == Combat.PState.DOWNED:
		_nettest_was_downed = true
	if tick == NETTEST_END_TICK:
		print("NETTEST %s hash=%s structures=%d players=%d remote_seen=%d resyncs=%d rejected=%s enemies=%d died_seen=%d bad_shots=%d downed=%s hp=%d" % [
			_nettest, World.sim.state_hash(), World.sim.structures.size(), Net.players.size(),
			remotes.seen.size(), World.resync_count, _last_reject if _last_reject != "" else "-",
			Combat.enemies.size(), _nettest_died, Combat.rejected_shots, _nettest_was_downed,
			roundi(mine.hp) if mine != null else -1])
	# 호스트는 클라이언트가 마지막 틱을 받을 시간을 주고 끝낸다.
	if tick == NETTEST_END_TICK + (20 if _nettest == "host" else 0):
		get_tree().quit(0)


## 기준 라인을 짓고 잠시 돌린 뒤 화면을 저장한다(렌더링 확인용).
func _shot(path: String) -> void:
	player.force_active = true
	build_line(World.DEV_LINE_ORIGINS[1])
	player.teleport(Vector3(-2, 6, -14), deg_to_rad(8.0))
	player.gravity = 0.0
	player.pitch = deg_to_rad(-22.0)
	World.remote_player_state.emit(99, Vector3(-4, 0, -20), 0.6, 0.0, false)
	while World.sim.tick_count < 300:
		await get_tree().physics_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	get_tree().quit()


# ---------------------------------------------------------------------------
# 전투 자동 점검 (혼자, 화면 없이): `godot --headless -- --single --combattest`
# ---------------------------------------------------------------------------

func _combat_test() -> void:
	var errors: PackedStringArray = []
	World.settings["difficulty"] = "easy"   # 기준 수치로 점검한다
	player.force_active = true
	Combat.auto_spawn = false
	await _wait(0.5)

	# 길찾기: 엄폐물을 사이에 둔 두 점 사이에 경로가 나온다.
	var path := Combat.find_path(Vector3(-3, 0, 33), Vector3(-3, 0, 39))
	if path.size() < 2:
		errors.append("길찾기 경로가 없음 (점 %d개)" % path.size())

	# 돌진형: 다가와서 때린다.
	player.teleport(Vector3(0, 0.05, 20), PI)
	await _wait(0.3)
	var crawler := Combat.spawn_enemy(&"crawler", Vector3(0, 0.1, 34))
	await _wait(5.0)
	var me := Combat.my_vitals()
	if me.hp >= CombatRules.MAX_HP:
		errors.append("돌진형이 5초 안에 피해를 주지 못함 (거리 %.1f)" % crawler.global_position.distance_to(player.global_position))

	# 사격: 보고 → 호스트 검증 → 처치 → 전리품 굴림.
	player.equip_by_id(&"rifle")
	await _wait(0.4)
	var shots := 0
	while is_instance_valid(crawler) and Combat.enemies.has(crawler.net_id) and shots < 40:
		_aim_at(crawler.global_position + Vector3(0, 0.5, 0))
		await get_tree().process_frame
		player.gun.mag = 30
		player.gun.cooldown = 0.0
		player.gun.bloom = 0.0
		player._shoot()
		shots += 1
		await _wait(0.12)
	if Combat.kills != 1:
		errors.append("소총 %d발로 돌진형을 처치하지 못함" % shots)
	elif shots < 4 or shots > 12:
		errors.append("돌진형 처치에 %d발 (체력 60, 피해 12 → 5발 안팎이어야 함)" % shots)

	# 난이도: "보통"에서는 적 체력 1.35배, 받는 피해 1.3배.
	World.settings["difficulty"] = "normal"
	var tough := Combat.spawn_enemy(&"crawler", Vector3(28, 0.1, 72))
	if not is_equal_approx(tough.max_hp, 60.0 * 1.35):
		errors.append("보통 난이도의 돌진형 체력 %.1f (기대 81)" % tough.max_hp)
	var hp_before_hit := Combat.my_vitals().hp
	Combat.damage_player(1, 10.0)
	if not is_equal_approx(hp_before_hit - Combat.my_vitals().hp, 13.0):
		errors.append("보통 난이도에서 받은 피해 %.1f (기대 13)" % (hp_before_hit - Combat.my_vitals().hp))
	Combat._damage_enemy(tough, 9999.0, 0)
	World.settings["difficulty"] = "easy"

	# 검증: 연사 간격보다 빠른 보고, 모르는 무기는 거절된다.
	var dummy := Combat.spawn_enemy(&"spitter", Vector3(25, 0.1, 70))
	var rejected_before := Combat.rejected_shots
	Combat._do_hits(1, "rifle", PackedInt32Array([dummy.net_id]), PackedInt32Array([0]))
	Combat._do_hits(1, "rifle", PackedInt32Array([dummy.net_id]), PackedInt32Array([0]))
	Combat._do_hits(1, "nope", PackedInt32Array([dummy.net_id]), PackedInt32Array([0]))
	Combat._do_hits(1, "rifle", PackedInt32Array([dummy.net_id, dummy.net_id]), PackedInt32Array([0, 0]))
	if Combat.rejected_shots - rejected_before != 3:
		errors.append("잘못된 사격 보고 3건 중 %d건만 거절됨" % (Combat.rejected_shots - rejected_before))
	if absf(dummy.hp - (dummy.max_hp - CombatRules.hit_damage(Combat.weapons[&"rifle"], dummy.global_position.distance_to(player.global_position), false))) > 0.01:
		errors.append("거절된 보고가 피해를 줌 (체력 %.1f / %.1f)" % [dummy.hp, dummy.max_hp])
	Combat._damage_enemy(dummy, 9999.0, 1)

	# 근접 공격: 돌진형(체력 60)은 두 번에 쓰러지고, 맞으면 움찔해 공격이 끊긴다.
	await _wait(5.5)
	player.teleport(Vector3(-10, 0.05, 20), PI)
	await _wait(0.3)
	var kills_melee := Combat.kills
	var brawler := Combat.spawn_enemy(&"crawler", Vector3(-10, 0.1, 22.2))
	await _wait(0.25)
	_aim_at(brawler.global_position + Vector3(0, 0.6, 0))
	await get_tree().process_frame
	player.try_melee()
	await _wait(0.1)
	if not is_instance_valid(brawler) or absf(brawler.hp - (60.0 - CombatRules.MELEE_DAMAGE)) > 0.01 or brawler.attacking:
		errors.append("근접 공격 1타: 체력 %.0f, 공격 중=%s" % [brawler.hp if is_instance_valid(brawler) else -1.0, brawler.attacking if is_instance_valid(brawler) else false])
	Combat._do_melee(1, PackedInt32Array([brawler.net_id]))   # 너무 빠른 보고는 거절된다
	if is_instance_valid(brawler) and brawler.hp < 10.0:
		errors.append("너무 빠른 근접 공격 보고가 받아들여짐")
	await _wait(CombatRules.MELEE_INTERVAL)
	# 밀려났던 적이 다시 닿는 거리로 올 때까지 기다린다.
	var waited_melee := 0.0
	while is_instance_valid(brawler) and brawler.global_position.distance_to(player.global_position) > 2.2 and waited_melee < 3.0:
		await _wait(0.05)
		waited_melee += 0.05
	if is_instance_valid(brawler):
		_aim_at(brawler.global_position + Vector3(0, 0.6, 0))
		await get_tree().process_frame
		player.try_melee()
	await _wait(0.2)
	if Combat.kills - kills_melee != 1:
		errors.append("근접 공격 두 번으로 돌진형을 쓰러뜨리지 못함")

	# 원거리형: 시야가 트인 곳에서 침을 쏴 맞힌다.
	await _wait(5.5)   # 체력 회복 대기
	player.teleport(Vector3(-20, 0.05, 20), PI)
	await _wait(0.3)
	var hp_before := Combat.my_vitals().hp
	var spitter := Combat.spawn_enemy(&"spitter", Vector3(-20, 0.1, 26))
	await _wait(4.5)
	if Combat.my_vitals().hp >= hp_before:
		errors.append("원거리형이 4.5초 안에 맞히지 못함")
	if is_instance_valid(spitter) and spitter.global_position.distance_to(player.global_position) < 8.0:
		errors.append("원거리형이 거리를 벌리지 않음 (%.1fm)" % spitter.global_position.distance_to(player.global_position))
	if is_instance_valid(spitter):
		Combat._damage_enemy(spitter, 9999.0, 1)

	# 수류탄: 뭉쳐 있는 적 셋에게 던진다.
	var kills_before := Combat.kills
	player.teleport(Vector3(10, 0.05, 20), PI)
	await _wait(0.3)
	# 자리를 지키는 원거리형으로 시험한다(돌진형은 폭발 전에 달려 나온다).
	for i in 3:
		Combat.spawn_enemy(&"spitter", Vector3(9.0 + i, 0.1, 34))
	_aim_at(Vector3(10, 0.3, 34))
	await get_tree().process_frame
	var forward := -player.camera.global_basis.z
	Combat.request_throw(player.camera.global_position + forward * 0.6, forward * CombatView.THROW_SPEED + Vector3(0, 4, 0))
	await _wait(2.6)
	if Combat.kills - kills_before < 2:
		errors.append("수류탄으로 %d마리만 처치" % (Combat.kills - kills_before))
	if Combat.my_grenades != CombatRules.GRENADE_MAX - 1:
		errors.append("수류탄 개수 %d (기대 %d)" % [Combat.my_grenades, CombatRules.GRENADE_MAX - 1])
	for id: int in Combat.enemies.keys():
		Combat._damage_enemy(Combat.enemies[id], 9999.0, 1)

	# 전리품: 지금까지의 처치로 뭔가는 얻었어야 한다(확률이지만 6마리 모두 꽝일 확률은 1% 미만).
	if World.my_count(&"scrap") + World.my_count(&"taint_crystal") == 0:
		errors.append("처치 %d회 동안 전리품이 하나도 없음" % Combat.kills)

	# 쓰러짐 → 혼자면 3초 뒤 시작 지점에서 다시 일어난다.
	Combat.damage_player(1, 9999.0)
	await _wait(0.2)
	if not player.downed or player.is_active():
		errors.append("체력 0인데 쓰러지지 않음")
	await _wait(CombatRules.SOLO_RESPAWN_SECONDS + 0.5)
	if player.downed or Combat.my_vitals().hp < CombatRules.MAX_HP or player.global_position.length() > 2.0:
		errors.append("다시 일어나지 못함 (쓰러짐=%s, 위치 %s)" % [player.downed, player.global_position])

	if errors.is_empty():
		print("COMBATTEST OK (처치 %d)" % Combat.kills)  # 소총 1 + 난이도 1 + 근접 1 + 정리 2 + 수류탄 3
	else:
		for e in errors:
			print("COMBATTEST FAIL: %s" % e)
	get_tree().quit(0 if errors.is_empty() else 1)


func _peer_named(peer_name: String) -> int:
	for peer: int in Net.players:
		if (Net.players[peer] as Dictionary).get("name", "") == peer_name:
			return peer
	return -1


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


func _aim_at(point: Vector3) -> void:
	var d := point - player.camera.global_position
	player.yaw = atan2(-d.x, -d.z)
	player.pitch = atan2(d.y, Vector2(d.x, d.z).length())
	player._recoil = Vector2.ZERO
	player._recoil_target = Vector2.ZERO
	player._shake = 0.0


## 전투 구역 화면을 저장한다(렌더링 확인용).
func _yard_shot(path: String) -> void:
	player.force_active = true
	Combat.auto_spawn = false
	player.teleport(Vector3(4, 0.05, 17), PI + 0.25)
	player.pitch = deg_to_rad(-4.0)
	await _wait(0.5)
	Combat.spawn_enemy(&"crawler", Vector3(2, 0.1, 27))
	Combat.spawn_enemy(&"spitter", Vector3(-4, 0.1, 40))
	Combat.spawn_enemy(&"spitter", Vector3(8, 0.1, 34))
	Combat.damage_player(1, 35.0)
	await _wait(1.6)
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	get_tree().quit()


## 저장/이어하기 점검 (tools/save_test.sh). write: 공장을 짓고 저장한다. read: 불러온 상태를 출력한다.
func _save_test(mode: String) -> void:
	player.force_active = true
	Combat.auto_spawn = false
	Save.autosave_enabled = false
	if mode == "write":
		player.teleport(Vector3(-6, 0.25, -5), 1.25)
		await _wait(0.4)   # 내 위치가 호스트에 알려진 뒤에 요청한다(거리 검사)
		build_line(World.DEV_LINE_ORIGINS[0])
		World.request_place(&"plot", Vector3i(7, 0, -9), 0)
		World.request("plant", [World.sim.occupancy.get(Vector3i(7, 0, -9), 0), "glowleaf_seed"])
		World.request_place(&"floor", Vector3i(-8, 0, -8), 0)
		World.request_place_free(&"lamp", Vector3(-6.5, 0.2, -6.5), 45)
		while World.sim.tick_count < 150:
			await get_tree().physics_frame
		await get_tree().process_frame   # 마지막 위치 보고가 나가도록
		await _wait(0.1)
		World.tick_enabled = false
		# 틱이 더 돌기 전에 같은 프레임에서 해시를 찍고 저장한다.
		print("SAVETEST write id=%s tick=%d hash=%s structures=%d" % [
			Save.world_id, World.sim.tick_count, World.sim.state_hash(), World.sim.structures.size()])
		var ok := Save.save_now(true)
		print("SAVETEST saved=%s" % ok)
		get_tree().quit(0 if ok else 1)
	else:
		await get_tree().process_frame
		var p := player.global_position
		print("SAVETEST read id=%s tick=%d hash=%s structures=%d pos=%.1f,%.1f yaw=%.2f ingots=%d" % [
			Save.world_id, World.sim.tick_count, World.sim.state_hash(), World.sim.structures.size(),
			p.x, p.z, player.yaw, World.my_count(&"iron_ingot")])
		get_tree().quit(0)


# ---------------------------------------------------------------------------
# 건축·제작·밭·탄약 자동 점검 (혼자, 화면 없이): `godot --headless -- --single --buildtest`
# ---------------------------------------------------------------------------

func _build_test() -> void:
	var errors: PackedStringArray = []
	player.force_active = true
	Combat.auto_spawn = false
	Save.autosave_enabled = false
	player.teleport(Vector3(6, 0.05, -6), 0.0)
	await _wait(0.4)
	var ingot := func() -> int: return World.my_count(&"iron_ingot")
	if ingot.call() != 40:
		errors.append("시작 주괴 %d (기대 40)" % ingot.call())
	build.set_active(true)

	# 바닥 → 벽 → 벽 위의 2층 바닥.
	_place_at(&"floor", Vector3(1, 0, -6))
	var floor1: int = World.sim.plates.get(Vector3i(0, 0, -8), 0)
	if floor1 == 0 or ingot.call() != 38:
		errors.append("바닥 설치 실패 (주괴 %d)" % ingot.call())
	_place_at(&"wall", Vector3(1, 0, -7.9))
	var wall_id: int = World.sim.walls.get(Vector4i(0, 0, -8, 0), 0)
	if wall_id == 0:
		errors.append("벽 설치 실패: %s" % build.reason)
	build.select(&"floor")
	build.update_target(Vector3(20, 4.0, -20), Vector3.UP, true)
	if build.reason != "no_support":
		errors.append("허공의 2층 바닥이 '%s' (기대 no_support)" % build.reason)
	_place_at(&"floor", Vector3(1, 4.0, -7))
	if not World.sim.plates.has(Vector3i(0, 4, -8)):
		errors.append("벽 위 2층 바닥 설치 실패: %s" % build.reason)

	# 설비 설치와 되돌리기: 비용이 빠졌다가 전액 돌아온다.
	var before: int = ingot.call()
	_place_at(&"smelter", Vector3(8.5, 0, -3.5))
	if ingot.call() != before - 10 or build.undo_count() != 4:
		errors.append("제련기 설치 후 주괴 %d, 되돌리기 %d개" % [ingot.call(), build.undo_count()])
	build.undo()
	if ingot.call() != before or World.sim.occupancy.has(Vector3i(7, 0, -5)):
		errors.append("되돌리기 후 주괴 %d (기대 %d)" % [ingot.call(), before])
	# 철거를 되돌리면 다시 선다.
	build.remove(wall_id)
	if World.sim.walls.has(Vector4i(0, 0, -8, 0)):
		errors.append("벽 철거 실패")
	build.undo()
	if not World.sim.walls.has(Vector4i(0, 0, -8, 0)) or ingot.call() != before:
		errors.append("철거 되돌리기 실패 (주괴 %d)" % ingot.call())

	# 벨트: 두 번 클릭해 ㄱ자로.
	build.select(&"belt")
	build.update_target(Vector3(6.5, 0, -1.5), Vector3.UP, true)
	build.confirm()
	build.update_target(Vector3(9.5, 0, -0.5), Vector3.UP, true)
	build.confirm()
	var belt: SimStructure = World.sim.structures.get(World.sim.occupancy.get(Vector3i(9, 0, -1), 0))
	if belt == null or belt.cells.size() != 5 or ingot.call() != before - 2:
		errors.append("벨트 설치 실패: %s (주괴 %d)" % [build.reason, ingot.call()])

	# 장식(자유 배치), 살 수 없는 것.
	_place_at(&"lamp", Vector3(5.2, 0, -2.6))
	if World.sim.decor_count != 1:
		errors.append("등불 설치 실패: %s" % build.reason)
	build.select(&"assembler")
	build.update_target(Vector3(20, 0, -3), Vector3.UP, true)
	if build.reason != "cannot_afford":
		errors.append("정밀 부품 없이 조립기가 '%s' (기대 cannot_afford)" % build.reason)

	# 작업대: 손 제작.
	_place_at(&"workbench", Vector3(4.5, 0, -10.5))
	var bench: int = World.sim.occupancy.get(Vector3i(3, 0, -12), 0)
	build.set_active(false)
	if not open_panel(bench):
		errors.append("작업대 패널이 열리지 않음")
	var ammo_before := World.my_count(&"rifle_ammo")
	before = ingot.call()
	panel.act("craft", ["make_rifle_ammo", 1])
	if World.my_count(&"rifle_ammo") != ammo_before + 30 or ingot.call() != before - 1:
		errors.append("탄약 제작 실패")
	_close_panel()

	# 밭: 심고, 물 주고, 수확.
	build.set_active(true)
	_place_at(&"plot", Vector3(8.5, 0, -8.5))
	build.set_active(false)
	var plot: SimStructure = World.sim.structures.get(World.sim.occupancy.get(Vector3i(7, 0, -9), 0))
	if plot == null:
		errors.append("밭 설치 실패: %s" % build.reason)
	else:
		open_panel(plot.id)
		panel.act("plant", [plot.id, "glowleaf_seed"])
		panel.act("water", [plot.id])
		if plot.crop < 0 or not plot.watered or World.my_count(&"glowleaf_seed") != 3:
			errors.append("심기/물 주기 실패")
		plot.growth = Registry.db.crops[plot.crop].grow_ticks - 3   # 2분을 기다리지 않는다
		await _wait(0.6)
		panel.act("harvest", [plot.id])
		if World.my_count(&"glowleaf") != 4 or World.sim.plot_state(plot) != "empty":
			errors.append("수확 실패 (빛잎 %d)" % World.my_count(&"glowleaf"))
		_close_panel()

	# 발전기와 제련기를 손으로 돌린다: 광석을 넣고 주괴를 꺼낸다.
	build.set_active(true)
	_place_at(&"bio_generator", Vector3(12.5, 0, -6.5))
	_place_at(&"smelter", Vector3(8.5, 0, -4.5))
	build.set_active(false)
	var gen: int = World.sim.occupancy.get(Vector3i(11, 0, -7), 0)
	var smelter: int = World.sim.occupancy.get(Vector3i(7, 0, -6), 0)
	if gen == 0 or smelter == 0:
		errors.append("발전기/제련기 설치 실패: %s (주괴 %d)" % [build.reason, ingot.call()])
	else:
		World.grant(1, {"biofuel": 1, "iron_ore": 4})
		open_panel(gen)
		panel.act("insert", [gen, "biofuel", 9999])
		_close_panel()
		open_panel(smelter)
		panel.act("insert", [smelter, "iron_ore", 9999])
		before = ingot.call()
		await _wait(9.0)
		panel.act("take", [smelter, "iron_ingot", 9999])
		_close_panel()
		if ingot.call() != before + 4 or World.my_count(&"iron_ore") != 0:
			errors.append("손 제련 실패: 주괴 %d → %d" % [before, ingot.call()])

	# 탄약: 재장전하면 소지품에서 빠진다. 탄약이 없으면 장전되지 않는다.
	player.equip_by_id(&"rifle")
	await _wait(0.4)
	ammo_before = World.my_count(&"rifle_ammo")
	player.gun.mag = 5
	player.try_reload()
	await _wait(player.gun.def.reload_time + 0.4)
	if player.gun.mag != 30 or World.my_count(&"rifle_ammo") != ammo_before - 25:
		errors.append("재장전: 탄창 %d, 소지 탄약 %d → %d" % [player.gun.mag, ammo_before, World.my_count(&"rifle_ammo")])
	World.request("consume", ["rifle_ammo", 1000])
	player._ammo_asks.clear()
	player.gun.mag = 0
	player.try_reload()
	await _wait(0.3)
	if player.gun.is_reloading() or player.gun.mag != 0:
		errors.append("탄약 없이 재장전됨")

	# 탭과 지붕, 포트 표시.
	build.select(&"roof")
	if build.selected().id != &"roof" or build.tab != 0:
		errors.append("지붕 선택 실패")
	build.next_tab()
	if build.selected().tab != &"industry":
		errors.append("탭 넘기기 실패: %s" % build.selected().tab)
	if StructureView.port_markers(Registry.db.structures[&"smelter"], Vector3i.ZERO, 0).size() != 2 \
			or StructureView.port_markers(Registry.db.structures[&"floor"], Vector3i.ZERO, 0).size() != 0:
		errors.append("포트 표시 개수가 다름")

	# 연구: 잠긴 설비는 지을 수 없고, 작업대에서 재료를 내면 열린다.
	player.teleport(Vector3(6, 0.05, -8), 0.0)
	await _wait(0.3)
	build.set_active(true)
	build.select(&"solar_panel")
	build.update_target(Vector3(-10.5, 0, -10.5), Vector3.UP, true)
	if build.reason != "locked":
		errors.append("연구 전 태양광이 '%s' (기대 locked)" % build.reason)
	_last_reject = ""
	World.request_place(&"solar_panel", Vector3i(-11, 0, -11), 0)   # 미리보기를 건너뛴 요청도 호스트가 막는다
	if _last_reject != "locked":
		errors.append("잠긴 설비의 설치 요청이 '%s'" % _last_reject)
	build.set_active(false)
	open_panel(bench)
	panel.act("research", ["solar_power"])
	if World.sim.tech_done(Registry.db.tech_by_id(&"solar_power").index):
		errors.append("재료 없이 연구가 됨")
	panel.act("research", ["wind_power"])
	World.grant(1, {"precision_part": 5, "scrap": 4, "iron_ingot": 20})   # 연구에 4, 패널 설치에 1
	panel.act("research", ["solar_power"])
	_close_panel()
	if not World.sim.tech_done(Registry.db.tech_by_id(&"solar_power").index) or World.my_count(&"scrap") != 0:
		errors.append("태양광 연구 실패 (고철 %d)" % World.my_count(&"scrap"))
	if World.sim.tech_done(Registry.db.tech_by_id(&"wind_power").index):
		errors.append("선행 연구 없이 풍력이 연구됨")
	build.set_active(true)
	_place_at(&"solar_panel", Vector3(-10.5, 0, -10.5))
	build.set_active(false)
	if World.sim.occupancy.get(Vector3i(-11, 0, -11), 0) == 0:
		errors.append("연구 뒤에도 태양광 설치 실패: %s" % build.reason)

	# 새 설비가 건축 목록에 있고, 벨트의 끝점이 높으면 경사 벨트가 된다.
	for id: StringName in [&"belt_fast", &"solar_panel", &"wind_turbine", &"battery", &"sprinkler", &"harvester"]:
		build.select(id)
		if build.selected().id != id:
			errors.append("건축 목록에 %s 가 없음" % id)
	World.grant(1, {"iron_ingot": 10})
	build.set_active(true)
	build.select(&"belt")
	build.update_target(Vector3(-4.5, 0, -6.5), Vector3.UP, true)
	build.confirm()
	build.update_target(Vector3(1.5, 4.2, -6.5), Vector3.UP, true)   # 2층 바닥 위(벽 위에 올린 바닥)
	var slope: Array = build._target.get("path", [])
	if build.reason != "" or slope.size() != 7 or (slope[-1] as Vector3i).y != 4 or (slope[0] as Vector3i).y != 0:
		errors.append("경사 벨트 미리보기: '%s', 칸 %d" % [build.reason, slope.size()])
	build.confirm()
	if not World.sim.occupancy.has(Vector3i(1, 4, -7)):
		errors.append("경사 벨트 설치 실패")
	build.select(&"belt")
	build.update_target(Vector3(-4.5, 0, -3.5), Vector3.UP, true)
	build.confirm()
	build.update_target(Vector3(-3.5, 4.2, -3.5), Vector3.UP, true)   # 한 칸 가서 4m를 오를 수는 없다
	if build.reason != "too_steep":
		errors.append("너무 가파른 벨트가 '%s' (기대 too_steep)" % build.reason)
	build.set_active(false)

	# 건축 구역: 구역 밖은 안 되고, 높은 단 위에서는 그 높이에 맞춰 놓인다.
	World.grant(1, {"iron_ingot": 20})
	build.set_active(true)
	build.select(&"storage")
	build.update_target(Vector3(46, 0, -20), Vector3.UP, true)
	if build.reason != "not_buildable":
		errors.append("구역 밖 설치가 '%s' (기대 not_buildable)" % build.reason)
	_place_at(&"storage", Vector3(60.5, 3.0, -25.5))
	if not World.sim.occupancy.has(Vector3i(59, 3, -27)):
		errors.append("높은 단 위 저장소 설치 실패: %s" % build.reason)
	_place_at(&"floor", Vector3(50, 3.0, -38))
	if not World.sim.plates.has(Vector3i(48, 3, -40)):
		errors.append("높은 단 위 바닥 설치 실패: %s" % build.reason)
	_place_at(&"wall", Vector3(50, 3.0, -39.9))
	_place_at(&"floor", Vector3(50, 7.0, -39))
	if not World.sim.plates.has(Vector3i(48, 7, -40)):
		errors.append("높은 단의 2층 바닥 설치 실패: %s" % build.reason)
	build.set_active(false)

	# 부하 시험 공장: 설비 504개가 서고, 돌아가고, 다시 눌러도 늘지 않는다.
	var built := World.dev_stress()
	if built != 504 or World.dev_stress() != 0:
		errors.append("부하 시험 공장 설비 %d개 (기대 504)" % built)
	var miners_before := 0
	for m in World.sim.crafters:
		miners_before += m.produced_total
	await _wait(3.0)
	var produced := -miners_before
	for m in World.sim.crafters:
		produced += m.produced_total
	if produced < 200:   # 채굴기 72대 × 초당 1개 × 3초
		errors.append("부하 시험 공장이 돌지 않음 (3초간 생산 %d)" % produced)

	await _build_test_pieces(errors)

	# 너무 먼 설비는 쓸 수 없다.
	player.teleport(Vector3(60, 0.05, 60), 0.0)
	await _wait(0.3)
	_last_reject = ""
	World.request("take", [smelter, "iron_ingot", 1])
	if _last_reject != "too_far":
		errors.append("먼 설비 사용이 '%s' (기대 too_far)" % _last_reject)

	# 자동 저장과 같은 경로(스레드에서 쓰기)로 저장해 본다.
	var result: Array = []
	Save.saved.connect(func(ok: bool, _m: String) -> void: result.append(ok), CONNECT_ONE_SHOT)
	if not Save.save_now():
		errors.append("비동기 저장을 시작하지 못함")
	var waited := 0.0
	while result.is_empty() and waited < 10.0:
		await _wait(0.1)
		waited += 0.1
	if result != [true] or Save.store.read_manifest(Save.world_id).is_empty():
		errors.append("비동기 저장 실패 (%s)" % str(result))

	if errors.is_empty():
		print("BUILDTEST OK (구조물 %d)" % World.sim.structures.size())  # 9 + 높은 단의 4 + 부하 시험 공장
	else:
		for e in errors:
			print("BUILDTEST FAIL: %s" % e)
	get_tree().quit(0 if errors.is_empty() else 1)


## 건축 모드에서 그 종류를 골라, 조준점이 pos(윗면)인 것처럼 설치한다.
## 건축 확장 점검: 문·창문·경사 지붕, 색, 영역 선택, 청사진, 일괄 철거.
func _build_test_pieces(errors: PackedStringArray) -> void:
	var find := func(def_id: StringName, cell: Vector3i) -> SimStructure:
		for id: int in World.sim.structures:
			var st: SimStructure = World.sim.structures[id]
			if st.def.id == def_id and st.cell == cell:
				return st
		return null
	World.grant(1, {"iron_ingot": 200})
	player.teleport(Vector3(30, 0.05, -24), 0.0)
	await _wait(0.4)
	build.set_active(true)
	# 고른 색으로 지으면 칠해진 채로 선다.
	build.paint = 3
	_place_at(&"floor", Vector3(25, 0, -31))
	await _wait(0.2)
	var floor_s: SimStructure = find.call(&"floor", Vector3i(24, 0, -32))
	if floor_s == null or floor_s.color != 3:
		errors.append("색을 고르고 지은 바닥: %s" % (str(floor_s.color) if floor_s != null else "없음"))
	build.paint = 0
	# 문틀 벽, 창문 벽, 양옆 벽, 그 위의 경사 지붕 둘(맞배).
	World.request_place(&"wall_door", Vector3i(24, 0, -32), 0)
	World.request_place(&"wall_window", Vector3i(24, 0, -28), 0)
	World.request_place(&"wall", Vector3i(24, 0, -32), 1)
	World.request_place(&"wall", Vector3i(28, 0, -32), 1)
	if World.sim.can_place(&"roof_slope", Vector3i(24, 8, -32), 0) != "no_support":
		errors.append("허공의 경사 지붕이 '%s'" % World.sim.can_place(&"roof_slope", Vector3i(24, 8, -32), 0))
	World.request_place(&"roof_slope", Vector3i(24, 4, -32), 0)
	await _wait(0.3)
	var door: SimStructure = find.call(&"wall_door", Vector3i(24, 0, -32))
	var window: SimStructure = find.call(&"wall_window", Vector3i(24, 0, -28))
	var roof: SimStructure = find.call(&"roof_slope", Vector3i(24, 4, -32))
	if door == null or window == null or roof == null:
		errors.append("문 %s, 창 %s, 지붕 %s (거절 '%s')" % [door != null, window != null, roof != null, _last_reject])
	else:
		# 문틀로는 지나갈 수 있고, 창문은 유리가 막는다.
		var space := get_world_3d().direct_space_state
		var through_door := space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(26, 1, -33), Vector3(26, 1, -31), 1))
		var through_window := space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(26, 2, -29), Vector3(26, 2, -27), 1))
		if not through_door.is_empty() or through_window.is_empty():
			errors.append("문틀 통과 %s, 창문 막힘 %s" % [through_door.is_empty(), not through_window.is_empty()])
		# 칠하기: 건축 조각만.
		build.paint = 5
		build.paint_structure(door.id)
		await _wait(0.2)
		if door.color != 5:
			errors.append("칠한 문틀의 색 %d (기대 5)" % door.color)
		_last_reject = ""
		World.request("paint", [1, 2])   # 처음부터 있던 작업대
		if _last_reject != "bad_request":
			errors.append("설비 칠하기가 '%s' (기대 bad_request)" % _last_reject)
		build.paint = 0

	# 영역 선택 → 청사진 복사 → 옆에 붙여넣기 → 일괄 철거.
	build.mark_corner(Vector3i(24, 0, -32))
	build.mark_corner(Vector3i(28, 0, -28))
	var picked := build.selection_ids().size()
	if picked != 6:
		errors.append("영역 안 구조물 %d개 (기대 6)" % picked)
	if build.copy_selection() != picked:
		errors.append("청사진 복사 %d개" % build.blueprint.size())
	var before_count := World.sim.structures.size()
	var before_ingots := World.my_count(&"iron_ingot")
	var anchor := Vector3i(36, 0, -32)
	if build.paste_reason(anchor) != "":
		errors.append("붙여넣기 자리에서 '%s'" % build.paste_reason(anchor))
	if build.paste_reason(Vector3i(24, 0, -32)) != "occupied":
		errors.append("겹치는 자리의 붙여넣기가 '%s'" % build.paste_reason(Vector3i(24, 0, -32)))
	build.paste_at(anchor)
	await _wait(0.5)
	var pasted_floor: SimStructure = find.call(&"floor", anchor)
	var pasted_door: SimStructure = find.call(&"wall_door", anchor)
	if World.sim.structures.size() != before_count + picked or pasted_floor == null or pasted_door == null \
			or find.call(&"roof_slope", anchor + Vector3i(0, 4, 0)) == null:
		errors.append("붙여넣기 뒤 구조물 %d → %d (기대 +%d, 거절 '%s')" % [before_count, World.sim.structures.size(), picked, _last_reject])
	elif pasted_floor.color != 3 or pasted_door.color != 5:
		errors.append("붙여넣은 조각의 색: 바닥 %d, 문틀 %d (기대 3, 5)" % [pasted_floor.color, pasted_door.color])
	var cost := 0
	for v: int in build.blueprint_cost().values():
		cost += v
	if World.my_count(&"iron_ingot") != before_ingots - cost:
		errors.append("붙여넣기 비용: 주괴 %d → %d (기대 -%d)" % [before_ingots, World.my_count(&"iron_ingot"), cost])
	build.mark_corner(Vector3i(36, 0, -32))
	build.mark_corner(Vector3i(40, 0, -28))
	var removed := build.remove_selection()
	await _wait(0.3)
	if removed != picked or World.sim.structures.size() != before_count or World.my_count(&"iron_ingot") != before_ingots:
		errors.append("일괄 철거 %d개, 구조물 %d (기대 %d), 주괴 %d (기대 %d)" % [removed, World.sim.structures.size(), before_count,
			World.my_count(&"iron_ingot"), before_ingots])
	build.set_active(false)


func _place_at(def_id: StringName, pos: Vector3) -> void:
	build.select(def_id)
	build.update_target(pos, Vector3.UP, true)
	build.confirm()


## 건축물이 있는 화면을 저장한다(렌더링 확인용).
func _build_shot(path: String) -> void:
	player.force_active = true
	Combat.auto_spawn = false
	player.teleport(Vector3(6, 0.05, 4), 0.0)
	await _wait(0.4)
	World.grant(1, {"iron_ingot": 200, "biofuel": 5})
	build.set_active(true)
	for x: float in [1.0, 5.0]:
		_place_at(&"floor", Vector3(x, 0, -6))
	_place_at(&"wall", Vector3(1, 0, -7.9))
	_place_at(&"wall", Vector3(5, 0, -7.9))
	build.rot = 1
	_place_at(&"wall", Vector3(0.1, 0, -6))
	build.rot = 0
	_place_at(&"floor", Vector3(1, 4.0, -7))
	_place_at(&"stairs", Vector3(9.5, 0, -6))
	_place_at(&"plot", Vector3(12.5, 0, -1.5))
	_place_at(&"workbench", Vector3(2.5, 0, -1.5))
	_place_at(&"lamp", Vector3(5.5, 0.2, -5.5))
	_place_at(&"table", Vector3(2.5, 0.2, -6))
	_place_at(&"smelter", Vector3(6, 0, -5))
	var plot: SimStructure = World.sim.structures.get(World.sim.occupancy.get(Vector3i(12, 0, -2), 0))
	if plot != null:
		World.request("plant", [plot.id, "glowleaf_seed"])
		plot.growth = 900
	_place_at(&"storage", Vector3(56.5, 3.0, -20.5))
	_place_at(&"floor", Vector3(62, 3.0, -30))
	build.select(&"assembler")
	if path.contains("terrace"):
		player.teleport(Vector3(36, 0.05, -14), -1.9)
	player.pitch = deg_to_rad(-12.0)
	await _wait(1.2)
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	get_tree().quit()


# ---------------------------------------------------------------------------
# 버티컬 슬라이스 흐름 점검 (혼자, 화면 없이): `godot --headless -- --single --slicetest`
# 정원 → 골짜기 → 수호체 → 비콘 → 복원까지 핵심 고리를 한 번 돈다(기다림은 지급으로 건너뛴다).
# ---------------------------------------------------------------------------

func _slice_test() -> void:
	var errors: PackedStringArray = []
	World.settings["difficulty"] = "easy"   # 기준 수치로 점검한다
	var zone := map.zone_index
	player.force_active = true
	Save.autosave_enabled = false
	var hazards: Array = []
	Combat.hazard_spawned.connect(func(pos: Vector3, _r: float, _d: float) -> void: hazards.append(pos))
	await _wait(0.6)
	if not current_goal().contains("밭"):
		errors.append("첫 목표가 밭이 아님: %s" % current_goal())

	# 정원: 광맥을 손으로 캔다. 연달아는 못 캔다.
	player.teleport(Vector3(-23, 0.4, -21), 0.0)
	await _wait(0.4)
	World.request("gather", [Vector3i(-23, 0, -24)])
	World.request("gather", [Vector3i(-23, 0, -24)])
	if World.my_count(&"iron_ore") != 1 or _last_reject != "not_ready":
		errors.append("손 채굴: 광석 %d, 거절 사유 '%s'" % [World.my_count(&"iron_ore"), _last_reject])

	# 처음부터 놓여 있는 작업대에서 정화 캡슐을 만든다.
	player.teleport(Vector3(2, 0.05, -4), 0.0)
	await _wait(0.4)
	var bench: int = World.sim.occupancy.get(Vector3i(3, 0, -6), 0)
	World.grant(1, {"taint_crystal": 1, "glowleaf": 2})
	if not open_panel(bench):
		errors.append("정원의 작업대가 없음")
	else:
		panel.act("craft", ["make_capsule", 1])
		_close_panel()
	if World.my_count(&"purifier_capsule") != 1:
		errors.append("캡슐 제작 실패")

	# 골짜기: 들어서면 적이 나온다. 길찾기 경로가 있다.
	player.teleport(Vector3(0, 0.05, -200), 0.0)
	await _wait(1.5)
	if Combat.enemies.is_empty():
		errors.append("골짜기에 들어섰는데 적이 나오지 않음")
	if Combat.find_path(Vector3(-22, 0, -210), Vector3(-22, 0, -220)).size() < 2:
		errors.append("골짜기 길찾기 경로가 없음")
	if Combat.spawn_cap() != 3:
		errors.append("복원 전 출현 한도 %d (기대 3)" % Combat.spawn_cap())
	# 결정 덩어리 캐기.
	player.teleport(Vector3(-12, 0.05, -233.5), 0.0)
	await _wait(0.3)
	World.request("gather", [Vector3i(-12, 0, -236)])
	if World.my_count(&"taint_crystal") != 1:
		errors.append("결정 채집 실패 (%d개, 거절 '%s')" % [World.my_count(&"taint_crystal"), _last_reject])

	# 수호체: 터에 들어서면 나타나고, 돌진과 포격으로 공격한다.
	Combat.activation_range = 0.0          # 졸개가 끼어들지 않게 일반 출현을 멈춘다
	for id: int in Combat.enemies.keys():
		Combat._damage_enemy(Combat.enemies[id], 99999.0, 1)
	await _wait(5.5)                        # 체력 회복
	player.teleport(Vector3(0, 0.05, -292), 0.0)
	await _wait(1.0)
	var boss := Combat.boss()
	if boss == null:
		errors.append("수호체가 나타나지 않음")
	else:
		if not is_equal_approx(boss.max_hp, 1500.0):
			errors.append("수호체 체력 %.0f (기대 1500)" % boss.max_hp)
		var waited := 0.0
		while waited < 14.0 and (hazards.is_empty() or Combat.my_vitals().hp >= CombatRules.MAX_HP):
			await _wait(0.25)
			waited += 0.25
		if hazards.is_empty():
			errors.append("수호체가 14초 동안 포격하지 않음")
		if Combat.my_vitals().hp >= CombatRules.MAX_HP:
			errors.append("수호체가 14초 동안 피해를 주지 못함")
		# 약점이 드러나면 두 배로 아프다.
		boss = Combat.boss()
		if boss != null:
			var before := boss.hp
			boss.stunned = true
			Combat._damage_enemy(boss, 100.0, 1)
			if not is_equal_approx(before - boss.hp, 200.0):
				errors.append("약점 노출 시 피해 %.0f (기대 200)" % (before - boss.hp))
			boss.stunned = false
			# 체력 66%, 33%에서 졸개 셋씩.
			Combat._damage_enemy(boss, boss.hp - boss.max_hp * 0.6, 1)
			var after_first := Combat.enemies.size() - 1
			Combat._damage_enemy(boss, boss.hp - boss.max_hp * 0.3, 1)
			var after_second := Combat.enemies.size() - 1
			if after_first != 3 or after_second != 6:
				errors.append("소환: 66%%에서 %d마리, 33%%에서 누적 %d마리 (기대 3, 6)" % [after_first, after_second])
			Combat._damage_enemy(boss, 99999.0, 1)
	for id: int in Combat.enemies.keys():
		Combat._damage_enemy(Combat.enemies[id], 99999.0, 1)
	await _wait(1.5)
	if not World.sim.boss_defeated(zone) or World.my_count(&"energy_core") != 1:
		errors.append("수호체 처치 뒤 코어 %d개, 처치 기록 %s" % [World.my_count(&"energy_core"), World.sim.boss_defeated(zone)])
	if Combat.boss() != null:
		errors.append("쓰러뜨린 수호체가 다시 나타남")
	if not current_goal().contains("비콘"):
		errors.append("수호체 처치 뒤 목표: %s" % current_goal())

	# 비콘: 정해진 자리에만 선다.
	World.grant(1, {"iron_ingot": 30, "precision_part": 4, "purifier_capsule": 9})
	var site := Registry.db.zones[zone].beacon_site
	player.teleport(Vector3(site) + Vector3(1.5, 0.05, 7), 0.0)
	await _wait(0.4)
	build.set_active(true)
	build.select(&"beacon")
	build.update_target(Vector3(20, 0, -240), Vector3.UP, true)
	if build.reason != "not_buildable" and build.reason != "needs_site":
		errors.append("엉뚱한 자리의 비콘이 '%s'" % build.reason)
	build.update_target(Vector3(site) + Vector3(2.5, 0, 0.5), Vector3.UP, true)
	if build.reason != "":
		errors.append("비콘 자리에서 '%s'" % build.reason)
	build.confirm()
	build.set_active(false)
	var beacon := World.sim.beacon_of(zone)
	if beacon == null or World.my_count(&"energy_core") != 0:
		errors.append("비콘 설치 실패 (코어 %d)" % World.my_count(&"energy_core"))
	else:
		# 캡슐 10개로 복원한다.
		var inside := Vector3i(-40, 0, -300)
		if World.sim.can_place(&"storage", inside, 0) != "not_buildable":
			errors.append("복원 전인데 골짜기에 지을 수 있음")
		open_panel(beacon.id)
		panel.act("insert", [beacon.id, "purifier_capsule", 4])
		if World.sim.zone_progress(zone) != 40 or Combat.spawn_cap() != 3:
			errors.append("캡슐 4개 뒤 진행도 %d, 출현 한도 %d" % [World.sim.zone_progress(zone), Combat.spawn_cap()])
		panel.act("insert", [beacon.id, "purifier_capsule", 9999])
		_close_panel()
		if not World.sim.zone_restored(zone) or World.my_count(&"purifier_capsule") != 0:
			errors.append("캡슐 10개 뒤 진행도 %d, 남은 캡슐 %d" % [World.sim.zone_progress(zone), World.my_count(&"purifier_capsule")])
		if World.sim.can_place(&"storage", inside, 0) != "":
			errors.append("복원 뒤 골짜기 건축이 '%s'" % World.sim.can_place(&"storage", inside, 0))
		if Combat.spawn_cap() != 0:
			errors.append("복원 뒤에도 적이 나옴")
		await _wait(9.5)
		var bloomed := 0
		var flora := map.areas[0].flora
		for f: Array in flora:
			if (f[0] as Node3D).visible:
				bloomed += 1
		if bloomed != flora.size():
			errors.append("복원 뒤 식생 %d / %d" % [bloomed, flora.size()])
		if not current_goal().contains("채석"):
			errors.append("복원 뒤 목표: %s" % current_goal())
		if World.my_count(&"sunroot_seed") != 3:
			errors.append("복원 보상 햇뿌리 씨앗 %d개 (기대 3)" % World.my_count(&"sunroot_seed"))

	# 무기 개조: 확장 탄창이 있으면 소총 탄창이 40발.
	World.grant(1, {"ext_mag": 1})
	player.equip_by_id(&"rifle")
	if player.gun.capacity() != 40:
		errors.append("확장 탄창 뒤 소총 탄창 %d" % player.gun.capacity())

	# 이 상태를 저장하고 다시 읽을 수 있다.
	if not Save.save_now(true):
		errors.append("저장 실패")
	else:
		var loaded := Save.load_world(Save.world_id)
		if loaded.is_empty() or not (loaded["sim"] as SimWorld).zone_restored(zone) \
				or (loaded["sim"] as SimWorld).state_hash() != World.sim.state_hash():
			errors.append("저장한 복원 상태를 다시 읽지 못함")

	if errors.is_empty():
		print("SLICETEST OK")
	else:
		for e in errors:
			print("SLICETEST FAIL: %s" % e)
	get_tree().quit(0 if errors.is_empty() else 1)


# ---------------------------------------------------------------------------
# 두 번째 구역 점검 (혼자, 화면 없이): `godot --headless -- --single --zonetest`
# 잠긴 입구 → 골짜기 복원 → 채석장의 적(포탑, 롤러) → 채석 거신 → 비콘 → 복원과 보상.
# ---------------------------------------------------------------------------

## 점검용: 그 구역의 비콘을 세우고 캡슐을 넣어 복원을 끝낸다.
func _test_restore(zone: int, errors: PackedStringArray) -> void:
	var zd := Registry.db.zones[zone]
	World.grant(1, {"iron_ingot": 30, "precision_part": 4, "purifier_capsule": ceili(100.0 / zd.capsule_points)})
	player.teleport(Vector3(zd.beacon_site) + Vector3(1.5, 0.05, 7), 0.0)
	await _wait(0.4)
	build.set_active(true)
	build.select(&"beacon")
	build.update_target(Vector3(zd.beacon_site) + Vector3(2.5, 0, 0.5), Vector3.UP, true)
	if build.reason != "":
		errors.append("%s 비콘 자리에서 '%s'" % [zd.display_name, build.reason])
	build.confirm()
	build.set_active(false)
	var beacon := World.sim.beacon_of(zone)
	if beacon == null:
		errors.append("%s 비콘 설치 실패" % zd.display_name)
		return
	open_panel(beacon.id)
	panel.act("insert", [beacon.id, "purifier_capsule", 9999])
	_close_panel()
	if not World.sim.zone_restored(zone):
		errors.append("%s 복원이 %d%%에서 멈춤" % [zd.display_name, World.sim.zone_progress(zone)])


func _zone_test() -> void:
	var errors: PackedStringArray = []
	World.settings["difficulty"] = "easy"
	player.force_active = true
	Save.autosave_enabled = false
	var hazards: Array = []
	var bolts: Array = []
	Combat.hazard_spawned.connect(func(pos: Vector3, _r: float, _d: float) -> void: hazards.append(pos))
	Combat.projectile_spawned.connect(func(_id: int, kind: StringName, _p: Vector3, _v: Vector3) -> void:
		if kind == &"bolt":
			bolts.append(1))
	await _wait(0.6)
	if map.areas.size() < 2:
		print("ZONETEST FAIL: 맵에 구역이 %d개" % map.areas.size())
		get_tree().quit(1)
		return
	var z1 := map.areas[0].index
	var area := map.areas[1]
	var z2 := area.index
	var site2 := Registry.db.zones[z2].beacon_site

	# 동물: 처음에는 정원에 둘뿐이고 오염 구역에는 없다.
	if wildlife.count_in(0) != 2 or wildlife.count_in(1) != 0 or wildlife.count_in(2) != 0:
		errors.append("처음 동물 수: 정원 %d, 골짜기 %d, 채석장 %d (기대 2, 0, 0)" % [wildlife.count_in(0), wildlife.count_in(1), wildlife.count_in(2)])

	# 골짜기를 복원하기 전: 입구가 막혀 있고, 비콘을 세울 수 없고, 적도 나오지 않는다.
	if area.gate == null:
		errors.append("채석장 입구가 처음부터 열려 있음")
	if World.sim.can_place(&"beacon", site2, 0) != "locked":
		errors.append("잠긴 구역의 비콘이 '%s'" % World.sim.can_place(&"beacon", site2, 0))
	player.teleport(Vector3(128, 0.05, -45), 0.0)
	await _wait(1.2)
	if not Combat.enemies.is_empty():
		errors.append("잠긴 채석장에 적 %d마리" % Combat.enemies.size())

	# 골짜기 복원(수호체 처치는 건너뛴다) → 입구가 열리고 보상을 받는다.
	var me: Array[int] = [1]
	World.report_boss_defeated(z1, me)
	await _test_restore(z1, errors)
	await _wait(0.3)
	if area.gate != null:
		errors.append("골짜기를 복원했는데 채석장 입구가 닫혀 있음")
	if World.my_count(&"sunroot_seed") != 3 or World.my_count(&"moonberry_seed") != 2:
		errors.append("골짜기 보상: 햇뿌리 씨앗 %d, 달열매 씨앗 %d (기대 3, 2)" % [World.my_count(&"sunroot_seed"), World.my_count(&"moonberry_seed")])
	await _wait(2.2)
	if wildlife.count_in(1) != Wildlife.ZONE_MAX:
		errors.append("복원된 골짜기의 동물 %d마리 (기대 %d)" % [wildlife.count_in(1), Wildlife.ZONE_MAX])
	if not current_goal().contains("채석"):
		errors.append("골짜기 복원 뒤 목표: %s" % current_goal())
	if World.sim.can_place(&"beacon", site2, 0) == "locked":
		errors.append("골짜기를 복원했는데 채석장 비콘이 잠겨 있음")

	# 채석장: 포탑과 롤러가 나온다. 포탑은 제자리에서 쏜다.
	player.teleport(Vector3(128, 0.05, -45), 0.0)
	var waited := 0.0
	while waited < 10.0 and (bolts.is_empty() or Combat.my_vitals().hp >= CombatRules.MAX_HP):
		await _wait(0.25)
		waited += 0.25
	var kinds := {}
	for id: int in Combat.enemies:
		var e := Combat.enemies[id]
		kinds[e.def.id] = int(kinds.get(e.def.id, 0)) + 1
		if e.def.kind == &"turret":
			var near := false
			for sp in area.spawn_points:
				if e.global_position.distance_to(sp) < 0.6:
					near = true
			if not near:
				errors.append("포탑이 제자리를 벗어남: %s" % e.global_position)
	if not kinds.has(&"sentry") or not kinds.has(&"roller"):
		errors.append("채석장의 적 구성: %s" % kinds)
	if int(kinds.get(&"sentry", 0)) > 3:
		errors.append("포탑이 한 자리에 여럿: %s" % kinds)
	if bolts.is_empty():
		errors.append("포탑이 10초 동안 쏘지 않음")
	if Combat.my_vitals().hp >= CombatRules.MAX_HP:
		errors.append("채석장의 적이 10초 동안 피해를 주지 못함")
	if Combat.spawn_cap(1) != 3:
		errors.append("채석장 출현 한도 %d (기대 3)" % Combat.spawn_cap(1))
	if Combat.find_path(Vector3(126, 0, -45), Vector3(190, 0, -42)).size() < 2:
		errors.append("채석장 길찾기 경로가 없음")

	# 채석 거신: 터에 들어서면 나타난다. 고리 폭발, 롤러 소환.
	Combat.activation_range = 0.0
	for id: int in Combat.enemies.keys():
		Combat._damage_enemy(Combat.enemies[id], 99999.0, 1)
	await _wait(5.5)
	player.teleport(Vector3(190, 0.05, -42), 0.0)
	await _wait(1.0)
	var boss := Combat.boss(1)
	if boss == null:
		errors.append("채석 거신이 나타나지 않음")
	else:
		if boss.def.id != &"excavator" or not is_equal_approx(boss.max_hp, 2600.0):
			errors.append("거신 %s, 체력 %.0f (기대 excavator 2600)" % [boss.def.id, boss.max_hp])
		if Combat.boss(0) != null:
			errors.append("골짜기의 수호체가 함께 나타남")
		var before := hazards.size()
		Combat.boss_ring(boss)
		if hazards.size() - before != 24:
			errors.append("고리 폭발 표시 %d개 (기대 24)" % (hazards.size() - before))
		Combat._damage_enemy(boss, boss.hp - boss.max_hp * 0.6, 1)
		var rollers := 0
		for id: int in Combat.enemies:
			if Combat.enemies[id].def.id == &"roller":
				rollers += 1
		if rollers != 2:
			errors.append("거신의 소환: 롤러 %d마리 (기대 2)" % rollers)
		var cores := World.my_count(&"energy_core")
		Combat._damage_enemy(boss, 99999.0, 1)
		await _wait(0.3)
		if not World.sim.boss_defeated(z2) or World.my_count(&"energy_core") != cores + 1:
			errors.append("거신 처치 뒤 코어 %d → %d, 기록 %s" % [cores, World.my_count(&"energy_core"), World.sim.boss_defeated(z2)])
	for id: int in Combat.enemies.keys():
		Combat._damage_enemy(Combat.enemies[id], 99999.0, 1)
	await _wait(3.0)   # 남은 폭발이 지나가길 기다린다
	if not current_goal().contains("비콘"):
		errors.append("거신 처치 뒤 목표: %s" % current_goal())

	# 채석장 복원: 보상, 건축 구역, 출현 중단.
	var relics := World.my_count(&"relic_blueprint")
	var inside := Vector3i(140, 0, -70)
	if World.sim.can_place(&"storage", inside, 0) != "not_buildable":
		errors.append("복원 전인데 채석장에 지을 수 있음")
	await _test_restore(z2, errors)
	await _wait(0.3)
	if World.my_count(&"relic_blueprint") != relics + 2 or World.my_count(&"sunroot_seed") != 5:
		errors.append("채석장 보상: 유물 설계도 %d → %d, 햇뿌리 씨앗 %d (기대 +2, 5)" % [relics, World.my_count(&"relic_blueprint"), World.my_count(&"sunroot_seed")])
	if World.sim.can_place(&"storage", inside, 0) != "":
		errors.append("복원 뒤 채석장 건축이 '%s'" % World.sim.can_place(&"storage", inside, 0))
	if Combat.spawn_cap(1) != 0 or Combat.spawn_cap(0) != 0:
		errors.append("복원 뒤 출현 한도 %d, %d" % [Combat.spawn_cap(0), Combat.spawn_cap(1)])
	if not current_goal().contains("완료"):
		errors.append("모두 복원한 뒤 목표: %s" % current_goal())

	# 햇뿌리: 심을 수 있고, 연료 두 개가 된다.
	World.grant(1, {"sunroot": 1})
	player.teleport(Vector3(2, 0.05, -4), 0.0)
	await _wait(0.4)
	var bench: int = World.sim.occupancy.get(Vector3i(3, 0, -6), 0)
	var fuel := World.my_count(&"biofuel")
	if open_panel(bench):
		panel.act("craft", ["make_biofuel_sunroot", 1])
		_close_panel()
	if World.my_count(&"biofuel") != fuel + 2:
		errors.append("햇뿌리 연료 %d → %d (기대 +2)" % [fuel, World.my_count(&"biofuel")])

	# 달열매 연고: 만들어서 쓰면 체력이 40 찬다. 없으면 아무 일도 없다.
	World.grant(1, {"moonberry": 2, "glowleaf": 5, "iron_ingot": 4})
	if open_panel(bench):
		panel.act("craft", ["make_salve", 1])
		_close_panel()
	Combat.damage_player(1, 50.0)
	var hurt := Combat.my_vitals().hp
	Combat.request_heal()
	if World.my_count(&"berry_salve") != 0 or not is_equal_approx(Combat.my_vitals().hp, hurt + CombatRules.SALVE_HEAL):
		errors.append("연고 사용: 체력 %.0f → %.0f, 남은 연고 %d" % [hurt, Combat.my_vitals().hp, World.my_count(&"berry_salve")])
	var after_heal := Combat.my_vitals().hp
	Combat.request_heal()
	if not is_equal_approx(Combat.my_vitals().hp, after_heal):
		errors.append("연고 없이 체력이 참")

	# 자연 장식을 놓으면 정원에 동물이 늘어난다. 채석장에도 동물이 돌아왔다.
	World.request("free", ["flower_bed", Vector3i(6000, 0, -2000), 0])
	World.request("free", ["flower_bed", Vector3i(9000, 0, -2000), 90])
	await _wait(2.4)
	if World.sim.decors.size() != 2 or wildlife.count_in(0) != 3:
		errors.append("꽃밭 %d개 뒤 정원의 동물 %d마리 (기대 2, 3)" % [World.sim.decors.size(), wildlife.count_in(0)])
	if wildlife.count_in(2) != Wildlife.ZONE_MAX:
		errors.append("복원된 채석장의 동물 %d마리 (기대 %d)" % [wildlife.count_in(2), Wildlife.ZONE_MAX])
	if StructureView.shapes_for(Registry.db.structures[&"bed"], Vector3i.ZERO, 0, [], Vector3i.ZERO, 0).size() != 4:
		errors.append("침대 모양 조각 수")

	if not Save.save_now(true):
		errors.append("저장 실패")
	else:
		var loaded := Save.load_world(Save.world_id)
		if loaded.is_empty() or not (loaded["sim"] as SimWorld).zone_restored(z2) \
				or (loaded["sim"] as SimWorld).state_hash() != World.sim.state_hash():
			errors.append("저장한 복원 상태를 다시 읽지 못함")

	if errors.is_empty():
		print("ZONETEST OK")
	else:
		for e in errors:
			print("ZONETEST FAIL: %s" % e)
	get_tree().quit(0 if errors.is_empty() else 1)


## 골짜기 화면을 저장한다(렌더링 확인용). 파일 이름에 restored가 있으면 복원된 모습.
func _valley_shot(path: String) -> void:
	player.force_active = true
	Combat.auto_spawn = false
	player.teleport(Vector3(0, 6.0, -196), 0.0)
	player.gravity = 0.0
	player.pitch = deg_to_rad(-14.0)
	await _wait(0.5)
	if path.contains("restored"):
		World.sim.restore[map.zone_index] = 100
		World._check_zones()
		await _wait(9.5)
	else:
		Combat.spawn_enemy(&"warden", Vector3(0, 0.2, -230))
		Combat.spawn_enemy(&"crawler", Vector3(-8, 0.2, -212))
		Combat.spawn_enemy(&"spitter", Vector3(10, 0.2, -216))
		await _wait(1.0)
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	get_tree().quit()


# ---------------------------------------------------------------------------
# 8인 부하 점검 (tools/load_test.sh): 호스트 1 + 자동 조작 클라이언트 7.
# 호스트는 설비 504개짜리 공장과 적을 띄우고, 클라이언트는 걷고 쏘고 짓는다.
# ---------------------------------------------------------------------------

const LOADTEST_END_TICK := 400

func _load_test(role: String) -> void:
	player.force_active = true
	Combat.auto_spawn = false
	Save.autosave_enabled = false
	World.settings["difficulty"] = "easy"
	var index := int(Net.local_name.trim_prefix("bot")) if role == "bot" else 0
	var frames := 0
	var worst_frame := 0.0
	var frame_sum := 0.0
	var last := Time.get_ticks_usec()
	var started := Time.get_ticks_msec()
	var acted := 0
	if role == "host":
		await _wait(0.5)
		World.dev_stress()
		World.sim.profile.fill(0)
		Net.pop_sent_bytes()
	while World.running and World.sim.tick_count < LOADTEST_END_TICK:
		await get_tree().physics_frame
		var now := Time.get_ticks_usec()
		var dt := (now - last) / 1000.0
		last = now
		frames += 1
		frame_sum += dt
		worst_frame = maxf(worst_frame, dt)
		var tick := World.sim.tick_count
		if role == "host":
			if tick >= 100 and acted == 0:
				acted = 1
				# 클라이언트들이 모여 있는 시작 지점 근처에 적을 푼다.
				for i in 10:
					Combat.spawn_enemy(&"crawler" if i % 2 == 0 else &"spitter", Vector3(-12.0 + i * 2.5, 0.2, 14.0))
			continue
		# 자동 조작: 원을 그리며 걷고, 쏘고, 가끔 짓고 부순다.
		Input.action_press(&"move_forward")
		player.yaw += 0.02 * (1.0 if index % 2 == 0 else -1.0)
		if frames % 20 == index:
			Combat.begin_shot(&"rifle", player.global_position + Vector3(0, 1.5, 0), player.global_position + Vector3(0, 1.5, -30))
			if not Combat.enemies.is_empty():
				Combat.queue_hit(Combat.enemies.keys()[index % Combat.enemies.size()], false)
		var cell := Vector3i(-40 + index * 4, 0, 6)
		if tick >= 60 + index * 3 and acted == 0:
			acted = 1
			World.request_place(&"storage", cell, 0)
		elif tick >= 200 + index * 3 and acted == 1:
			acted = 2
			World.request_remove(World.sim.occupancy.get(cell, 0))
			World.request_place_free(&"lamp", player.global_position, index * 30)
	if not World.running:
		print("LOADTEST %s%d lost connection" % [role, index])
		get_tree().quit(1)
		return
	var seconds := (Time.get_ticks_msec() - started) / 1000.0
	var line := "LOADTEST %s%d hash=%s players=%d resyncs=%d frame_avg_ms=%.1f frame_max_ms=%.1f" % [
		role, index, World.sim.state_hash(), Net.players.size(), World.resync_count, frame_sum / maxi(frames, 1), worst_frame]
	if role == "host":
		var prof := 0
		for v in World.sim.profile:
			prof += v
		var clients := maxi(Net.players.size() - 1, 1)
		line += " tick_ms=%.2f kb_per_client_s=%.1f enemies_killed=%d left_pos_saved=%s" % [
			prof / 1000.0 / maxi(World.sim.tick_count, 1), Net.pop_sent_bytes() / 1024.0 / seconds / clients,
			Combat.kills, World.saved_positions.has("bot7")]
	print(line)
	if role == "host":
		await _wait(2.0)
	get_tree().quit(0)
