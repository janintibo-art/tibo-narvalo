extends Node

# Reglages graphiques : ECO (fluidite max), NORMAL, BEAU, et AUTO (par defaut)
# qui adapte la resolution toute seule pour garder la fluidite du Quest.

const LEVELS := ["auto", "eco", "normal", "beau"]
const LABELS := {"auto": "AUTO", "eco": "ECO", "normal": "NORMAL", "beau": "BEAU"}
const SAVE_PATH := "user://graphics.cfg"
const SCALE_MIN := 0.70
const SCALE_MAX := 1.20

const PRESETS := {
	"eco": {"msaa": 0, "scale": 0.80, "foveation": 3, "fx": 0.5, "beers": 3, "shadows": false, "refresh": 72.0},
	"normal": {"msaa": 1, "scale": 1.00, "foveation": 2, "fx": 0.8, "beers": 5, "shadows": true, "refresh": 90.0},
	"beau": {"msaa": 2, "scale": 1.20, "foveation": 1, "fx": 1.0, "beers": 8, "shadows": true, "refresh": 90.0},
}

var level := "auto"
var fx_scale := 0.8
var beer_count := 5
var shadows_enabled := true
var render_scale := 1.0
var target_refresh := 90.0

var xr_interface: OpenXRInterface
var applied_scale := -1.0
var fps_low_time := 0.0
var fps_high_time := 0.0
var scale_cooldown := 0.0
var bound := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_load()
	_apply_non_xr()


func _process(delta: float) -> void:
	if not bound:
		_try_bind()
	if xr_interface == null:
		return
	if level == "auto":
		_adapt(delta)


func _try_bind() -> void:
	var interface := XRServer.find_interface("OpenXR") as OpenXRInterface
	if interface == null or not interface.is_initialized():
		return
	xr_interface = interface
	bound = true
	if not xr_interface.session_begun.is_connected(_on_session_begun):
		xr_interface.session_begun.connect(_on_session_begun)
	_apply_xr()


func _on_session_begun() -> void:
	_apply_xr()


func cycle_level() -> String:
	var index := LEVELS.find(level)
	level = LEVELS[(index + 1) % LEVELS.size()]
	_save()
	_apply_non_xr()
	_apply_xr()
	return level


func label() -> String:
	return String(LABELS.get(level, "AUTO"))


func _preset() -> Dictionary:
	if level == "auto":
		return PRESETS["normal"]
	return PRESETS[level]


func _apply_non_xr() -> void:
	var preset := _preset()
	fx_scale = float(preset["fx"])
	beer_count = int(preset["beers"])
	shadows_enabled = bool(preset["shadows"])
	target_refresh = float(preset["refresh"])
	render_scale = float(preset["scale"])
	var viewport := get_tree().root
	match int(preset["msaa"]):
		0:
			viewport.msaa_3d = Viewport.MSAA_DISABLED
		1:
			viewport.msaa_3d = Viewport.MSAA_2X
		_:
			viewport.msaa_3d = Viewport.MSAA_4X


func _apply_xr() -> void:
	if xr_interface == null:
		return
	var preset := _preset()
	_set_render_scale(float(preset["scale"]))
	xr_interface.foveation_level = int(preset["foveation"])
	xr_interface.foveation_dynamic = true
	var rates := xr_interface.get_available_display_refresh_rates()
	if not rates.is_empty():
		var wanted := float(preset["refresh"])
		var best := float(rates[0])
		for rate in rates:
			if absf(float(rate) - wanted) < absf(best - wanted):
				best = float(rate)
		target_refresh = best
		xr_interface.display_refresh_rate = best


func _set_render_scale(value: float) -> void:
	value = clampf(value, SCALE_MIN, SCALE_MAX)
	if absf(value - applied_scale) < 0.001:
		return
	applied_scale = value
	render_scale = value
	if xr_interface != null:
		xr_interface.render_target_size_multiplier = value


# Resolution dynamique : on baisse vite si ca rame, on remonte doucement.
func _adapt(delta: float) -> void:
	scale_cooldown = maxf(0.0, scale_cooldown - delta)
	var fps := Engine.get_frames_per_second()
	if fps <= 1.0:
		return
	if fps < target_refresh * 0.90:
		fps_low_time += delta
		fps_high_time = 0.0
	elif fps > target_refresh * 0.98:
		fps_high_time += delta
		fps_low_time = 0.0
	else:
		fps_low_time = 0.0
		fps_high_time = 0.0
	if scale_cooldown > 0.0:
		return
	if fps_low_time > 2.5 and applied_scale > SCALE_MIN + 0.001:
		_set_render_scale(applied_scale - 0.1)
		fps_low_time = 0.0
		scale_cooldown = 5.0
	elif fps_high_time > 12.0 and applied_scale < 1.0 - 0.001:
		_set_render_scale(minf(1.0, applied_scale + 0.05))
		fps_high_time = 0.0
		scale_cooldown = 12.0


func _load() -> void:
	var config := ConfigFile.new()
	if config.load(SAVE_PATH) != OK:
		return
	var saved := String(config.get_value("graphics", "level", "auto"))
	if LEVELS.has(saved):
		level = saved


func _save() -> void:
	var config := ConfigFile.new()
	config.set_value("graphics", "level", level)
	config.save(SAVE_PATH)
