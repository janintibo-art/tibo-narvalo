extends Node3D

const TIBO_SCENE := preload("res://scenes/Tibo.tscn")

const MODE_COMBAT := "combat"
const MODE_BERNI := "berni"

const DIFF_EASY := "facile"
const DIFF_NORMAL := "normal"
const DIFF_HARD := "difficile"

var xr_interface: OpenXRInterface

var game_state := "boot"
var selected_mode := MODE_COMBAT
var selected_difficulty := DIFF_EASY

var player_max_health := 100
var player_health := 100

var wave := 0
var wave_total := 0
var wave_spawned := 0
var wave_defeated := 0
var active_tibos := 0
var max_active_tibos := 1
var wave_transition_pending := false

var hand_damage := 55
var shovel_damage := 100
var game_over := false
var menu_input_locked := false

const GUARD_HOLD := 0.12
const GUARD_REDUCTION := 0.65
const DUCK_DROP := 0.25

const PUNCH_MIN_SPEED := 1.0
const WHOOSH_SPEED := 2.6
const COMBO_WINDOW := 1.6
const HOME_HOLD := 1.0
const GRAB_RADIUS := 0.25
const DRINK_RADIUS := 0.22
const DRINK_TIME := 0.35

var guard_hold := 0.0
var standing_y := 0.0

var hand_prev := {"left": Vector3.ZERO, "right": Vector3.ZERO}
var hand_speed := {"left": 0.0, "right": 0.0}
var hand_velocity := {"left": Vector3.ZERO, "right": Vector3.ZERO}
var whoosh_cooldown := {"left": 0.0, "right": 0.0}
var combo_count := 0
var combo_time := 0.0
var best_combo := 0
var run_time := 0.0
var damage_this_wave := false
var held_beer: BeerPickup
var held_hand := ""
var drink_timer := 0.0
var grip_was := {"left": false, "right": false}
var home_hold := 0.0
var menu_button_was := false
var end_stats := {}

var menu_root: Node3D
var menu_status: Label3D
var shovel_root: Node3D
var shovel_hit_area: Area3D
var prop_root: Node3D
var beer_scenes: Array[PackedScene] = []

@onready var xr_camera: XRCamera3D = $XROrigin3D/XRCamera3D
@onready var left_hand: XRController3D = $XROrigin3D/LeftHand
@onready var right_hand: XRController3D = $XROrigin3D/RightHand
@onready var left_hit_area: Area3D = $XROrigin3D/LeftHand/HitArea
@onready var right_hit_area: Area3D = $XROrigin3D/RightHand/HitArea
@onready var enemy_root: Node3D = $EnemyRoot
@onready var health_hud: Label3D = $XROrigin3D/XRCamera3D/HealthHUD


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	randomize()

	left_hit_area.collision_mask = 3
	right_hit_area.collision_mask = 3

	left_hit_area.body_entered.connect(_on_hand_body_entered.bind("left"))
	right_hit_area.body_entered.connect(_on_hand_body_entered.bind("right"))

	left_hit_area.area_entered.connect(_on_menu_area_entered)
	right_hit_area.area_entered.connect(_on_menu_area_entered)

	_create_runtime_objects()
	_load_beers()

	player_health = player_max_health
	health_hud.visible = false

	xr_interface = XRServer.find_interface("OpenXR") as OpenXRInterface
	if xr_interface == null or not xr_interface.is_initialized():
		push_error("Tibo Narvalo : OpenXR indisponible.")
		return

	var viewport := get_viewport()
	viewport.use_xr = true
	viewport.transparent_bg = true
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)

	if not xr_interface.session_begun.is_connected(_on_session_begun):
		xr_interface.session_begun.connect(_on_session_begun)

	if not xr_interface.session_focussed.is_connected(_on_session_focussed):
		xr_interface.session_focussed.connect(_on_session_focussed)

	call_deferred("_enable_passthrough")


func _physics_process(delta: float) -> void:
	if xr_camera == null:
		return

	if get_tree().paused:
		_check_home_gesture(delta)
		return

	_update_hand_speeds(delta)

	if game_state != "playing":
		guard_hold = 0.0
		standing_y = xr_camera.global_position.y
		home_hold = 0.0
		return

	run_time += delta
	combo_time = maxf(0.0, combo_time - delta)

	if combo_time <= 0.0:
		combo_count = 0

	var head_y := xr_camera.global_position.y
	standing_y = maxf(head_y, standing_y - delta * 0.02)

	if _hands_in_guard():
		guard_hold += delta
	else:
		guard_hold = 0.0

	_process_pickups(delta)
	_update_low_health(delta)
	_check_home_gesture(delta)


