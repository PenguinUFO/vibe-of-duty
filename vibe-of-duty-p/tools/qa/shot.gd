extends Node
## Renders the third-person body to ../shots/<case>_<view>.png: Godot_v4.7.2.exe --path vibe-of-duty-p res://tools/qa/run_tool.tscn -- --tool=shot

const CASES := {  # name -> [local velocity (x right, z back), aim pitch, ads, crouched, on floor]
	"run_f": [Vector3(0, 0, -5.25), 0.0, false, false, true],  # first: the body appears already running
	"idle": [Vector3.ZERO, 0.0, false, false, true],
	"run_r": [Vector3(5.25, 0, 0), 0.0, false, false, true],
	"run_fl": [Vector3(-3.7, 0, -3.7), 0.0, false, false, true],
	"sprint": [Vector3(0, 0, -7.0), 0.0, false, false, true],
	"air": [Vector3(0, 0, -5.25), 0.0, false, false, false],
	"crouch": [Vector3.ZERO, 0.0, false, true, true],
	"crouch_ads": [Vector3(0, 0, -2.5), 0.0, true, true, true],
	"ads_idle": [Vector3.ZERO, 0.0, true, false, true],
	"ads_f": [Vector3(0, 0, -5.25), 0.0, true, false, true],
	"ads_r": [Vector3(5.25, 0, 0), 0.0, true, false, true],
	"ads_b": [Vector3(0, 0, 5.25), 0.0, true, false, true],
	"punch": [Vector3.ZERO, 0.0, false, false, true],  # hoof punch at full reach (PUNCH_PROGRESS)
	"reload_open": [Vector3.ZERO, 0.0, false, false, true],  # reloads at RELOADS progress
	"reload_load": [Vector3.ZERO, 0.0, false, false, true],
	"grenade_wind": [Vector3.ZERO, 0.0, false, false, true],  # the grenade throw at THROWS progress
	"grenade_thrown": [Vector3.ZERO, 0.0, false, false, true],
}
const PUNCH_PROGRESS := 0.27
const RELOADS := {"reload_open": 0.25, "reload_load": 0.34}
const THROWS := {"grenade_wind": 0.43, "grenade_thrown": 0.55}
const VIEWS := {"front": Vector3(1.6, 1.4, -2.6), "side": Vector3(3.0, 1.3, 0.0), "left": Vector3(-1.8, 1.5, -1.8)}


func _ready() -> void:
	var root3d := Node3D.new()
	get_tree().root.add_child(root3d)
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-50, 30, 0)
	root3d.add_child(light)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.5, 0.5, 0.5)
	root3d.add_child(env)
	var vis := PlayerVisual.new()
	root3d.add_child(vis)
	vis.setup(0, "T")
	# SHOT_LOOK=friend|enemy: the team mode's colours (Mannequin.Look); the file names get the look in front.
	var look_name := OS.get_environment("SHOT_LOOK")
	if look_name != "":
		Mannequin.set_rim(Settings.psx_style)
		vis.set_look(Mannequin.Look.FRIEND if look_name == "friend" else Mannequin.Look.ENEMY)
	var weapon := int(OS.get_environment("SHOT_WEAPON")) if OS.has_environment("SHOT_WEAPON") else 0  # WeaponDB index
	# SHOT_MODULES=luger.akimbo.on,...: the weapon with these modules (akimbo: a gun in each hoof).
	var modules := Array(OS.get_environment("SHOT_MODULES").split(",", false))
	var def := WeaponDB.make_def(weapon, modules)
	vis.set_weapon(weapon, def)
	vis.set_akimbo(def.akimbo, false)
	var cam := Camera3D.new()
	cam.fov = 35
	root3d.add_child(cam)
	var dir := ProjectSettings.globalize_path("res://").path_join("../shots")
	DirAccess.make_dir_recursive_absolute(dir)
	var only := OS.get_environment("SHOT_CASES").split(",", false)
	for c in CASES:
		if not only.is_empty() and not only.has(c):
			continue
		vis.set_aim_pitch(CASES[c][1])
		vis.set_ads(CASES[c][2])
		vis.set_crouched(CASES[c][3])
		vis.show_melee(PUNCH_PROGRESS if c == "punch" else -2.0)
		vis.show_reload(RELOADS.get(c, -2.0))
		vis.show_grenade(THROWS.get(c, -2.0))
		for view in VIEWS:
			cam.look_at_from_position(VIEWS[view], Vector3(0, 1.0, 0))
			for i in (6 if c == "run_f" and view == "front" else 25):
				vis.update_motion(1.0 / 60.0, CASES[c][0], CASES[c][4])
				await get_tree().process_frame
			var prefix := look_name + "_" if look_name != "" else ""
			get_tree().root.get_texture().get_image().save_png(dir.path_join("%s%s_%s.png" % [prefix, c, view]))
	get_tree().quit()
