extends Node

# Records par mode/difficulte et succes, sauvegardes dans user://tibo_progress.cfg.

const SAVE_PATH := "user://tibo_progress.cfg"

const ACHIEVEMENTS := {
	"first_ko": "PREMIER KO",
	"combo5": "COMBO x5",
	"parry10": "10 PARADES",
	"guard_break": "GARDE BRISEE",
	"wave5": "VAGUE 5",
	"wave10": "VAGUE 10",
	"flawless": "VAGUE SANS DEGATS",
	"drink": "BIERE BUE",
}

var records := {}
var counters := {}
var unlocked := {}
var new_this_run: Array[String] = []


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_load()


func record_key(mode: String, difficulty: String) -> String:
	return "%s_%s" % [mode, difficulty]


func get_record(mode: String, difficulty: String) -> int:
	return int(records.get(record_key(mode, difficulty), 0))


# Retourne true si c'est un nouveau record.
func submit_run(mode: String, difficulty: String, score: int) -> bool:
	var key := record_key(mode, difficulty)
	var is_record := score > int(records.get(key, 0))

	if is_record and score > 0:
		records[key] = score
	else:
		is_record = false

	_save()
	return is_record


func start_run() -> void:
	new_this_run.clear()


func event(event_name: String, value: int = 1) -> void:
	match event_name:
		"ko":
			_unlock("first_ko")
		"combo":
			if value >= 5:
				_unlock("combo5")
		"parry":
			counters["parry"] = int(counters.get("parry", 0)) + 1
			if int(counters["parry"]) >= 10:
				_unlock("parry10")
		"guard_break":
			_unlock("guard_break")
		"wave":
			if value >= 5:
				_unlock("wave5")
			if value >= 10:
				_unlock("wave10")
		"flawless":
			_unlock("flawless")
		"drink":
			_unlock("drink")


func unlocked_count() -> int:
	return unlocked.size()


func total_count() -> int:
	return ACHIEVEMENTS.size()


func _unlock(id: String) -> void:
	if unlocked.has(id) or not ACHIEVEMENTS.has(id):
		return

	unlocked[id] = true
	new_this_run.append(String(ACHIEVEMENTS[id]))
	_save()
	GameFeedback.show_message("SUCCES : " + String(ACHIEVEMENTS[id]), 2.2)
	GameAudio.play_sfx("record")


func _load() -> void:
	var config := ConfigFile.new()

	if config.load(SAVE_PATH) != OK:
		return

	for key in config.get_section_keys("records"):
		records[key] = int(config.get_value("records", key, 0))

	for key in config.get_section_keys("counters"):
		counters[key] = int(config.get_value("counters", key, 0))

	for key in config.get_section_keys("unlocked"):
		unlocked[key] = true


func _save() -> void:
	var config := ConfigFile.new()

	for key in records:
		config.set_value("records", key, int(records[key]))

	for key in counters:
		config.set_value("counters", key, int(counters[key]))

	for key in unlocked:
		config.set_value("unlocked", key, true)

	config.save(SAVE_PATH)