# --- alerte vie basse : bords rouges + battement de coeur ---

var vignette: MeshInstance3D
var vignette_alpha := 0.0
var heartbeat_timer := 0.0


func _build_vignette() -> void:
	var shader := Shader.new()
	shader.code = """shader_type spatial;
render_mode unshaded, cull_disabled, depth_test_disabled, blend_mix;
uniform float strength = 0.0;
void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	float edge = smoothstep(0.45, 1.05, d);
	ALBEDO = vec3(0.85, 0.02, 0.02);
	ALPHA = edge * strength;
}
"""
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.render_priority = 100
	var quad := QuadMesh.new()
	quad.size = Vector2(1.2, 1.2)
	vignette = MeshInstance3D.new()
	vignette.mesh = quad
	vignette.material_override = mat
	vignette.position = Vector3(0, 0, -0.35)
	vignette.visible = false
	vignette.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	xr_camera.add_child(vignette)


func _update_low_health(delta: float) -> void:
	if vignette == null:
		_build_vignette()

	var low := player_health <= 35 and player_health > 0
	var target := 0.0

	if low:
		target = 0.35 + 0.35 * (1.0 - float(player_health) / 35.0)
		heartbeat_timer -= delta

		if heartbeat_timer <= 0.0:
			heartbeat_timer = 0.55 + 0.5 * float(player_health) / 35.0
			vignette_alpha = target + 0.25
			GameAudio.play_sfx("block", null, -7.0, 0.45)
			haptic_both(0.25, 0.08)
	else:
		heartbeat_timer = 0.0

	vignette_alpha = move_toward(vignette_alpha, target * (0.6 if low else 0.0), delta * 1.2)
	vignette.visible = vignette_alpha > 0.01
	(vignette.material_override as ShaderMaterial).set_shader_parameter("strength", clampf(vignette_alpha, 0.0, 0.9))


func _update_hand_speeds(delta: float) -> void:
	for hand_name in ["left", "right"]:
		var hand := left_hand if hand_name == "left" else right_hand

		if hand == null or not hand.get_is_active() or delta <= 0.0:
			hand_speed[hand_name] = 0.0
			hand_velocity[hand_name] = Vector3.ZERO
			continue

		var pos := hand.global_position
		var velocity_now := (pos - Vector3(hand_prev[hand_name])) / delta
		hand_prev[hand_name] = pos

		if velocity_now.length() > 12.0:
			velocity_now = Vector3.ZERO

		hand_velocity[hand_name] = Vector3(hand_velocity[hand_name]).lerp(velocity_now, 0.5)
		hand_speed[hand_name] = Vector3(hand_velocity[hand_name]).length()
		whoosh_cooldown[hand_name] = maxf(0.0, float(whoosh_cooldown[hand_name]) - delta)

		if game_state == "playing" and float(hand_speed[hand_name]) > WHOOSH_SPEED and float(whoosh_cooldown[hand_name]) <= 0.0:
			whoosh_cooldown[hand_name] = 0.28
			GameAudio.play_sfx("whoosh", pos, -6.0, randf_range(0.9, 1.2))


# Un Tibo peut-il voir un coup arriver sur lui ? (pour l'esquive)
func swing_threat(pos: Vector3) -> bool:
	for hand_name in ["left", "right"]:
		if selected_mode == MODE_BERNI and hand_name == "right":
			continue

		var hand := left_hand if hand_name == "left" else right_hand

		if hand == null or float(hand_speed[hand_name]) < 2.0:
			continue

		var to_target := pos - hand.global_position

		if to_target.length() > 1.3 or to_target.length() < 0.01:
			continue

		if Vector3(hand_velocity[hand_name]).normalized().dot(to_target.normalized()) > 0.5:
			return true

	return false


func reduced_damage(damage: int) -> int:
	return int(damage * (1.0 - GUARD_REDUCTION))


func _check_home_gesture(delta: float) -> void:
	var pressed := false

	for hand in [left_hand, right_hand]:
		if hand != null and (hand as XRController3D).get_is_active() and (hand as XRController3D).is_button_pressed("menu_button"):
			pressed = true

	if pressed and not menu_button_was:
		menu_button_was = true
		_toggle_pause()
		return

	menu_button_was = pressed

	var both := true

	for hand in [left_hand, right_hand]:
		if hand == null or not (hand as XRController3D).get_is_active() or not (hand as XRController3D).is_button_pressed("ax_button"):
			both = false

	if both:
		home_hold += delta

		if home_hold >= HOME_HOLD:
			home_hold = 0.0
			_go_home()
	else:
		home_hold = 0.0


