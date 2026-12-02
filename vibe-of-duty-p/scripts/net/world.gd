class_name NetWorld
extends Node
## Per-level network layer: spawns/despawns players, runs the server snapshot broadcast, applies
## damage / deaths / respawns (server authority), keeps the lag-compensation history and returns
## everyone to the menu on disconnect.
##
## Flow: client loads the level -> sends _client_ready -> server spawns the player, tells the new
## client about everyone already present and tells everyone else about the newcomer.
## Server -> clients: snapshots (unreliable, SNAPSHOT_INTERVAL ticks apart), events (reliable).
## Client -> server: PlayerCmd packets (see Player.submit_cmds).

const PLAYER_SCENE := preload("res://prefabs/player/player.tscn")
const SNAPSHOT_INTERVAL := 1  # physics ticks between snapshots (60 Hz: others can be drawn only ~30 ms behind)
const SNAPSHOT_PLAYERS := 4   # players a snapshot packet: 8 in one are over the MTU (1454 of 1392 bytes)
const VIEW_TICK_STALE := 0.5  # s: a shown pose this far behind the freshest one is a frozen one (get_view_tick)
const VIEW_TICK_CHEST := 1.0  # m above the feet: the point of a player the line of aim is measured to (get_view_tick)
const KILL_HEIGHT := -20.0
const PHYSICS_PRIORITY := 100  # after every Player's step of the tick, wherever World is in the level's tree

## Below this height (Gravity.height: y, on the ring station how far in from the rim) a living player dies (fell off
## the map). Maps may raise it: on the train the ground beside the track is deadly (it rushes past at 80 km/h).
@export var kill_height := KILL_HEIGHT
const RESPAWN_DELAY := 3.0
const SPAWN_PROTECTION_TICKS := 120
const HEAD_DAMAGE_MULT := 1.15
const NAME_MAX := 24  # characters, like the main menu's name field
const OINK_COOLDOWN := 0.8  # s between two oinks (F) of one player
const FART_CHANCE := 0.25   # share of oinks (F) that come out as a fart
const SUMMARY_QUIT_DELAY := 5.0  # s between the --summary line and quitting
const TOUGHNESS_SEND_INTERVAL := 0.25  # s; kid mode sliders dragged mid-match are sent at most this often
const STAR_HOLD := 5.0         # s the top of the table must hold before the broadcast switches to them

var players: Dictionary = {}  # peer_id -> Player
var server_tick := 0          # server: number of physics ticks simulated so far
var lag_comp := LagComp.new()
var lag_comp_enabled := true

var _ready_peers: Array[int] = []  # server: peers whose level has finished loading
var _last_oink := {}               # server: peer_id -> time (s) of their last oink
var _clock_offset := INF           # client: server time minus this machine's clock (s), smoothed (shared_time)
var hud: GameHud
var kill_cam: KillCam
var pause_menu: PauseMenu
var ammo_bags: AmmoBags
var grenades: Grenades
var _log_timer := 0.0
var _started_at := 0.0  # s (ticks clock) when this level started (--summary)
var _toughness_sent := Vector3.ZERO  # local player: Settings.toughness() last sent to the server
var _toughness_timer := 0.0
var _stats: MatchStats              # server: balance statistics of this run (null: not recorded)
var _random := RandomWeapons.new()  # server: the next weapon of each player in the "Бойня рандом" mode
var on_air_id := 0        # the broadcast star (Docs/LEVEL_GIGACHURCH.md, "Эфир"): peer id, 0 - off air
var _star_top := 0        # server: the id currently holding the top of the table
var _star_hold := 0.0     # server: how long it has held it (STAR_HOLD before the show switches)

@onready var _players_root: Node = $"../Players"
@onready var _spawns: Array[Node] = $"../SpawnPoints".get_children()
@onready var _scenery := get_node_or_null("../Scenery") as TrainScenery  # the train map: its tunnels sweep the roofs


func _ready() -> void:
	process_physics_priority = PHYSICS_PRIORITY
	lag_comp_enabled = Game.lag_comp_enabled
	_started_at = Time.get_ticks_msec() / 1000.0
	Game.stats.clear()
	Game.reset_match()
	ammo_bags = AmmoBags.new()
	ammo_bags.name = "AmmoBags"  # the same path on every peer (its RPCs)
	ammo_bags.world = self
	add_child(ammo_bags)
	grenades = Grenades.new()
	grenades.name = "Grenades"  # the same path on every peer (its RPCs)
	grenades.world = self
	add_child(grenades)
	if not Game.dedicated:
		hud = GameHud.new()
		hud.world = self
		add_child(hud)
		pause_menu = PauseMenu.new()
		pause_menu.world = self
		add_child(pause_menu)
		if not Game.unwatched:
			kill_cam = KillCam.new()
			kill_cam.world = self
			add_child(kill_cam)
		var picker := BuildPicker.new()
		picker.world = self
		add_child(picker)
		Audio.stop_music()  # no soundtrack in a match (owner, 2026-10-31); music wavs removed from the project (owner, 2026-12-02)
		# Load everything the first shot / first opponent would otherwise load mid-match (a hitch).
		WeaponDB.preload_scenes()
		PlayerVisual.preload_scenes()
	Settings.graphics_changed.connect(_apply_sun)
	_apply_sun()
	Net.peer_left.connect(_on_peer_left)
	Net.disconnected.connect(_on_disconnected)
	_toughness_sent = Settings.toughness()
	if multiplayer.is_server():
		if Game.record_stats and not Game.training:
			_stats = MatchStats.new()
			_stats.open()
			_stats.match_started(players)
		if not Game.dedicated:
			_server_add_player(1, _unique_name(Settings.player_name), Settings.player_uid, _toughness_sent,
					Settings.current_build())
	else:
		_client_ready.rpc_id(1, Settings.player_name, Settings.player_uid, _toughness_sent, Settings.current_build())


