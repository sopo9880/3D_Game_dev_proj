class_name Wildlife
extends Node3D
## 동물: 가꾼 정원과 복원된 구역에 나타나 돌아다닌다. 규칙과 무관한 연출이라 동기화하지 않고
## 클라이언트마다 따로 굴린다(사람마다 보는 동물의 위치는 다를 수 있다).
##   - 정원: 자연 장식(화분, 꽃밭, 정원수, 연못)을 놓을수록 늘어난다.
##   - 오염 구역: 복원 75%에서 조금, 100%에서 다 나타난다.

const GARDEN_BASE := 2
const GARDEN_MAX := 10
const ZONE_MAX := 8
const FLEE_RANGE := 5.0
const REFRESH_SECONDS := 2.0


class Animal:
	var node: Node3D
	var home: int = 0
	var bird: bool = false
	var target: Vector3
	var wait: float = 0.0
	var scared: float = 0.0
	var hop: float = 0.0


var map: SliceMap
var player: Node3D
var _homes: Array[Rect2] = []          ## 0 = 정원, 그 뒤는 맵의 구역 순서
var _animals: Array[Animal] = []
var _refresh: float = 0.0
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_rng.randomize()
	var zones: Array = World.map_data().get("build_zones", [])
	var g: Array = zones[0] if not zones.is_empty() else [-40, -60, 80, 70, 0]
	_homes.append(Rect2(g[0], g[1], g[2], g[3]).grow(-3.0))
	for a in map.areas:
		_homes.append(a.bounds.grow(-6.0))
	World.reset.connect(func() -> void: _refresh = 0.0)


## 그 터에 지금 있어야 할 동물 수.
func wanted(home: int) -> int:
	if World.sim == null:
		return 0
	if home == 0:
		var nature := 0
		for d in World.sim.decors:
			if d.def.params.get("nature", false):
				nature += 1
		return mini(GARDEN_BASE + nature / 2, GARDEN_MAX)
	var area := map.areas[home - 1]
	if area.index < 0:
		return 0
	var progress := World.sim.zone_progress(area.index)
	return ZONE_MAX if progress >= 100 else (3 if progress >= 75 else 0)


func count_in(home: int) -> int:
	var n := 0
	for a in _animals:
		if a.home == home:
			n += 1
	return n


func _process(delta: float) -> void:
	_refresh -= delta
	if _refresh <= 0.0:
		_refresh = REFRESH_SECONDS
		for home in _homes.size():
			_match_count(home)
	var threat := player.global_position if player != null else Vector3(0, -1000, 0)
	for a in _animals:
		_step(a, threat, delta)


func _match_count(home: int) -> void:
	var want := wanted(home)
	var have := count_in(home)
	while have < want:
		_spawn(home)
		have += 1
	while have > want:
		for i in range(_animals.size() - 1, -1, -1):
			if _animals[i].home == home:
				_animals[i].node.queue_free()
				_animals.remove_at(i)
				break
		have -= 1


func _spawn(home: int) -> void:
	var a := Animal.new()
	a.home = home
	a.bird = _animals.size() % 3 == 2
	a.node = _make_bird() if a.bird else _make_hopper()
	add_child(a.node)
	a.node.position = _point(home, a.bird)
	a.target = a.node.position
	a.wait = _rng.randf_range(0.5, 3.0)
	a.node.scale = Vector3.ONE * 0.01
	a.node.create_tween().tween_property(a.node, "scale", Vector3.ONE, 0.6)
	_animals.append(a)


func _point(home: int, bird: bool) -> Vector3:
	var r := _homes[home]
	return Vector3(_rng.randf_range(r.position.x, r.end.x), _rng.randf_range(2.5, 5.0) if bird else 0.05,
			_rng.randf_range(r.position.y, r.end.y))