func _toggle_pause() -> void:
	if game_state != "playing":
		return

	var now_paused := not get_tree().paused
	get_tree().paused = now_paused
	GameAudio.play_sfx("back")

	if now_paused:
		GameFeedback.show_message("PAUSE - MENU : REPRENDRE / A+X : ACCUEIL", 600.0)
	else:
		GameFeedback.show_message("", 0.01)


func _go_home() -> void:
	if game_state != "playing" and game_state != "game_over":
		return

	if get_tree().paused:
		get_tree().paused = false
		GameFeedback.show_message("", 0.01)

	GameAudio.play_sfx("back")
	_clear_pickups()
	_show_menu()


func _replay() -> void:
	if game_state != "game_over":
		return

	_show_menu()
	_start_game()


# --- bieres de soin ---

func _maybe_drop_beer(enemy: Node) -> void:
	if not enemy is Node3D or prop_root == null:
		return

	var chance := 0.30

	if player_health < 50:
		chance = 0.55

	if randf() > chance or get_tree().get_nodes_in_group("beer_pickup").size() >= 2:
		return

	var pickup := BeerPickup.new()
	prop_root.add_child(pickup)
	var pos := (enemy as Node3D).global_position
	pos.y = xr_camera.global_position.y - 0.65
	pickup.global_position = pos
	pickup.base_y = pos.y
	GameAudio.play_sfx("spawn", pos, -6.0, 1.5)


func _clear_pickups() -> void:
	if is_instance_valid(held_beer):
		held_beer.queue_free()

	held_beer = null
	held_hand = ""
	drink_timer = 0.0

	for node in get_tree().get_nodes_in_group("beer_pickup"):
		node.queue_free()


func _process_pickups(delta: float) -> void:
	var grips := {}

	for hand_name in ["left", "right"]:
		var hand := left_hand if hand_name == "left" else right_hand
		grips[hand_name] = hand != null and hand.get_is_active() and (hand.is_button_pressed("grip_click") or hand.get_float("grip") > 0.7)

	if is_instance_valid(held_beer):
		var hand := left_hand if held_hand == "left" else right_hand

		if not bool(grips[held_hand]):
			var drop_pos := held_beer.global_position
			drop_pos.y = xr_camera.global_position.y - 1.55
			held_beer.global_position = drop_pos
			held_beer.base_y = drop_pos.y
			held_beer.set_held(false)
			held_beer.add_to_group("beer_pickup")
			held_beer = null
			drink_timer = 0.0
		else:
			held_beer.global_position = hand.global_position + Vector3(0, 0.03, 0)
			var mouth := xr_camera.global_position + Vector3(0, -0.12, 0)

			if held_beer.global_position.distance_to(mouth) < DRINK_RADIUS:
				drink_timer += delta

				if drink_timer >= DRINK_TIME:
					_drink_beer()
			else:
				drink_timer = 0.0
	else:
		for hand_name in ["left", "right"]:
			if bool(grips[hand_name]) and not bool(grip_was[hand_name]):
				_try_grab(hand_name)

	grip_was["left"] = grips["left"]
	grip_was["right"] = grips["right"]


func _try_grab(hand_name: String) -> void:
	var hand := left_hand if hand_name == "left" else right_hand
	var best: BeerPickup
	var best_distance := GRAB_RADIUS

	for node in get_tree().get_nodes_in_group("beer_pickup"):
		var pickup := node as BeerPickup

		if pickup == null:
			continue

		var distance := pickup.global_position.distance_to(hand.global_position)

		if distance < best_distance:
			best_distance = distance
			best = pickup

	if best == null:
		return

	held_beer = best
	held_hand = hand_name
	held_beer.set_held(true)
	GameAudio.play_sfx("grab", hand.global_position)
	hand.trigger_haptic_pulse("haptic", 0.0, 0.5, 0.08, 0.0)


func _drink_beer() -> void:
	var amount := held_beer.heal_amount
	player_health = mini(player_max_health, player_health + amount)
	CombatFX.heal_effect(xr_camera.global_position + Vector3(0, -0.1, -0.4), amount)
	GameAudio.play_sfx("drink")
	GameAudio.play_sfx("heal")
	haptic_both(0.4, 0.12)
	Progress.event("drink")
	held_beer.queue_free()
	held_beer = null
	held_hand = ""
	drink_timer = 0.0
	_update_hud()