func _exit_tree() -> void:
	if _stats != null:
		_stats.close()


## Gives the level's sun the shadow settings of the current graphics quality, and the level the PSX style's mood
## (or its own light, with the style off).
func _apply_sun() -> void:
	var sun := get_node_or_null("../Sun") as DirectionalLight3D
	if sun:
		Settings.apply_sun(sun)
	var world_env := get_node_or_null("../WorldEnvironment") as WorldEnvironment
	Mood.apply(get_parent(), world_env.environment if world_env else null, sun, Settings.psx_style)


func _physics_process(delta: float) -> void:
	if not multiplayer.has_multiplayer_peer() or not multiplayer.is_server():
		return
	_server_match_clock(delta)
	# Runs after every Player has stepped this tick (PHYSICS_PRIORITY).
	server_tick += 1
	for id in players.keys():
		var player: Player = players[id]
		player.spawn_protect = maxi(player.spawn_protect - 1, 0)
		player.server_regen(delta)
		if player.alive and Gravity.height(player.global_position) < kill_height:  # y; on the ring: out past the rim
			_server_suicide(player, "fall")
		elif player.alive and _scenery and _scenery.hits_vault(player.global_position,
				Player.CROUCH_HEIGHT if player.is_crouched else Player.STAND_HEIGHT):
			_server_suicide(player, "tunnel")  # the train's tunnel swept them off a roof
	ammo_bags.server_tick(delta)
	_server_pick_star(delta)
	if _stats != null:
		_stats.tick(players)
	lag_comp.record(server_tick, players)
	if server_tick % SNAPSHOT_INTERVAL == 0:
		_broadcast_snapshot()


func _process(_delta: float) -> void:
	_send_toughness(_delta)
	if Game.summary_time > 0.0 and Time.get_ticks_msec() / 1000.0 - _started_at >= Game.summary_time:
		Game.summary_time = 0.0
		_print_summary()
		# Quit a little later, so a server still has its clients' scores when they print theirs (and vice versa).
		get_tree().create_timer(SUMMARY_QUIT_DELAY).timeout.connect(get_tree().quit)
	if not Game.net_log:
		return
	_log_timer += _delta
	if _log_timer < 1.0:
		return
	_log_timer = 0.0
	var parts: PackedStringArray = []
	for id in players:
		var p: Player = players[id]
		parts.append("%d(%s)=(%.1f, %.1f, %.1f) hp=%d %s srv_shots=%d srv_hits=%d heads=%d" % [id, Player.Mode.keys()[p.control],
				p.global_position.x, p.global_position.y, p.global_position.z, p.health, p.debug_weapon_string(),
				p.shots_total, p.hits_total, p.head_hits_total])
	var role := "SERVER" if multiplayer.is_server() else "CLIENT %d" % multiplayer.get_unique_id()
	var scores := " scores=%s" % str(Game.scores) if multiplayer.is_server() else ""
	print("[%s] t=%.1f state=%d left=%.0f %s%s" % [role, Time.get_ticks_msec() / 1000.0, Game.state,
			Game.time_left if Game.state == Game.State.PLAYING else Game.intermission_left, " ".join(parts), scores])


## --summary=S: one line with this machine's results for automated tests, instead of reading the --netlog stream.
## Per player: kills/deaths; on the server their shots, hits, headshots, vaults, filled command gaps and dropped
## commands; on a client its own reconciliations, round trip and last prediction error. Then the test counters.
func _print_summary() -> void:
	var is_server := multiplayer.has_multiplayer_peer() and multiplayer.is_server()
	var role := "TRAINING" if Game.training else ("SERVER" if is_server else "CLIENT")
	var parts: PackedStringArray = []
	for id in players:
		var p: Player = players[id]
		var score: Dictionary = Game.scores.get(id, {"kills": 0, "deaths": 0})
		var line := "%s%s %d/%d %s" % [p.player_name, "*" if p.is_local else "", score["kills"], score["deaths"],
				p.weapons.current().id]
		if p.team >= 0:
			line += " team=%d" % p.team
		if is_server:
			line += " shots=%d hits=%d head=%d vaults=%d gaps=%d dropped=%d" % [p.shots_total, p.hits_total,
					p.head_hits_total, p.mantle_count, p.gaps_filled, p.cmds_dropped]
		elif p.is_local:
			line += " recon=%d rtt=%dms err=%.2fm" % [p.recon_count, p.rtt_ms, p.last_error]
		parts.append(line)
	var teams := " teams=%d:%d" % [Game.team_scores[0], Game.team_scores[1]] if Game.teams else ""
	print("[SUMMARY %s] t=%.0fs map=%s state=%s%s | %s | %s" % [role, Time.get_ticks_msec() / 1000.0 - _started_at,
			Game.map_scene.get_file().get_basename(), Game.State.keys()[Game.state], teams, " | ".join(parts),
			str(Game.stats)])