func _step(a: Animal, threat: Vector3, delta: float) -> void:
	var pos := a.node.position
	var away := pos - threat
	away.y = 0.0
	# 가까이 오면 달아난다(새는 날아오른다).
	if away.length() < FLEE_RANGE and a.scared <= 0.0:
		a.scared = 1.5
		var dir := away.normalized() if away.length() > 0.01 else Vector3.FORWARD
		a.target = pos + dir * _rng.randf_range(8.0, 12.0)
		a.target.y = _rng.randf_range(4.0, 6.0) if a.bird else 0.05
		a.target = _clamp_home(a.target, a.home)
		a.wait = 0.0
	a.scared = maxf(a.scared - delta, 0.0)
	if a.wait > 0.0:
		a.wait -= delta
		if a.wait <= 0.0:
			# 가까운 곳으로 조금씩 옮겨 다닌다.
			var next := pos + Vector3(_rng.randf_range(-6, 6), 0, _rng.randf_range(-6, 6))
			next.y = _rng.randf_range(2.5, 5.0) if a.bird else 0.05
			next = _clamp_home(next, a.home)
			# 벽이나 바위 너머로는 가지 않는다.
			var q := PhysicsRayQueryParameters3D.create(pos + Vector3(0, 0.4, 0), next + Vector3(0, 0.4, 0), 1)
			if get_world_3d().direct_space_state.intersect_ray(q).is_empty():
				a.target = next
			else:
				a.wait = 0.5
		return
	var to := a.target - pos
	var dist := to.length()
	if dist < 0.15:
		a.wait = _rng.randf_range(1.5, 5.0)
		a.node.position.y = a.target.y
		return
	var speed := (6.0 if a.bird else 4.5) if a.scared > 0.0 else (2.5 if a.bird else 1.4)
	var step := to / dist * minf(speed * delta, dist)
	a.node.position += step
	a.node.rotation.y = lerp_angle(a.node.rotation.y, atan2(-to.x, -to.z), minf(8.0 * delta, 1.0))
	if not a.bird:
		# 깡충깡충.
		a.hop += delta * (14.0 if a.scared > 0.0 else 9.0)
		a.node.position.y = 0.05 + absf(sin(a.hop)) * 0.22


func _clamp_home(p: Vector3, home: int) -> Vector3:
	var r := _homes[home]
	return Vector3(clampf(p.x, r.position.x, r.end.x), p.y, clampf(p.z, r.position.y, r.end.y))


func _make_hopper() -> Node3D:
	var root := Node3D.new()
	var fur := Color.from_hsv(_rng.randf_range(0.06, 0.12), _rng.randf_range(0.15, 0.4), _rng.randf_range(0.75, 0.95))
	_part(root, Vector3(0, 0.2, 0), Vector3(0.28, 0.28, 0.42), fur)
	_part(root, Vector3(0, 0.36, -0.22), Vector3(0.2, 0.2, 0.2), fur)
	_part(root, Vector3(-0.06, 0.54, -0.2), Vector3(0.05, 0.2, 0.05), fur.lightened(0.2))
	_part(root, Vector3(0.06, 0.54, -0.2), Vector3(0.05, 0.2, 0.05), fur.lightened(0.2))
	_part(root, Vector3(0, 0.22, 0.24), Vector3(0.1, 0.1, 0.1), Color.WHITE)
	return root


func _make_bird() -> Node3D:
	var root := Node3D.new()
	var feather := Color.from_hsv(_rng.randf(), 0.5, 0.95)
	_part(root, Vector3.ZERO, Vector3(0.14, 0.14, 0.26), feather)
	_part(root, Vector3(0, 0.02, 0), Vector3(0.6, 0.03, 0.16), feather.darkened(0.2))
	_part(root, Vector3(0, 0.03, -0.17), Vector3(0.05, 0.05, 0.08), Color(1.0, 0.8, 0.2))
	return root


func _part(root: Node3D, pos: Vector3, size: Vector3, color: Color) -> void:
	var mesh := BoxMesh.new()
	mesh.size = size
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.9
	mi.material_override = mat
	mi.position = pos
	root.add_child(mi)