# Garde : les deux poings devant le visage.
func _hands_in_guard() -> bool:
	if left_hand == null or right_hand == null:
		return false

	if not left_hand.get_is_active() or not right_hand.get_is_active():
		return false

	if selected_mode == MODE_BERNI:
		return false

	var head := xr_camera.global_position

	for hand in [left_hand, right_hand]:
		var offset: Vector3 = (hand as Node3D).global_position - head
		var flat := Vector2(offset.x, offset.z).length()

		if flat > 0.45 or offset.y < -0.40 or offset.y > 0.15:
			return false

	return true


func is_guarding() -> bool:
	return game_state == "playing" and guard_hold >= GUARD_HOLD


func is_ducking() -> bool:
	return game_state == "playing" and standing_y - xr_camera.global_position.y > DUCK_DROP


func haptic_both(strength: float, seconds: float) -> void:
	for hand in [left_hand, right_hand]:
		if hand != null and (hand as XRController3D).get_is_active():
			(hand as XRController3D).trigger_haptic_pulse("haptic", 0.0, strength, seconds, 0.0)


func _create_runtime_objects() -> void:
	prop_root = Node3D.new()
	prop_root.name = "Props"
	add_child(prop_root)

	menu_root = Node3D.new()
	menu_root.name = "MainMenu"
	add_child(menu_root)
	menu_root.visible = false
	_create_menu()

	shovel_root = _create_shovel()
	right_hand.add_child(shovel_root)
	shovel_root.visible = false

	shovel_hit_area = shovel_root.get_node("HitArea") as Area3D
	shovel_hit_area.body_entered.connect(_on_shovel_body_entered)
	shovel_hit_area.monitoring = false


func _create_menu() -> void:
	var title := Label3D.new()
	title.name = "Title"
	title.text = "TIBO NARVALO"
	title.position = Vector3(0, 1.05, 0)
	title.font_size = 105
	title.outline_size = 14
	title.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	menu_root.add_child(title)

	var subtitle := Label3D.new()
	subtitle.name = "Subtitle"
	subtitle.text = "Choisis ton mode et ta difficulte"
	subtitle.position = Vector3(0, 0.72, 0)
	subtitle.font_size = 40
	subtitle.outline_size = 8
	subtitle.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	menu_root.add_child(subtitle)

	menu_root.add_child(
		_create_button(
			"COMBAT",
			"mode",
			MODE_COMBAT,
			Vector3(-0.65, 0.30, 0),
			Color(0.12, 0.55, 0.95)
		)
	)

	menu_root.add_child(
		_create_button(
			"MODE BERNI",
			"mode",
			MODE_BERNI,
			Vector3(0.65, 0.30, 0),
			Color(0.95, 0.65, 0.10)
		)
	)

	menu_root.add_child(
		_create_button(
			"FACILE",
			"difficulty",
			DIFF_EASY,
			Vector3(-0.85, -0.20, 0),
			Color(0.15, 0.80, 0.25)
		)
	)

	menu_root.add_child(
		_create_button(
			"NORMAL",
			"difficulty",
			DIFF_NORMAL,
			Vector3(0, -0.20, 0),
			Color(0.95, 0.75, 0.10)
		)
	)

	menu_root.add_child(
		_create_button(
			"DIFFICILE",
			"difficulty",
			DIFF_HARD,
			Vector3(0.85, -0.20, 0),
			Color(0.90, 0.20, 0.15)
		)
	)

	menu_status = Label3D.new()
	menu_status.name = "Status"
	menu_status.position = Vector3(0, -0.53, 0)
	menu_status.font_size = 32
	menu_status.outline_size = 7
	menu_status.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	menu_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	menu_root.add_child(menu_status)

	menu_root.add_child(
		_create_button(
			"LANCER",
			"start",
			"start",
			Vector3(0, -0.88, 0),
			Color(0.65, 0.20, 0.85)
		)
	)

	_update_menu_status()


func _create_button(
	button_text: String,
	button_type: String,
	value: String,
	pos: Vector3,
	color: Color
) -> Area3D:
	var area := Area3D.new()
	area.name = "%s_%s" % [button_type, value]
	area.position = pos
	area.collision_layer = 2
	area.collision_mask = 0
	area.monitorable = true
	area.monitoring = true
	area.set_meta("type", button_type)
	area.set_meta("value", value)

	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(0.72, 0.28, 0.15)
	collision.shape = shape
	area.add_child(collision)

	var mesh := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(0.72, 0.28, 0.15)
	mesh.mesh = box

	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.30
	mesh.material_override = material
	area.add_child(mesh)

	var label := Label3D.new()
	label.text = button_text
	label.position = Vector3(0, 0, 0.10)
	label.font_size = 38
	label.outline_size = 7
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	area.add_child(label)

	return area