## The server's clock: seconds of server ticks since the level started there, the same on every machine to within
## the network delay (a few ms on a LAN) and smooth at any frame rate. For shared cosmetics that must look the same
## for everybody (the train's scenery and tunnels). Clients estimate it from the snapshots' ticks; before the first
## snapshot it is this machine's own clock.
func shared_time() -> float:
	var now := Time.get_ticks_usec() / 1e6
	var rate := float(Engine.physics_ticks_per_second)
	if multiplayer.has_multiplayer_peer() and multiplayer.is_server():
		return (server_tick + Engine.get_physics_interpolation_fraction()) / rate
	return now + _clock_offset if is_finite(_clock_offset) else now


## Client: follows the server clock from a snapshot's tick. Averaged slowly so the jitter of arrivals does not show;
## a big jump (a stall, the first snapshot) is taken at once.
func _sync_clock(tick: int) -> void:
	var sample := tick / float(Engine.physics_ticks_per_second) - Time.get_ticks_usec() / 1e6
	if not is_finite(_clock_offset) or absf(sample - _clock_offset) > 0.5:
		_clock_offset = sample
	else:
		_clock_offset += (sample - _clock_offset) * 0.02


## The server tick the local player sees the others at (they are drawn slightly in the past, Player._buffered_pose):
## that of the living one nearest to the line of aim (from `eye` along `dir`, world) - each is drawn with a delay of
## their own (their jitter), and the one aimed at is the one the shot is about. Sent with every command so the server
## can rewind targets to what was on screen; 0 when nobody else is shown (shots are then judged against live
## positions). A dead player's (or one whose poses stopped) shown_tick freezes: ticks more than VIEW_TICK_STALE behind
## the freshest are left out (playtest 2026-11-02: hits judged 1 s in the past).
func get_view_tick(eye: Vector3, dir: Vector3) -> float:
	var freshest := 0.0
	for id in players:
		var p: Player = players[id]
		if p.control != Player.Mode.LOCAL and p.alive:
			freshest = maxf(freshest, p.shown_tick)
	var best := 0.0
	var best_dot := -INF
	for id in players:
		var p: Player = players[id]
		if p.control == Player.Mode.LOCAL or not p.alive or p.shown_tick <= 0.0 \
				or p.shown_tick < freshest - VIEW_TICK_STALE * Engine.physics_ticks_per_second:
			continue
		var to := p.global_position + p.body_up() * VIEW_TICK_CHEST - eye
		var dot := dir.dot(to.normalized())
		if dot > best_dot:
			best_dot = dot
			best = p.shown_tick
	return best


# --- Server --------------------------------------------------------------------------------------

@rpc("any_peer", "reliable")
func _client_ready(player_name: String, uid: String, toughness: Vector3, build: Array) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if players.has(id):
		_server_remove_player(id)  # their level loaded once more: they have nobody in it, start them over
	_server_add_player(id, _unique_name(player_name), uid.strip_edges().left(64), Player.clamp_toughness(toughness),
			PartDB.sanitize(build))


## Local player: picked another build (BuildPicker after death or between matches, BuildMenu in the pause menu). It
## is played from the next respawn on, on a training map at once; the server checks it (PartDB.sanitize).
func send_build(build: Array) -> void:
	if not multiplayer.has_multiplayer_peer():
		return
	if multiplayer.is_server():
		_server_want_build(1, build)
	else:
		_request_build.rpc_id(1, build)


@rpc("any_peer", "reliable")
func _request_build(build: Array) -> void:
	if multiplayer.is_server():
		_server_want_build(multiplayer.get_remote_sender_id(), build)


func _server_want_build(id: int, build: Array) -> void:
	if not players.has(id):
		return
	var player: Player = players[id]
	var was := player.wanted_build
	player.wanted_build = PartDB.sanitize(build)
	if _stats != null and player.wanted_build != was:
		_stats.build_changed(player, was)
	if Game.training and player.alive and player.wanted_build != player.build:
		# Training: no one to wait for - a new life with it where they stand, looking where they looked.
		var pitch := player.look_pitch
		var xform := Transform3D(Gravity.frame(player.global_position) * Basis(Vector3.UP, player.look_yaw),
				player.global_position)
		_apply_respawn(id, xform, player.wanted_build, server_tick)
		for peer in _ready_peers:
			_player_respawned.rpc_id(peer, id, xform, player.wanted_build, server_tick)
		player.look_pitch = pitch


## Local player: kid mode settings changed (KidPanel, even mid-match) -> the server, which applies and relays them.
func _send_toughness(delta: float) -> void:
	_toughness_timer -= delta
	if Game.dedicated or not multiplayer.has_multiplayer_peer() or _toughness_timer > 0.0:
		return
	var t := Settings.toughness()
	if t == _toughness_sent:
		return
	_toughness_sent = t
	_toughness_timer = TOUGHNESS_SEND_INTERVAL
	if multiplayer.is_server():
		_server_set_toughness(1, t)
	else:
		_request_toughness.rpc_id(1, t)


@rpc("any_peer", "reliable")
func _request_toughness(t: Vector3) -> void:
	if multiplayer.is_server():
		_server_set_toughness(multiplayer.get_remote_sender_id(), t)


