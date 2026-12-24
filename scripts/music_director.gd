extends Node

# Musique d'ambiance generee par le jeu (aucun fichier audio) : une nappe calme
# et une couche rythmee qui monte avec les vagues.

const RATE := 11025
const BAR_SECONDS := 2.0
const BARS := 4
const CHUNK := 2500

const CHORDS := [
	[110.0, 130.81, 164.81],
	[87.31, 110.0, 130.81],
	[130.81, 164.81, 196.0],
	[98.0, 123.47, 146.83],
]
const ROOTS := [55.0, 43.65, 65.41, 49.0]

var pad_player: AudioStreamPlayer
var drive_player: AudioStreamPlayer
var pad_data := PackedByteArray()
var drive_data := PackedByteArray()
var total_samples := 0
var pad_done := 0
var drive_done := 0
var started := false
var pad_db := -80.0
var drive_db := -80.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	total_samples = int(RATE * BAR_SECONDS * BARS)
	pad_data.resize(total_samples * 2)
	drive_data.resize(total_samples * 2)

	pad_player = AudioStreamPlayer.new()
	drive_player = AudioStreamPlayer.new()
	add_child(pad_player)
	add_child(drive_player)
	pad_player.volume_db = -80.0
	drive_player.volume_db = -80.0


func _process(delta: float) -> void:
	if pad_done < total_samples:
		_render_pad(pad_done, mini(pad_done + CHUNK, total_samples))
		pad_done = mini(pad_done + CHUNK, total_samples)
		return

	if drive_done < total_samples:
		_render_drive(drive_done, mini(drive_done + CHUNK, total_samples))
		drive_done = mini(drive_done + CHUNK, total_samples)
		return

	if not started:
		_start()

	_update_mix(delta)


func _start() -> void:
	started = true
	pad_player.stream = _make_stream(pad_data)
	drive_player.stream = _make_stream(drive_data)
	pad_player.play()
	drive_player.play()


func _make_stream(data: PackedByteArray) -> AudioStreamWAV:
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = RATE
	stream.stereo = false
	stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
	stream.loop_begin = 0
	stream.loop_end = total_samples
	stream.data = data
	return stream


func _update_mix(delta: float) -> void:
	var main := get_tree().current_scene
	var state := ""
	var wave := 0

	if main != null:
		var state_value = main.get("game_state")
		var wave_value = main.get("wave")

		if state_value != null:
			state = String(state_value)

		if wave_value != null:
			wave = int(wave_value)

	var pad_target := -15.0
	var drive_target := -80.0

	if state == "playing":
		pad_target = -19.0
		drive_target = -13.0 + minf(float(wave) * 0.7, 6.0)

		if wave > 0 and wave % 5 == 0:
			drive_target += 2.0
	elif state == "game_over":
		pad_target = -24.0

	pad_db = move_toward(pad_db, pad_target, delta * 12.0)
	drive_db = move_toward(drive_db, drive_target, delta * 18.0)
	pad_player.volume_db = pad_db
	drive_player.volume_db = drive_db


func _write(data: PackedByteArray, index: int, value: float) -> void:
	data.encode_s16(index * 2, int(clampf(value, -1.0, 1.0) * 30000.0))


func _render_pad(from_sample: int, to_sample: int) -> void:
	for i in range(from_sample, to_sample):
		var t := float(i) / RATE
		var bar := int(t / BAR_SECONDS) % BARS
		var local := fmod(t, BAR_SECONDS)
		var envelope := minf(local / 0.5, 1.0) * minf((BAR_SECONDS - local) / 0.5, 1.0)
		var sample := 0.0

		for frequency in CHORDS[bar]:
			var f: float = frequency
			sample += sin(TAU * f * t) * 0.5
			sample += sin(TAU * f * 2.0 * t + 0.4) * 0.18

		_write(pad_data, i, sample * envelope * 0.22)


func _render_drive(from_sample: int, to_sample: int) -> void:
	for i in range(from_sample, to_sample):
		var t := float(i) / RATE
		var bar := int(t / BAR_SECONDS) % BARS
		var beat_time := fmod(t, 0.5)
		var eighth_time := fmod(t, 0.25)
		var sample := 0.0

		# grosse caisse sur chaque temps
		var kick_env := exp(-beat_time * 26.0)
		var kick_freq := 45.0 + 90.0 * exp(-beat_time * 30.0)
		sample += sin(TAU * kick_freq * beat_time) * kick_env * 0.9

		# charleston sur les contre-temps
		if fmod(t + 0.25, 0.5) < 0.05:
			var hat_time := fmod(t + 0.25, 0.5)
			sample += (randf() * 2.0 - 1.0) * exp(-hat_time * 90.0) * 0.18

		# basse en croches
		var root: float = ROOTS[bar]
		var bass_env := exp(-eighth_time * 9.0)
		var bass := sin(TAU * root * t) + 0.35 * sin(TAU * root * 2.0 * t)
		sample += bass * bass_env * 0.42

		_write(drive_data, i, sample * 0.8)