func _create_shovel() -> Node3D:
	var root := Node3D.new()
	root.name = "BerniShovel"
	root.position = Vector3(0.10, -0.08, -0.28)
	root.rotation_degrees = Vector3(-58, -10, 28)

	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color(0.42, 0.25, 0.10)
	wood.roughness = 0.92

	var metal := StandardMaterial3D.new()
	metal.albedo_color = Color(0.72, 0.74, 0.78)
	metal.metallic = 0.78
	metal.roughness = 0.22

	var dark_metal := StandardMaterial3D.new()
	dark_metal.albedo_color = Color(0.25, 0.27, 0.30)
	dark_metal.metallic = 0.72
	dark_metal.roughness = 0.28

	var shaft := MeshInstance3D.new()
	var shaft_mesh := CylinderMesh.new()
	shaft_mesh.height = 0.84
	shaft_mesh.top_radius = 0.017
	shaft_mesh.bottom_radius = 0.017
	shaft.mesh = shaft_mesh
	shaft.material_override = wood
	root.add_child(shaft)

	var grip_left := MeshInstance3D.new()
	var grip_side_mesh := BoxMesh.new()
	grip_side_mesh.size = Vector3(0.024, 0.12, 0.024)
	grip_left.mesh = grip_side_mesh
	grip_left.position = Vector3(-0.06, -0.46, 0)
	grip_left.material_override = wood
	root.add_child(grip_left)

	var grip_right := MeshInstance3D.new()
	grip_right.mesh = grip_side_mesh
	grip_right.position = Vector3(0.06, -0.46, 0)
	grip_right.material_override = wood
	root.add_child(grip_right)

	var grip_top := MeshInstance3D.new()
	var grip_top_mesh := BoxMesh.new()
	grip_top_mesh.size = Vector3(0.15, 0.025, 0.025)
	grip_top.mesh = grip_top_mesh
	grip_top.position = Vector3(0, -0.515, 0)
	grip_top.material_override = wood
	root.add_child(grip_top)

	var connector := MeshInstance3D.new()
	var connector_mesh := CylinderMesh.new()
	connector_mesh.height = 0.10
	connector_mesh.top_radius = 0.027
	connector_mesh.bottom_radius = 0.022
	connector.mesh = connector_mesh
	connector.position = Vector3(0, 0.40, 0)
	connector.material_override = dark_metal
	root.add_child(connector)

	var blade_top := MeshInstance3D.new()
	var blade_top_mesh := BoxMesh.new()
	blade_top_mesh.size = Vector3(0.19, 0.16, 0.036)
	blade_top.mesh = blade_top_mesh
	blade_top.position = Vector3(0, 0.53, 0)
	blade_top.material_override = metal
	root.add_child(blade_top)

	var blade_mid := MeshInstance3D.new()
	var blade_mid_mesh := BoxMesh.new()
	blade_mid_mesh.size = Vector3(0.14, 0.15, 0.032)
	blade_mid.mesh = blade_mid_mesh
	blade_mid.position = Vector3(0, 0.64, 0)
	blade_mid.rotation_degrees = Vector3(0, 0, 8)
	blade_mid.material_override = metal
	root.add_child(blade_mid)

	var blade_tip := MeshInstance3D.new()
	var blade_tip_mesh := BoxMesh.new()
	blade_tip_mesh.size = Vector3(0.08, 0.12, 0.026)
	blade_tip.mesh = blade_tip_mesh
	blade_tip.position = Vector3(0, 0.74, 0)
	blade_tip.rotation_degrees = Vector3(0, 0, 16)
	blade_tip.material_override = metal
	root.add_child(blade_tip)

	var hit_area := Area3D.new()
	hit_area.name = "HitArea"
	hit_area.collision_layer = 0
	hit_area.collision_mask = 1
	hit_area.monitoring = false
	hit_area.monitorable = false

	var hit_shape := CollisionShape3D.new()
	var box_shape := BoxShape3D.new()
	box_shape.size = Vector3(0.30, 0.32, 0.16)
	hit_shape.shape = box_shape
	hit_shape.position = Vector3(0, 0.60, 0)
	hit_area.add_child(hit_shape)

	root.add_child(hit_area)
	return root


func _load_beers() -> void:
	beer_scenes.clear()

	for path in [
		"res://assets/props/Bier1.glb",
		"res://assets/props/Bier2.glb"
	]:
		if ResourceLoader.exists(path):
			var resource := load(path)
			if resource is PackedScene:
				beer_scenes.append(resource as PackedScene)