func _server_set_toughness(id: int, t: Vector3) -> void:
	if not players.has(id):
		return
	t = Player.clamp_toughness(t)
	(players[id] as Player).set_toughness(t)
	for peer in _ready_peers:
		_player_toughness.rpc_id(peer, id, t)


## Server: the name a joining player gets (unique_name among those here).
func _unique_name(wanted: String) -> String:
	var names: Array = []
	for other_id in players:
		names.append((players[other_id] as Player).player_name)
	return unique_name(wanted, names)


## The name as sent, or with "_2", "_3"... when one of `names` already is it (any letter case), shortened to fit the
## 24 characters of the name field. Also the lobby's (Lobby).
static func unique_name(wanted: String, names: Array) -> String:
	var base := wanted.strip_edges().left(NAME_MAX)
	if base == "":
		base = "Игрок"
	var taken := {}
	for other_name in names:
		taken[str(other_name).to_lower()] = true
	if not taken.has(base.to_lower()):
		return base
	var n := 2
	while true:
		var suffix := "_%d" % n
		var candidate := base.left(NAME_MAX - suffix.length()) + suffix
		if not taken.has(candidate.to_lower()):
			return candidate
		n += 1
	return base


func _server_add_player(id: int, player_name: String, uid: String, toughness: Vector3, build: Array) -> void:
	if Game.net_log:
		print("[SERVER] player %d joined as %s" % [id, player_name])
	if random_weapons_on():
		build = _random.next_build(id)
	var team := server_join_team(Net.is_bot(id), id)
	if team >= 0:
		Lobby.teams[id] = team  # the next lobby starts from the teams as played
	var spot := _pick_spawn(-1, team)
	var xform: Transform3D = spot["xform"]
	# Tell the newcomer about everyone already here (their current position), then add the newcomer.
	if id != 1:
		for other_id in players:
			var other: Player = players[other_id]
			_spawn_player.rpc_id(id, other_id, other.player_name, other.global_transform,
					Vector3(other.base_max_health, other.base_regen_delay, other.back_damage), other.build, other.team)
	_spawn_player(id, player_name, xform, toughness, build, team)
	(players[id] as Player).player_uid = uid
	Game.ensure_player(id)
	for peer in _ready_peers:
		_spawn_player.rpc_id(peer, id, player_name, xform, toughness, build, team)
	if id != 1:
		_spawn_player.rpc_id(id, id, player_name, xform, toughness, build, team)
		_ready_peers.append(id)
		ammo_bags.server_send_all(id)
		_sync_scores.rpc_id(id, Game.scores, Game.team_scores)
		_sync_on_air.rpc_id(id, on_air_id)
		_sync_match.rpc_id(id, Game.state, Game.time_left, Game.intermission_left, Game.winners)
	if _stats != null:
		_stats.joined(players[id])
		_stats.spawned(players[id], spot)
	_broadcast_scores()


## Server, team mode (Game.teams): the team a newcomer takes (-1: no teams). A human - the team with fewer humans; a
## bot (`bot`, BotLauncher's) - the smaller team; a tie - the smaller team, then the one with fewer bots, then any. So
## the humans are dealt out evenly and the bots fill both teams up, whatever the order they load the level in.
## `newcomer`: their peer id - whoever has a team from the lobby (Lobby.teams: dealt there, moved by the host) keeps it.
func server_join_team(bot: bool, newcomer := 0) -> int:
	if not Game.teams or Game.training:
		return -1
	if Lobby.teams.has(newcomer):
		return clampi(Lobby.teams[newcomer], 0, 1)
	var size := [0, 0]
	var humans := [0, 0]
	for id in players:
		var team: int = (players[id] as Player).team
		if team >= 0:
			size[team] += 1
			humans[team] += 0 if Net.is_bot(id) else 1
	if not bot and humans[0] != humans[1]:
		return 0 if humans[0] < humans[1] else 1
	if size[0] != size[1]:
		return 0 if size[0] < size[1] else 1
	if humans[0] != humans[1]:
		return 0 if humans[0] > humans[1] else 1  # as many in both: the bot goes where the bots are fewer
	return randi() % 2


## How the local player sees player `id` (Mannequin.Look): a teammate, an enemy, or plain (no teams, no local player).
func look_of(id: int) -> Mannequin.Look:
	var me: Player = players.get(multiplayer.get_unique_id()) if multiplayer.has_multiplayer_peer() else null
	var other: Player = players.get(id)
	if me == null or other == null or me.team < 0 or other.team < 0:
		return Mannequin.Look.PLAIN
	return Mannequin.Look.FRIEND if other.team == me.team else Mannequin.Look.ENEMY


## Team mode: every body in its colours for this machine's player - teammates blue, enemies red (owner, 2026-11-10).
func _refresh_looks() -> void:
	if Game.dedicated:
		return
	for id in players:
		(players[id] as Player).set_look(look_of(id))


## The "Бойня рандом" mode (Game.random_weapons): lives get RandomWeapons' builds, not the players' own.
func random_weapons_on() -> bool:
	return Game.random_weapons and not Game.training


func _on_peer_left(id: int) -> void:
	if not multiplayer.is_server():
		return
	_server_remove_player(id)
	_random.forget(id)
	_last_oink.erase(id)
	Game.scores.erase(id)
	_broadcast_scores()


