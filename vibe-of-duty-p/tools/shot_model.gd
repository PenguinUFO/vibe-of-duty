extends Node
## Renders a weapon model in side profile (barrel to the left; "_r" cases from the other side) to ../shots/model_<case>.png;
## "_top" / "_bot": from above / below, barrel to the left; "_fp": from behind and above the right shoulder, as in the hands.
## Godot_v4.7.2.exe --path vibe-of-duty-p res://tools/run_tool.tscn -- --tool=shot_model

const CASES := {  # name -> [weapon index, modules, bolt pulled back 0..1, a break-open's reload progress, loading shells]
	"ak": [0, []],
	"ak_kobra": [0, ["ak.sight.kobra"]],
	"ak_kobra_r": [0, ["ak.sight.kobra"]],
	"ak_kobra_f": [0, ["ak.sight.kobra"]],
	"ak_kobra_fp": [0, ["ak.sight.kobra"]],
	"ak_bolt": [0, [], 1.0],
	"ak_bolt_r": [0, [], 1.0],
	"ak_brake": [0, ["ak.muzzle.brake"]],
	"ak_pbs": [0, ["ak.suppressor.on"]],
	"pdw": [1, []],
	"pdw_r": [1, []],
	"pdw_folded": [1, ["pdw.stock.folded"]],
	"pdw_mods": [1, ["pdw.stock.folded"]],
	"pdw_compm": [1, ["pdw.sight.compm"]],
	"luger": [2, []],
	"luger_open": [2, [], 1.0],
	"luger_mods": [2, ["luger.mag.32", "luger.stock.board"]],
	"luger_snail": [2, ["luger.mag.32"]],
	"luger_snail_r": [2, ["luger.mag.32"]],
	"luger_snail_f": [2, ["luger.mag.32"]],
	"luger_snail_b": [2, ["luger.mag.32"]],
	"luger_snail_q": [2, ["luger.mag.32"]],
	"acr": [3, []],
	"acr_r": [3, []],
	"acr_collapsed": [3, ["acr.stock.collapsed"]],
	"acr_collapsed_r": [3, ["acr.stock.collapsed"]],
	"acr_fired_r": [3, [], 1.0],
	"acr_open": [3, [], 1.0],
	"acr_can": [3, ["acr.suppressor.on"]],
	"acr_mods": [3, ["acr.suppressor.on", "acr.stock.collapsed"]],
	"mp7": [4, []],
	"mp7_r": [4, []],
	"mp7_mods": [4, ["mp7.grip.folded", "mp7.suppressor.on", "mp7.sight.compm"]],
	"contender": [5, []],
	"contender_r": [5, []],
	"contender_open": [5, [], 0.0, 0.25],
	"contender_loading": [5, [], 0.0, 0.62],
	"winchester": [6, []],
	"winchester_r": [6, []],
	"winchester_open": [6, [], 0.0, -1.0, true],
	"mk14": [7, []],
	"mk14_r": [7, []],
	"p90": [8, []],
	"p90_r": [8, []],
	"p90_can": [8, ["p90.suppressor.on"]],
	"aug": [9, []],
	"aug_r": [9, []],
	"aug_tactical": [9, ["aug.suppressor.blk", "aug.sight.compm", "aug.grip.off"]],
	"aug_commando": [9, ["aug.barrel.b350", "aug.sight.iron"]],
	"aug_commando_r": [9, ["aug.barrel.b350", "aug.sight.iron"]],
	"aug_folded": [9, ["aug.grip.off", "aug.mag.42"]],
	"aug_a3": [9, ["aug.sight.iron", "aug.suppressor.blk"]],
	"aug_acog": [9, ["aug.sight.acog"]],
	"aug_top": [9, []],
	"aug_bot": [9, []],
	"aug_fp": [9, []],
	"m16": [10, []],
	"m16_r": [10, []],
	"m16_fired_r": [10, [], 1.0],
	"m16_napalm": [10, ["m16.barrel.b368", "m16.suppressor.hel", "m16.stock.collapsed"]],
	"m16_napalm_r": [10, ["m16.barrel.b368", "m16.suppressor.hel", "m16.stock.collapsed"]],
	"m16_653": [10, ["m16.barrel.b368"]],
	"m16_sniper": [10, ["m16.sight.colt"]],
	"m16_sniper_r": [10, ["m16.sight.colt"]],
	"m16_hel": [10, ["m16.suppressor.hel"]],
	"groza": [11, []],
	"groza_r": [11, []],
	"groza_fired_r": [11, [], 1.0],
	"groza_kit": [11, ["groza.suppressor.on"]],
	"groza_grip": [11, ["groza.grip.on", "groza.mag.40"]],
	"groza_po": [11, ["groza.sight.po"]],
	"groza_po_r": [11, ["groza.sight.po", "groza.suppressor.on"]],
	"val": [12, []],
	"val_r": [12, []],
	"val_fired_r": [12, [], 1.0],
	"val_wood_r": [12, ["val.stock.wood", "val.mag.10"]],
	"val_short_r": [12, ["val.barrel.short", "val.mag.30"]],
	"val_po_r": [12, ["val.sight.po"]],
	"val_po": [12, ["val.sight.po"]],
	"val_short_po_r": [12, ["val.barrel.short", "val.stock.wood", "val.sight.po"]],
	"striker": [13, []],
	"striker_r": [13, []],
	"striker_q": [13, []],
	"striker_load_r": [13, [], 0.0, -1.0, true],
	"striker_folded": [13, ["striker.stock.folded"]],
	"striker_bulldog": [13, ["striker.conversion.bulldog"]],
	"striker_bulldog_r": [13, ["striker.conversion.bulldog"]],
	"striker_bulldog_q": [13, ["striker.conversion.bulldog"]],
	"deagle": [14, []],
	"deagle_r": [14, []],
	"deagle_q": [14, []],
	"deagle_top": [14, []],
	"deagle_f": [14, []],
	"deagle_fired_r": [14, [], 1.0],
}