func _on_session_begun() -> void:
	_enable_passthrough()
	call_deferred("_show_menu_if_boot")


func _on_session_focussed() -> void:
	_enable_passthrough()
	call_deferred("_show_menu_if_boot")


func _show_menu_if_boot() -> void:
	if game_state != "boot":
		return

	await get_tree().create_timer(0.35).timeout

	if game_state == "boot":
		_show_menu()


func _enable_passthrough() -> void:
	if xr_interface == null:
		return

	var modes := xr_interface.get_supported_environment_blend_modes()

	if XRInterface.XR_ENV_BLEND_MODE_ALPHA_BLEND in modes:
		xr_interface.environment_blend_mode = XRInterface.XR_ENV_BLEND_MODE_ALPHA_BLEND
	elif XRInterface.XR_ENV_BLEND_MODE_ADDITIVE in modes:
		xr_interface.environment_blend_mode = XRInterface.XR_ENV_BLEND_MODE_ADDITIVE


func _hide_vignette() -> void:
	vignette_alpha = 0.0

	if vignette:
		vignette.visible = false


func _show_menu() -> void:
	_hide_vignette()
	get_tree().paused = false
	game_state = "menu"
	game_over = false
	wave_transition_pending = false
	menu_input_locked = false

	_clear_tibos()
	_clear_pickups()
	_tint_environment(1)

	shovel_root.visible = false
	shovel_hit_area.set_deferred("monitoring", false)

	left_hit_area.set_deferred("monitoring", true)
	right_hit_area.set_deferred("monitoring", true)

	health_hud.visible = false
	menu_root.visible = true

	_place_menu()
	_spawn_beers()
	_update_menu_status()


func _place_menu() -> void:
	var forward := -xr_camera.global_transform.basis.z
	forward.y = 0.0

	if forward.length_squared() < 0.01:
		forward = Vector3.FORWARD
	else:
		forward = forward.normalized()

	var menu_position := xr_camera.global_position + forward * 2.1
	menu_position.y = xr_camera.global_position.y - 0.25
	menu_root.global_position = menu_position

	var target := xr_camera.global_position
	target.y = menu_root.global_position.y
	menu_root.look_at(target, Vector3.UP)


func _on_menu_area_entered(area: Area3D) -> void:
	if game_state != "menu" or menu_input_locked:
		return

	if not area.has_meta("type"):
		return

	menu_input_locked = true

	var button_type := String(area.get_meta("type"))
	var value := String(area.get_meta("value"))

	if button_type == "mode":
		selected_mode = value
		_update_menu_status()
	elif button_type == "difficulty":
		selected_difficulty = value
		_update_menu_status()
	elif button_type == "start":
		_start_game()

	await get_tree().create_timer(0.25).timeout
	menu_input_locked = false


func _update_menu_status() -> void:
	if menu_status == null:
		return

	menu_status.text = "MODE : %s    DIFFICULTE : %s" % [
		selected_mode.to_upper(),
		selected_difficulty.to_upper()
	]


func _start_game() -> void:
	if game_state != "menu":
		return

	game_state = "playing"
	game_over = false
	wave_transition_pending = false

	menu_root.visible = false
	health_hud.visible = true

	player_health = player_max_health
	wave = 0
	wave_total = 0
	wave_spawned = 0
	wave_defeated = 0
	active_tibos = 0

	if selected_difficulty == DIFF_EASY:
		max_active_tibos = 1
	elif selected_difficulty == DIFF_NORMAL:
		max_active_tibos = 2
	else:
		max_active_tibos = 3

	TiboEnemy.max_attackers = 2 if selected_difficulty == DIFF_HARD else 1
	combo_count = 0
	combo_time = 0.0
	best_combo = 0
	run_time = 0.0
	damage_this_wave = false
	end_stats = {}
	_clear_pickups()
	Progress.start_run()
	standing_y = xr_camera.global_position.y
	guard_hold = 0.0

	var berni_enabled := selected_mode == MODE_BERNI
	shovel_root.visible = berni_enabled
	shovel_hit_area.set_deferred("monitoring", berni_enabled)

	left_hit_area.set_deferred("monitoring", true)
	right_hit_area.set_deferred("monitoring", not berni_enabled)

	_start_wave()