## Server: takes a player out of the level on every machine (they left, or their level is loading again).
func _server_remove_player(id: int) -> void:
	_ready_peers.erase(id)
	lag_comp.forget(id)
	if _stats != null and players.has(id):
		_stats.left(players[id])
	_despawn_player(id)
	for peer in _ready_peers:
		_despawn_player.rpc_id(peer, id)


func _broadcast_snapshot() -> void:
	if _ready_peers.is_empty():
		return
	# Everybody's short state; each client gets its own player's full one in its place (Player.get_net_state).
	var ids := players.keys()
	var short: Array = []
	for id in ids:
		short.append((players[id] as Player).get_net_state(false))
	for peer in _ready_peers:
		var states := short
		var own := ids.find(peer)
		if own >= 0:
			states = short.duplicate()
			states[own] = (players[peer] as Player).get_net_state(true)
		for from in range(0, states.size(), SNAPSHOT_PLAYERS):
			var part := states.slice(from, from + SNAPSHOT_PLAYERS)
			if Game.sim_lag_ms > 0:
				_send_snapshot_delayed(peer, server_tick, part)
			else:
				_receive_snapshot.rpc_id(peer, server_tick, part)


func _send_snapshot_delayed(peer: int, tick: int, states: Array) -> void:
	await get_tree().create_timer(Game.sim_lag_ms / 1000.0).timeout
	if multiplayer.has_multiplayer_peer() and peer in _ready_peers:
		_receive_snapshot.rpc_id(peer, tick, states)


## Spawn point: first out of sight of living players (eye to eye through the world), then farthest from them by
## straight line; of the two best, one at random - the second only if it is seen by as few. Returns {xform, pt (index
## in SpawnPoints, -1: --test-spawn), near (m to the nearest living player, INF: none), seen (players that see it)}.
## Team mode (`team` >= 0): only enemies count; equally good points - the one farther from the teammates.
func _pick_spawn(exclude_id: int, team := -1) -> Dictionary:
	if Game.test_spawn != Vector3.INF:
		return {"xform": Transform3D(Gravity.frame(Game.test_spawn), Game.test_spawn), "pt": -1, "near": INF, "seen": 0}
	var space := get_viewport().find_world_3d().direct_space_state
	var scored: Array = []
	for i in _spawns.size():
		var spawn: Node3D = _spawns[i]
		var eye := spawn.global_position + spawn.global_basis.y * Player.STAND_EYE
		var nearest := INF
		var ally := INF
		var seen := 0
		for id in players:
			var other: Player = players[id]
			if id == exclude_id or not other.alive:
				continue
			if team >= 0 and other.team == team:
				ally = minf(ally, other.global_position.distance_to(spawn.global_position))
				continue
			nearest = minf(nearest, other.global_position.distance_to(spawn.global_position))
			var other_eye := other.global_position + other.body_up() * (Player.CROUCH_EYE if other.is_crouched
					else Player.STAND_EYE)
			if space.intersect_ray(PhysicsRayQueryParameters3D.create(eye, other_eye, Layers.WORLD)).is_empty():
				seen += 1
		scored.append({"xform": spawn.global_transform, "pt": i, "near": nearest, "seen": seen, "ally": ally})
	if scored.is_empty():
		return {"xform": Transform3D.IDENTITY, "pt": -1, "near": INF, "seen": 0, "ally": 0}
	scored.sort_custom(func(a, b):
		if a["seen"] != b["seen"]:
			return a["seen"] < b["seen"]
		if a["near"] != b["near"]:
			return a["near"] > b["near"]
		return a["ally"] > b["ally"])
	var choices := 2 if scored.size() > 1 and scored[1]["seen"] == scored[0]["seen"] else 1
	return scored[randi() % choices]


## Server: apply a shooter's damage to a victim (called by Player after a shot is judged). `from`: where it came from
## (world) when not from the attacker (a grenade).
func server_apply_damage(attacker: Player, victim: Player, amount: float, head: bool, weapon: int,
		from := Vector3.INF) -> void:
	if not victim.alive or victim.spawn_protect > 0 or attacker == victim:
		return
	if attacker.is_teammate(victim) and not Game.friendly_fire():
		return
	var hp_before := victim.health
	var block := attacker.weapons.def_at(weapon).regen_block if weapon >= 0 else 0.0
	if from == Vector3.INF:
		from = attacker.global_position + attacker.body_up() * Player.STAND_EYE  # for the victim's damage direction arc
	var killed := victim.server_damage(amount * victim.damage_mult_from(from), block)
	victim.last_attacker = attacker.peer_id
	victim.last_hit_ms = Time.get_ticks_msec()
	if _stats != null:
		_stats.damaged(attacker, victim, hp_before, head, weapon)
	if attacker.control == Player.Mode.LOCAL:
		attacker.on_hit_confirmed(killed, head)  # the host is the shooter
	elif attacker.peer_id in _ready_peers:
		_hit_confirm.rpc_id(attacker.peer_id, killed, head)
	if victim.control == Player.Mode.LOCAL:
		victim.on_damaged_from(from)  # the host is the victim
	elif victim.peer_id in _ready_peers:
		_damaged_from.rpc_id(victim.peer_id, from)
	if killed:
		_server_kill(attacker, victim, weapon, head)