func _ready() -> void:
	var root3d := Node3D.new()
	get_tree().root.add_child(root3d)
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-35, -60, 0)
	root3d.add_child(light)
	var fill := DirectionalLight3D.new()  # from the camera's side: the slab sides' facets (serrations, ports) read
	fill.rotation_degrees = Vector3(-20, -120, 0)
	fill.light_energy = 0.6
	root3d.add_child(fill)
	var behind := DirectionalLight3D.new()  # the other side too: "_r" cases (the gun's right) came out black
	behind.rotation_degrees = Vector3(-25, 120, 0)
	behind.light_energy = 0.5
	root3d.add_child(behind)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.9, 0.9, 0.88)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.6, 0.6, 0.6)
	root3d.add_child(env)
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = float(OS.get_environment("SHOT_SIZE")) if OS.has_environment("SHOT_SIZE") else 0.7  # a close look
	root3d.add_child(cam)
	var view := WeaponView.new()
	root3d.add_child(view)
	var dir := ProjectSettings.globalize_path("res://").path_join("../shots")
	DirAccess.make_dir_recursive_absolute(dir)
	for c in CASES:
		view.set_weapon(CASES[c][0], WeaponDB.make_def(CASES[c][0], CASES[c][1]))
		if OS.has_environment("SHOT_CASE") and not c.begins_with(OS.get_environment("SHOT_CASE")):
			continue
		view.bolt_pull = CASES[c][2] if CASES[c].size() > 2 else 0.0
		view.set_break(CASES[c][3] if CASES[c].size() > 3 else -1.0)
		var loading: bool = CASES[c].size() > 4 and CASES[c][4]
		view.load_blend = 1.0 if loading else 0.0  # a lever action held open, a shell at its top
		view.set_shell(0.5 if loading else -1.0, Vector3.ZERO if loading else Vector3.INF)
		# The barrel points to -Z: seen from -X it is on the left of the picture.
		# "_r" cases: seen from the gun's right (+X here), the barrel on the right, as most photos.
		var side := 2.0 if c.ends_with("_r") else -2.0
		cam.look_at_from_position(Vector3(side, 0.0, -0.1), Vector3(0.0, 0.0, -0.1))
		if c.ends_with("_q"):  # three quarters from the front right, as the owner's photo
			cam.look_at_from_position(Vector3(1.4, 0.2, -1.4), Vector3(0.0, -0.1, -0.1))
		if c.ends_with("_f") or c.ends_with("_b"):  # "_f": from the muzzle; "_b": from the shooter
			cam.look_at_from_position(Vector3(0.0, 0.0, -2.0 if c.ends_with("_f") else 2.0), Vector3.ZERO)
		if c.ends_with("_top") or c.ends_with("_bot"):
			var y := 2.0 if c.ends_with("_top") else -2.0
			cam.look_at_from_position(Vector3(0.0, y, -0.1), Vector3(0.0, 0.0, -0.1), Vector3(-signf(y), 0.0, 0.0))
		if c.ends_with("_fp"):
			cam.look_at_from_position(Vector3(0.9, 0.9, 1.5), Vector3(0.0, -0.02, -0.1))
		await get_tree().process_frame
		await get_tree().process_frame
		get_tree().root.get_texture().get_image().save_png(dir.path_join("model_%s.png" % c))
	get_tree().quit()