func _start_wave() -> void:
	if game_state != "playing" or game_over:
		return

	wave_transition_pending = false

	if wave > 0 and not damage_this_wave:
		Progress.event("flawless")

	damage_this_wave = false
	wave += 1
	Progress.event("wave", wave)
	_tint_environment(wave)

	if selected_difficulty == DIFF_EASY:
		wave_total = mini(2 + wave, 5)
	elif selected_difficulty == DIFF_NORMAL:
		wave_total = mini(3 + wave, 7)
	else:
		wave_total = mini(4 + wave, 9)

	wave_spawned = 0
	wave_defeated = 0
	active_tibos = 0

	_fill_active_slots()
	_update_hud()


func _fill_active_slots() -> void:
	if game_state != "playing" or game_over:
		return

	while active_tibos < max_active_tibos and wave_spawned < wave_total:
		_spawn_one_tibo()


func _spawn_one_tibo() -> void:
	var angle := randf() * TAU
	var distance := randf_range(3.2, 4.2)

	var center := xr_camera.global_position
	center.y -= 1.65

	var spawn_position := center + Vector3(
		cos(angle) * distance,
		0,
		sin(angle) * distance
	)

	var tibo := TIBO_SCENE.instantiate() as TiboEnemy
	tibo.kind = _pick_kind()

	if selected_difficulty == DIFF_EASY:
		tibo.move_speed *= 0.80
		tibo.attack_damage = 6
		tibo.max_health = 75
	elif selected_difficulty == DIFF_NORMAL:
		tibo.attack_damage = 10
		tibo.max_health = 100
	else:
		tibo.move_speed *= 1.15
		tibo.attack_damage = 14
		tibo.max_health = 125

	enemy_root.add_child(tibo)
	tibo.global_position = spawn_position

	tibo.player_hit.connect(_on_tibo_hit_player)
	tibo.defeated.connect(_on_tibo_defeated)

	wave_spawned += 1
	active_tibos += 1
	_update_hud()


const WAVE_COLORS := [
	Color(0.78, 0.80, 0.95),
	Color(0.60, 0.90, 1.00),
	Color(0.72, 1.00, 0.82),
	Color(1.00, 0.86, 0.66),
	Color(1.00, 0.72, 0.95),
]
const BOSS_COLOR := Color(1.0, 0.52, 0.48)


func _tint_environment(wave_number: int) -> void:
	var world := get_node_or_null("WorldEnvironment") as WorldEnvironment
	var sun := get_node_or_null("Sun") as DirectionalLight3D

	if world == null or world.environment == null:
		return

	var color: Color = BOSS_COLOR if wave_number > 0 and wave_number % 5 == 0 else WAVE_COLORS[maxi(wave_number - 1, 0) % WAVE_COLORS.size()]
	var tween := create_tween()
	tween.tween_property(world.environment, "ambient_light_color", color, 1.2)

	if sun != null:
		tween.parallel().tween_property(sun, "light_color", color.lerp(Color.WHITE, 0.5), 1.2)


func _pick_kind() -> String:
	if wave % 5 == 0:
		return "normal"

	var roll := randf()
	var throwers := 0

	for node in get_tree().get_nodes_in_group("tibo"):
		var other := node as TiboEnemy

		if other != null and not other.is_dead and other.kind == "lanceur":
			throwers += 1

	if wave >= 4 and roll < 0.14 and throwers == 0:
		return "lanceur"

	if wave >= 3 and roll < 0.30:
		return "costaud"

	if wave >= 2 and roll < 0.52:
		return "rapide"

	return "normal"


func _on_hand_body_entered(body: Node3D, hand_name: String) -> void:
	if get_tree().paused:
		return

	if game_state != "playing" or game_over:
		return

	if not body is TiboEnemy:
		return

	if selected_mode == MODE_BERNI and hand_name == "right":
		return

	var enemy := body as TiboEnemy

	if enemy.is_dead or enemy.is_dodging():
		return

	var speed := float(hand_speed[hand_name])
	var power := 0.35

	if speed >= PUNCH_MIN_SPEED:
		power = clampf(speed / 3.0, 0.6, 1.6)

	combo_count += 1
	combo_time = COMBO_WINDOW
	best_combo = maxi(best_combo, combo_count)
	var combo_bonus := minf(1.35, 1.0 + 0.07 * float(combo_count - 1))
	var damage := maxi(1, int(hand_damage * power * combo_bonus))
	var strong := power >= 1.15

	enemy.take_hit(damage, power)

	var impact_pos := enemy.global_position + Vector3(0, 1.3, 0)
	GameAudio.play_sfx("punch_strong" if strong else "punch", impact_pos, 0.0, randf_range(0.92, 1.08))

	var hand := left_hand if hand_name == "left" else right_hand

	if hand != null and hand.get_is_active():
		hand.trigger_haptic_pulse("haptic", 0.0, clampf(0.4 + power * 0.4, 0.4, 1.0), 0.09, 0.0)

	if combo_count >= 2:
		GameFeedback.show_combo(combo_count)
		GameAudio.play_sfx("combo", null, -4.0, 1.0 + 0.05 * minf(combo_count, 8))
		Progress.event("combo", combo_count)