## Server: a grenade's blast at `pos` hurts `victim` - its shooter too (owner, 2026-11-02: full damage; dying of it is
## a suicide, -1).
func server_apply_blast(attacker: Player, victim: Player, amount: float, pos: Vector3) -> void:
	if victim != attacker:
		server_apply_damage(attacker, victim, amount, false, WeaponSim.GRENADE, pos)
		return
	if not victim.alive or victim.spawn_protect > 0:
		return
	var hp_before := victim.health
	var killed := victim.server_damage(amount)
	if _stats != null:
		_stats.hurt_self(victim, hp_before, "grenade")
	if victim.control == Player.Mode.LOCAL:
		victim.on_damaged_from(pos)
	elif victim.peer_id in _ready_peers:
		_damaged_from.rpc_id(victim.peer_id, pos)
	if killed:
		_server_kill(victim, victim, WeaponSim.GRENADE, false, "grenade")


## Server: the map killed `player`. `cause` (for MatchStats): "fall" (off the map), "tunnel" (the train's tunnel swept
## them off a roof), "crushed" (moving cargo, the crane bridge); the pig statue passes "statue" to _server_kill.
func _server_suicide(player: Player, cause: String) -> void:
	player.server_damage(9999.0)
	_server_kill(player, player, -1, false, cause)


func _server_kill(killer: Player, victim: Player, weapon: int, head: bool, cause := "") -> void:
	Game.add_kill(killer.peer_id, victim.peer_id, killer.team, killer.is_teammate(victim))
	if _stats != null:
		_stats.killed(killer, victim, weapon, head, cause)
	_broadcast_scores()
	if killer != victim:
		ammo_bags.server_drop(victim.global_position)  # not for falling off the map
	_apply_death(victim.peer_id, killer.peer_id, weapon, head, RESPAWN_DELAY)
	for peer in _ready_peers:
		_player_died.rpc_id(peer, victim.peer_id, killer.peer_id, weapon, head, RESPAWN_DELAY)
	var victim_id := victim.peer_id
	var world_ref: WeakRef = weakref(self)  # weak: the lobby may change the scene before the timer fires
	get_tree().create_timer(RESPAWN_DELAY).timeout.connect(func() -> void:
		if world_ref.get_ref() != null:
			(world_ref.get_ref() as NetWorld)._server_respawn(victim_id, false))
	if Game.state == Game.State.PLAYING and Game.top_kills() >= Game.score_limit:
		_server_end_match("score limit")


## Server: respawns a player. `force` also resets a living player (new match); otherwise only the dead are
## respawned, and not between matches (the next match respawns everybody).
func _server_respawn(id: int, force: bool) -> void:
	if not players.has(id):
		return
	var player: Player = players[id]
	if not force and (player.alive or Game.is_frozen()):
		return
	var spot := _pick_spawn(id, player.team)
	var xform: Transform3D = spot["xform"]
	player.spawn_protect = SPAWN_PROTECTION_TICKS
	player.alive = true
	lag_comp.clear(id)
	var build := _random.next_build(id) if random_weapons_on() else player.wanted_build
	_apply_respawn(id, xform, build, server_tick)
	for peer in _ready_peers:
		_player_respawned.rpc_id(peer, id, xform, build, server_tick)
	if _stats != null:
		_stats.spawned(player, spot)


# --- Match flow (server) ----------------------------------------------------------------------------

func _server_match_clock(delta: float) -> void:
	if Game.state == Game.State.PLAYING:
		Game.time_left = maxf(Game.time_left - delta, 0.0)
		if Game.time_left <= 0.0:
			_server_end_match("time limit")
	elif Game.state == Game.State.ENDED:
		Game.intermission_left = maxf(Game.intermission_left - delta, 0.0)
		if Game.intermission_left <= 0.0:
			if Lobby.enabled():
				_server_to_lobby()
			else:
				_server_start_match()
	if server_tick % 60 == 0:
		_broadcast_match()  # once a second: clients count down locally in between


func _server_end_match(reason: String) -> void:
	Game.end_match()
	if Game.teams:  # the winning team's players; a draw - nobody
		var best := Game.leading_team()
		Game.winners = players.keys().filter(func(id: int) -> bool: return (players[id] as Player).team == best)
	if _stats != null:
		_stats.match_ended(players, reason)
	Audio.play("match_end")
	if Game.net_log:
		print("[MATCH] ended (%s) winners=%s scores=%s" % [reason, str(Game.winners), str(Game.scores)])
	_broadcast_match()
	_apply_match_state()


## Server: the intermission is over - everybody to the lobby to vote for the next map (Lobby); this level is left.
func _server_to_lobby() -> void:
	if Game.state != Game.State.ENDED:
		return
	var names := {}
	for id in players:
		names[id] = (players[id] as Player).player_name
	Lobby.server_open_vote(names)


func _server_start_match() -> void:
	Game.reset_match()
	on_air_id = 0
	_star_top = 0
	_star_hold = 0.0
	ammo_bags.server_clear()
	if _stats != null:
		_stats.match_started(players)
	Audio.play("match_start")
	for id in players.keys():
		Game.ensure_player(id)
	if Game.net_log:
		print("[MATCH] started")
	_broadcast_scores()
	_broadcast_match()
	_apply_match_state()
	for id in players.keys():
		_server_respawn(id, true)