func _on_shovel_body_entered(body: Node3D) -> void:
	if get_tree().paused:
		return

	if game_state != "playing" or game_over:
		return

	if selected_mode != MODE_BERNI:
		return

	if not body is TiboEnemy:
		return

	(body as TiboEnemy).take_hit(shovel_damage)
	GameAudio.play_sfx("shovel", (body as Node3D).global_position + Vector3(0, 1.2, 0))


func _on_tibo_hit_player(damage: int) -> void:
	if game_state != "playing" or game_over:
		return

	if is_guarding():
		damage = int(damage * (1.0 - GUARD_REDUCTION))

	haptic_both(0.8, 0.15)
	damage_this_wave = true

	player_health = max(0, player_health - damage)
	_update_hud()

	if player_health <= 0:
		call_deferred("_game_over")


func _on_tibo_defeated(_tibo: Node) -> void:
	if game_state != "playing":
		return

	Progress.event("ko")
	_maybe_drop_beer(_tibo)

	active_tibos = max(0, active_tibos - 1)
	wave_defeated += 1
	_update_hud()

	if wave_defeated >= wave_total:
		if not wave_transition_pending:
			wave_transition_pending = true
			call_deferred("_next_wave_after_pause")
	else:
		call_deferred("_replacement_after_pause")


func _replacement_after_pause() -> void:
	await get_tree().create_timer(0.75).timeout

	if game_state == "playing" and not game_over:
		_fill_active_slots()


func _next_wave_after_pause() -> void:
	await get_tree().create_timer(1.75).timeout

	if game_state == "playing" and not game_over:
		_start_wave()


func _game_over() -> void:
	_hide_vignette()
	if game_over:
		return

	game_over = true
	game_state = "game_over"

	shovel_hit_area.set_deferred("monitoring", false)
	left_hit_area.set_deferred("monitoring", false)
	right_hit_area.set_deferred("monitoring", false)

	_clear_tibos()
	_clear_pickups()
	_finish_run()

	health_hud.visible = true
	health_hud.text = "LES TIBO T'ONT EU !"
	GameAudio.play_sfx("gameover")


func _finish_run() -> void:
	var final_score := int(GameFeedback.score)
	var is_record := Progress.submit_run(selected_mode, selected_difficulty, final_score)

	end_stats = {
		"score": final_score,
		"wave": wave,
		"kills": int(GameFeedback.ko_count),
		"best_combo": best_combo,
		"seconds": int(run_time),
		"record": Progress.get_record(selected_mode, selected_difficulty),
		"new_record": is_record,
		"achievements": Progress.new_this_run.duplicate(),
		"unlocked": Progress.unlocked_count(),
		"total": Progress.total_count(),
	}

	if is_record:
		GameAudio.play_sfx("record")


func _spawn_beers() -> void:
	for child in prop_root.get_children():
		child.queue_free()

	if beer_scenes.is_empty():
		return

	var center := xr_camera.global_position
	var floor_y := center.y - 1.65

	for i in range(GraphicsQuality.beer_count):
		var packed := beer_scenes[randi() % beer_scenes.size()]
		var beer := packed.instantiate()

		if not beer is Node3D:
			continue

		prop_root.add_child(beer)

		var beer_node := beer as Node3D
		var angle := randf() * TAU
		var distance := randf_range(1.0, 3.5)

		beer_node.global_position = Vector3(
			center.x + cos(angle) * distance,
			floor_y + 0.04,
			center.z + sin(angle) * distance
		)

		beer_node.rotation = Vector3(
			randf_range(-0.20, 1.10),
			randf() * TAU,
			randf_range(-1.10, 1.10)
		)

		beer_node.scale = Vector3.ONE * 0.22


func _clear_tibos() -> void:
	for child in enemy_root.get_children():
		child.queue_free()

	active_tibos = 0


func _update_hud() -> void:
	if health_hud == null:
		return

	var remaining: int = maxi(0, wave_total - wave_defeated)

	health_hud.text = "%s / %s\nVIE %d   VAGUE %d   ACTIFS %d   RESTANTS %d" % [
		selected_mode.to_upper(),
		selected_difficulty.to_upper(),
		player_health,
		wave,
		active_tibos,
		remaining
	]