func _broadcast_scores() -> void:
	for peer in _ready_peers:
		_sync_scores.rpc_id(peer, Game.scores, Game.team_scores)
	_apply_match_state()


## Server: the broadcast star (the gigachurch's OnAir, Docs/LEVEL_GIGACHURCH.md, "Эфир") - the top of the
## table, score then kills as the scoreboard sorts, on air from the first kill (a score below 1 is nobody's).
## A newcomer to the top holds it STAR_HOLD s before the show switches: the cameras do not twitch between two
## duellists trading the lead. The star keeps the show while dead (respawn is part of the broadcast); it ends
## when the star leaves or nobody holds a positive score. Bots ignore the broadcast: only OnAir's cosmetics
## read it, so the bot tests' landmarks stay put.
func _server_pick_star(delta: float) -> void:
	var top := 0
	var top_key := Vector2i.ZERO
	for id in Game.scores.keys():
		if not players.has(id):
			continue
		var s: Dictionary = Game.scores[id]
		var key := Vector2i(int(s.get("kills", 0)) - int(s.get("deaths", 0)), int(s.get("kills", 0)))
		if key.x < 1:
			continue
		if top == 0 or key > top_key:
			top = id
			top_key = key
	if top == _star_top:
		_star_hold += delta
	else:
		_star_top = top
		_star_hold = 0.0
	if _star_hold < STAR_HOLD or on_air_id == _star_top:
		return
	on_air_id = _star_top
	for peer in _ready_peers:
		_sync_on_air.rpc_id(peer, on_air_id)


func _broadcast_match() -> void:
	for peer in _ready_peers:
		_sync_match.rpc_id(peer, Game.state, Game.time_left, Game.intermission_left, Game.winners)


## Lets the HUD on this machine (host or client) know that scores/state changed.
func _apply_match_state() -> void:
	if hud:
		hud.refresh()


# --- Client (also called locally on the server) ---------------------------------------------------

@rpc("authority", "reliable")
func _spawn_player(id: int, player_name: String, xform: Transform3D, toughness: Vector3, build: Array,
		team: int) -> void:
	if players.has(id):
		return
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = str(id)
	player.peer_id = id
	player.player_name = player_name
	player.team = clampi(team, -1, 1)
	player.set_build(build)
	player.wanted_build = player.build
	player.set_toughness(toughness)
	player.health = player.max_health
	player.world = self
	if id == multiplayer.get_unique_id():
		player.control = Player.Mode.LOCAL
	elif multiplayer.is_server():
		player.control = Player.Mode.REMOTE_SERVER
	else:
		player.control = Player.Mode.PUPPET
	_players_root.add_child(player)
	player.teleport(xform)
	if kill_cam != null and kill_cam.is_playing():
		player.set_kill_cam(true)
	players[id] = player
	if team >= 0:
		_refresh_looks()  # this one's, and everybody's when it is this machine's player (their team is known now)
	if multiplayer.is_server():
		player.server_shot.connect(_on_server_shot)
		player.server_melee.connect(_on_server_melee)
		player.server_punch.connect(_on_server_punch)


## Server: relay a shot to everyone except the shooter, who already showed it (prediction).
func _on_server_shot(shooter: Player, weapon: int, origin: Vector3, ends: PackedVector3Array, hits: Array,
		left: bool) -> void:
	if _stats != null:
		_stats.shot(shooter, weapon, hits)
		_stats.near_misses(shooter, origin, ends, hits)
	for peer in _ready_peers:
		if peer != shooter.peer_id:
			_remote_shot.rpc_id(peer, shooter.peer_id, weapon, origin, ends, left)
	if not Game.dedicated and shooter.control != Player.Mode.LOCAL:
		shooter.show_remote_shot(weapon, origin, ends, left)  # the host machine sees clients' shots too


@rpc("authority", "unreliable")
func _remote_shot(shooter_id: int, weapon: int, origin: Vector3, ends: PackedVector3Array, left: bool) -> void:
	if players.has(shooter_id) and shooter_id != multiplayer.get_unique_id():
		(players[shooter_id] as Player).show_remote_shot(weapon, origin, ends, left)


func _on_server_punch(puncher: Player, hit: Dictionary) -> void:
	if _stats != null:
		_stats.punch(puncher, hit)


## Server: relay a punch that landed to everyone except the puncher, who already showed it (prediction).
func _on_server_melee(puncher: Player, pos: Vector3) -> void:
	for peer in _ready_peers:
		if peer != puncher.peer_id:
			_remote_melee.rpc_id(peer, puncher.peer_id, pos)
	if not Game.dedicated and puncher.control != Player.Mode.LOCAL:
		puncher.show_remote_melee(pos)


@rpc("authority", "unreliable")
func _remote_melee(puncher_id: int, pos: Vector3) -> void:
	if players.has(puncher_id) and puncher_id != multiplayer.get_unique_id():
		(players[puncher_id] as Player).show_remote_melee(pos)


## Client -> server: the sender pressed F (oink).
@rpc("any_peer", "reliable")
func request_oink(fart: bool) -> void:
	if multiplayer.is_server():
		server_oink(multiplayer.get_remote_sender_id(), fart)


## Passes an oink on to everyone but the player (who already heard it). The cooldown is checked here too, so a
## modified client cannot spam it.
func server_oink(id: int, fart: bool) -> void:
	if not players.has(id) or not (players[id] as Player).alive:
		return
	var now := Time.get_ticks_msec() / 1000.0
	if now - float(_last_oink.get(id, -1000.0)) < OINK_COOLDOWN - 0.15:  # some slack for network jitter
		return
	_last_oink[id] = now
	if _stats != null:
		_stats.oink(players[id], fart)
	for peer in _ready_peers:
		if peer != id:
			_oink.rpc_id(peer, id, fart)
	if not Game.dedicated and id != multiplayer.get_unique_id():
		(players[id] as Player).play_oink(fart)  # the host machine hears clients too


@rpc("authority", "reliable")
func _oink(id: int, fart: bool) -> void:
	if players.has(id) and id != multiplayer.get_unique_id():
		(players[id] as Player).play_oink(fart)


@rpc("authority", "reliable")
func _hit_confirm(killed: bool, head: bool) -> void:
	var me := multiplayer.get_unique_id()
	if players.has(me):
		(players[me] as Player).on_hit_confirmed(killed, head)


@rpc("authority", "unreliable")
func _damaged_from(from: Vector3) -> void:
	var me := multiplayer.get_unique_id()
	if players.has(me):
		(players[me] as Player).on_damaged_from(from)


@rpc("authority", "reliable")
func _player_died(victim_id: int, killer_id: int, weapon: int, head: bool, delay: float) -> void:
	_apply_death(victim_id, killer_id, weapon, head, delay)


func _apply_death(victim_id: int, killer_id: int, weapon: int, head: bool, delay: float) -> void:
	if not players.has(victim_id):
		return
	var victim: Player = players[victim_id]
	var killer_name := ""
	if killer_id != victim_id and players.has(killer_id):
		killer_name = (players[killer_id] as Player).player_name
	var from := Vector3.INF
	if killer_name != "":
		var killer: Player = players[killer_id]
		from = killer.global_position + killer.body_up() * Player.STAND_EYE
	victim.die(killer_name, delay, from, head)
	if kill_cam != null and victim.is_local and killer_name != "":
		kill_cam.start(killer_id)
	if hud:
		var me := multiplayer.get_unique_id()
		var weapon_name := WeaponDB.get_def(weapon).display_name if weapon >= 0 else \
				(WeaponSim.MELEE_NAME if weapon == WeaponSim.MELEE else
				WeaponSim.GRENADE_NAME if weapon == WeaponSim.GRENADE else "")
		hud.add_kill(killer_name, victim.player_name, weapon_name, head, killer_id == me or victim_id == me,
				look_of(killer_id), look_of(victim_id))


@rpc("authority", "reliable")
func _player_toughness(id: int, t: Vector3) -> void:
	if players.has(id):
		(players[id] as Player).set_toughness(t)


@rpc("authority", "reliable")
func _sync_scores(scores: Dictionary, team_scores: Array) -> void:
	Game.scores = scores.duplicate(true)
	if team_scores.size() == 2:
		Game.team_scores = [int(team_scores[0]), int(team_scores[1])]
	_apply_match_state()


@rpc("authority", "reliable")
func _sync_on_air(id: int) -> void:
	on_air_id = id


@rpc("authority", "reliable")
func _sync_match(state: int, time_left: float, intermission_left: float, winners: Array) -> void:
	var was_ended := Game.state == Game.State.ENDED
	Game.time_left = time_left
	Game.intermission_left = intermission_left
	Game.winners = winners
	Game.set_state(state as Game.State)
	if state == Game.State.PLAYING and was_ended:
		Audio.play("match_start")
		if hud:
			hud.clear_feed()
	elif state == Game.State.ENDED and not was_ended:
		Audio.play("match_end")
	if Game.net_log and not multiplayer.is_server():
		print("[CLIENT %d] match state=%d time_left=%.0f winners=%s" % [multiplayer.get_unique_id(), state, time_left, str(winners)])
	_apply_match_state()


@rpc("authority", "reliable")
func _player_respawned(id: int, xform: Transform3D, build: Array, tick: int) -> void:
	_apply_respawn(id, xform, build, tick)


## Respawns a player with the build of their new life (the same on every machine, before the first step). `tick`:
## the server tick it happened at - snapshots up to it are of the life before (Player.push_snapshot).
func _apply_respawn(id: int, xform: Transform3D, build: Array, tick: int) -> void:
	if players.has(id):
		var player: Player = players[id]
		player.life_tick = tick
		player.set_build(build)
		player.respawn(xform)
		if multiplayer.is_server():
			Game.count("builds_custom", 1 if PartDB.is_custom(player.build) else 0)  # tests: builds reach the server


@rpc("authority", "reliable")
func _despawn_player(id: int) -> void:
	if grenades != null:
		grenades.cancel_owner(id)
	if players.has(id):
		_players_root.remove_child(players[id])  # out of the tree now: a new player of the same id keeps its name
		players[id].queue_free()
		players.erase(id)


@rpc("authority", "unreliable_ordered")
func _receive_snapshot(tick: int, states: Array) -> void:
	_sync_clock(tick)
	for state in states:
		if state is Array and state.size() == 9 and players.has(state[0]):
			(players[state[0]] as Player).push_snapshot(state, tick)


func _on_disconnected() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	get_tree().change_scene_to_file(Game.MENU_SCENE)
