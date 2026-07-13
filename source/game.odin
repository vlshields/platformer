package game

import "core:c"
import "core:log"
import "core:math"
import "core:strings"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

WINDOW_W :: 1280
WINDOW_H :: 720
CAMERA_ZOOM :: 3.0

// Poison fragment shader: blends the sprite toward a sickly green by `poison`
// (0..1), keeping the original alpha so only the lit silhouette tints. The pulse
// is computed on the CPU and fed in as the uniform, so the green throbs while the
// venom ticks (see `poison_overlay_begin`). Desktop runs GLSL 330; web (GLES)
// needs the #version 100 variant -- mirrors the hit-flash shader.
when ODIN_OS == .JS {
	POISON_FS :: `#version 100
precision mediump float;
varying vec2 fragTexCoord;
varying vec4 fragColor;
uniform sampler2D texture0;
uniform vec4 colDiffuse;
uniform float poison;
void main() {
	vec4 texel = texture2D(texture0, fragTexCoord) * colDiffuse * fragColor;
	gl_FragColor = vec4(mix(texel.rgb, vec3(0.25, 1.0, 0.25), poison), texel.a);
}
`
} else {
	POISON_FS :: `#version 330
in vec2 fragTexCoord;
in vec4 fragColor;
out vec4 finalColor;
uniform sampler2D texture0;
uniform vec4 colDiffuse;
uniform float poison;
void main() {
	vec4 texel = texture(texture0, fragTexCoord) * colDiffuse * fragColor;
	finalColor = vec4(mix(texel.rgb, vec3(0.25, 1.0, 0.25), poison), texel.a);
}
`
}

// Which top-level screen is active. The world only simulates and draws on
// .Playing; the others are front-end menus (see menu.odin). Main_Menu is the zero
// value so the game boots to the title.
Game_Screen :: enum {
	Main_Menu,
	Name_Entry,
	Controls,
	Options,
	Playing,
}

Game :: struct {
	run:              bool,
	screen:           Game_Screen,
	menu_sel:         int, // highlighted item on the main menu
	pause_sel:        int, // highlighted item on the pause overlay
	game_over_sel:    int, // highlighted item on the game-over screen
	paused:           bool, // pause overlay is up over a frozen Playing world
	menu_return_screen: Game_Screen, // where Controls/Options back out to (title vs. pause)
	options_sel:      int, // highlighted row on the options screen
	// Hero name, chosen on the name-entry screen after Play. NUL-terminated so it
	// reads directly as a cstring. Session-only: it survives runs but not a relaunch.
	name_buf:         [NAME_MAX_LEN + 1]u8,
	name_len:         int,
	control_rows:     []Control_Row, // input-glyph table for the controls screen
	menu_prompts:     Menu_Prompts, // device-specific glyphs shown in menu hint lines
	game_over:        bool,
	victory:          bool, // the final boss is down; the victory overlay is up over a frozen world
	victory_sel:      int, // highlighted item on the victory overlay
	enemies_killed:   int, // running kill tally this run, shown on the victory screen
	boss_defeated:    bool, // set on the boss's killing blow; victory waits for her death clip
	run_time:         f64, // seconds of live play this run, shown in the HUD timer (ms-accurate)
	in_hub:           bool, // the base room is loaded: no run timer (it starts on level1)
	// Enemy waves: rooms can stagger their spawns via the Tiled `wave_number`
	// property. Enemies past wave 1 sit dormant until every live enemy is down,
	// then the next wave materializes in; the exit stays sealed until the last
	// wave is wiped out too.
	wave:             int, // wave currently in play
	max_wave:         int, // highest wave any spawn in the room asks for
	exit_hint_t:      f32, // seconds left on the "slay all enemies" HUD hint after bumping a locked exit
	// Checkpoint: touching a room's checkpoint post (unlocked by clearing its waves)
	// banks that room as the run's respawn point -- death resumes there with
	// progress intact instead of wiping back to base. Session-only, never saved.
	level_name:        string, // bare name of the loaded map (e.g. "arena"), owned
	checkpoint_set:    bool, // a respawn point is banked this session
	checkpoint_level:  string, // level the run respawns into, owned
	checkpoint_lit:    bool, // the loaded room's checkpoint has been activated
	checkpoint_anim_t: f32, // seconds since it lit; drives the power-on clip
	checkpoint_tex:    rl.Texture2D,
	tilemap:          Tilemap,
	player:           Player,
	hellbots:         []Hellbot,
	hellbot_assets:   Hellbot_Assets,
	weelbots:         []Weelbot,
	weelbot_assets:   Weelbot_Assets,
	insects:          []Insect,
	insect_assets:    Insect_Assets,
	npcs:             []Npc,
	npc_assets:       Npc_Assets,
	dialogue:         Dialogue, // conversation scenes; the world freezes while a box is up
	camera:           rl.Camera2D,
	boss_fight_active: bool, // set when the player trips the arena trigger; seals the room
	boss:             Boss,
	boss_assets:      Boss_Assets,
	// Screenshake: a random jitter on the camera target, decaying over its window.
	// Re-arming every frame (see the boss spawn rumble) sustains it instead.
	shake_t:          f32, // seconds left
	shake_dur:        f32, // full window, for the falloff curve
	shake_mag:        f32, // peak amplitude, world px
	poison_shader:    rl.Shader, // shared green pulse drawn over any poisoned entity
	poison_loc:       i32, // location of the poison shader's `poison` uniform
	// Upgrade choice screen: once total Hol crosses the milestone an "Upgrade
	// Available" prompt flashes in the HUD; pressing the prompt button freezes the
	// world while the player picks one of `upgrade_n` offered upgrades.
	choosing_upgrade:    bool,
	upgrade_milestone:   int, // index of the next Hol milestone the player can cross
	upgrades_pending:    int, // milestones crossed but not yet claimed
	upgrade_offer_counts: [Upgrade]int, // times each has been offered this run; steers re-offers to the least shown
	upgrade_choices:     [MAX_UPGRADE_CHOICES]Upgrade,
	upgrade_n:           int, // number of valid entries in upgrade_choices
	upgrade_sel:         int, // highlighted choice index
	upgrade_prompt_pad:  rl.Texture2D, // "back" button glyph shown for gamepad
	upgrade_prompt_kb:   rl.Texture2D, // "Q" key glyph shown for keyboard/mouse
	music:               rl.Music, // looping gameplay theme, pumped every frame
	tutorial:            Tutorial, // first-run input prompts shown over level 1
	tutorial_played:     bool, // the level-1 tutorial has already run once this session
	// Title-screen scene: the main_menu map (loaded once for its parallax backdrop,
	// the boss arena's), a free-running clock that scrolls the backdrop and drives the
	// hero's run cycle, and an intro clock that swings the title/buttons in on entry.
	menu_tilemap:        Tilemap,
	menu_time:           f32,
	menu_intro_t:        f32,
	menu_outro:          bool, // Play was picked: elements swing out and the veil ramps to black
	menu_outro_t:        f32,
	play_fade_t:         f32, // remaining ease-in from black after the title hands off to Playing
}

g: Game

init :: proc() {
	g.run = true
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT})
	rl.InitWindow(WINDOW_W, WINDOW_H, "Platformer")

	// Start in fullscreen at the monitor's native resolution. Sizing the window
	// to the monitor before toggling avoids the stretched/letterboxed result you
	// get when the fullscreen resolution doesn't match the window.
	monitor := rl.GetCurrentMonitor()
	rl.SetWindowSize(rl.GetMonitorWidth(monitor), rl.GetMonitorHeight(monitor))
	rl.ToggleFullscreen()

	rl.HideCursor() // the aiming aid replaces the cursor as the mouse's aim indicator
	rl.SetExitKey(rl.KeyboardKey(0)) // free up Escape for menu "back"; the window closes via its button

	// Audio: start the device and kick off the looping gameplay theme. The stream is
	// advanced once per frame in update() via rl.UpdateMusicStream.
	rl.InitAudioDevice()
	g.music = rl.LoadMusicStream("assets/audio/soundtrack/theme01.ogg")
	g.music.looping = true
	rl.PlayMusicStream(g.music)
	sound_init() // one-shot sfx; safe now that the audio device is up

	settings_init()
	settings_apply_audio() // honor the starting volumes now that the device + clips are up
	input_init()

	g.poison_shader = rl.LoadShaderFromMemory(nil, strings.clone_to_cstring(POISON_FS, context.temp_allocator))
	g.poison_loc = rl.GetShaderLocation(g.poison_shader, "poison")

	// The game opens in the base: a safe hub room with no enemies. The run (and its
	// timer) properly begins when the player exits into level1.
	tm, ok := tilemap_load("assets/maps/base.tmx")
	if !ok {
		log.error("Failed to load base.tmx")
	}
	g.tilemap = tm
	g.in_hub = true
	g.level_name = strings.clone("base")

	// The title screen runs its own little scene; load its map once for the parallax
	// backdrop it shares with the boss arena (main_menu_parallax_bg.png).
	if mtm, mok := tilemap_load("assets/maps/main_menu.tmx"); mok {
		g.menu_tilemap = mtm
	} else {
		log.error("Failed to load main_menu.tmx")
	}

	player_init(&g.player, tm.spawn)

	g.hellbot_assets = hellbot_assets_load()
	g.hellbots = hellbots_spawn(g.tilemap.hellbot_spawns)

	g.weelbot_assets = weelbot_assets_load()
	g.weelbots = weelbots_spawn(g.tilemap.weelbot_spawns)

	g.insect_assets = insect_assets_load()
	g.insects = insects_spawn(g.tilemap.insect_spawns, g.tilemap.minibug_spawns)

	g.wave = 1
	g.max_wave = spawns_max_wave(g.tilemap)

	g.npc_assets = npc_assets_load()
	g.npcs = npcs_spawn(g.tilemap.npc_spawns)

	g.boss_assets = boss_assets_load()

	// Glyphs for the "Upgrade Available" HUD prompt, one per input device.
	g.upgrade_prompt_pad = rl.LoadTexture(
		"assets/sprites/input_prompts/Gamepad/xbox_button_back_icon_outline.png",
	)
	g.upgrade_prompt_kb = rl.LoadTexture("assets/sprites/input_prompts/keyboard_and_mouse/keyboard_q.png")

	g.checkpoint_tex = rl.LoadTexture("assets/sprites/env/checkpoint.png")

	g.control_rows = controls_load()
	g.menu_prompts = menu_prompts_load()
	dialogue_init(&g.dialogue)

	// The tutorial lives on level 1; it kicks off the first time the player enters
	// it from the base (see load_level). Only the glyphs load up front.
	g.tutorial.glyphs = tutorial_glyphs_load()
	g.tutorial.step = .Done

	g.camera = {
		zoom = CAMERA_ZOOM,
	}
}

// Swap the live level for the one named by an exit's `transport_to` (e.g.
// "level2a"). The shared enemy/player textures persist; only the per-level
// tilemap and the enemy instances spawned from it are torn down and rebuilt, and
// the player is reset onto the new spawn point with a clean slate.
load_level :: proc(name: string) {
	path := strings.concatenate({"assets/maps/", name, ".tmx"}, context.temp_allocator)
	tm, ok := tilemap_load(path)
	if !ok {
		log.errorf("Failed to load level %v", path)
		return
	}

	// `name` may be an exit target owned by the old tilemap; decide everything that
	// reads it before the destroy below frees it out from under us.
	entering_hub := name == "base"
	start_tutorial := name == "level1" && !g.tutorial_played
	new_name := strings.clone(name)
	// Re-entering the checkpoint's own room finds its post already lit (held on the
	// last frame); everywhere else the local post starts dark.
	checkpoint_lit := g.checkpoint_set && name == g.checkpoint_level

	tilemap_destroy(&g.tilemap)
	delete(g.hellbots)
	delete(g.weelbots)
	delete(g.insects)
	delete(g.npcs)

	g.tilemap = tm
	g.in_hub = entering_hub
	g.player.spawn = tm.spawn
	// HP carries over between rooms: a transition cleans up in-flight state but
	// shouldn't heal the player. Stash it across the reset (which refills to max).
	carried_hp := g.player.hp
	player_reset(&g.player)
	g.player.hp = carried_hp
	g.hellbots = hellbots_spawn(tm.hellbot_spawns)
	g.weelbots = weelbots_spawn(tm.weelbot_spawns)
	g.insects = insects_spawn(tm.insect_spawns, tm.minibug_spawns)
	g.npcs = npcs_spawn(tm.npc_spawns)
	delete(g.level_name)
	g.level_name = new_name
	g.checkpoint_lit = checkpoint_lit
	g.checkpoint_anim_t = checkpoint_lit ? f32(CHECKPOINT_FRAMES) / CHECKPOINT_FPS : 0
	g.wave = 1
	g.max_wave = spawns_max_wave(tm)
	g.game_over = false
	g.exit_hint_t = 0
	g.boss_fight_active = false // fresh tilemap restores the gate; the room re-arms
	boss_deactivate(&g.boss)
	// The theme pauses under the boss's spawn cinematic; if the run ended (or was
	// restarted) mid-cinematic, this room load is where it comes back.
	rl.ResumeMusicStream(g.music)
	// The input tutorial runs over level 1 only, the first time the player enters it;
	// moving to any other room clears whatever prompt is up.
	if start_tutorial {
		g.tutorial_played = true
		tutorial_start()
	} else {
		tutorial_end()
	}
}

// Begin the bossroom1 fight: drop the stepping-stone gate behind the player so they
// can't retreat off the arena tower, and wake Levera at her spawn. Her entrance is
// a cinematic (see Boss_State.Spawn): the theme cuts out under the spawn sfx and
// only returns when she finishes materializing (or the run leaves the room).
start_boss_fight :: proc() {
	g.boss_fight_active = true
	tilemap_set_layer_hidden(&g.tilemap, "boss_gate", true)
	if g.tilemap.has_boss {
		boss_spawn(&g.boss, g.tilemap.boss_spawn)
		rl.PauseMusicStream(g.music)
	}
}

// Spawn Levera's brood at the start of phase 2: one flybot above each arena
// platform. Replaces the (empty) insect set the boss room loads with. They fade
// in with the wave shimmer so the summon doesn't pop.
boss_summon_flybots :: proc() {
	spawns := make([]Spawn_Point, BOSS_SUMMON_COUNT, context.temp_allocator)
	// Centered over the seven right-hand platforms, dropped in from above so they
	// fan down into the fight.
	cols := [BOSS_SUMMON_COUNT]f32{43.5, 47.5, 51.5, 56.5, 60.5, 63.5, 68.5}
	for c, i in cols {
		spawns[i] = {{c * f32(g.tilemap.tile_w), 13 * f32(g.tilemap.tile_h)}, 1}
	}
	delete(g.insects)
	g.insects = insects_spawn(spawns, nil)
	for &it in g.insects {
		it.spawn_fade = SPAWN_FADE_DUR
	}
}

// The highest wave any enemy spawn in the map asks for; 1 for maps that don't
// stagger their spawns.
spawns_max_wave :: proc(tm: Tilemap) -> int {
	mw := 1
	for s in tm.hellbot_spawns {
		mw = max(mw, s.wave)
	}
	for s in tm.weelbot_spawns {
		mw = max(mw, s.wave)
	}
	for s in tm.insect_spawns {
		mw = max(mw, s.wave)
	}
	for s in tm.minibug_spawns {
		mw = max(mw, s.wave)
	}
	return mw
}

// Wake every dormant enemy assigned to `wave`: it becomes live in place and
// materializes in over SPAWN_FADE_DUR (sprite alpha up, shimmer over it).
wake_wave :: proc(wave: int) {
	for &hb in g.hellbots {
		if hb.wave == wave {
			hb.active = true
			hb.spawn_fade = SPAWN_FADE_DUR
		}
	}
	for &wb in g.weelbots {
		if wb.wave == wave {
			wb.active = true
			wb.spawn_fade = SPAWN_FADE_DUR
		}
	}
	for &it in g.insects {
		if it.wave == wave {
			it.active = true
			it.spawn_fade = SPAWN_FADE_DUR
		}
	}
}

update :: proc() {
	dt := rl.GetFrameTime()

	// Keep the looping theme fed; this must run every frame regardless of screen or
	// pause state or the stream stalls.
	rl.UpdateMusicStream(g.music)

	// Resolve which device is driving before anything reads input this frame.
	input_begin_frame()

	switch g.screen {
	case .Main_Menu:
		main_menu_update(dt)
	case .Name_Entry:
		name_entry_update(dt)
	case .Controls:
		controls_update()
	case .Options:
		options_update(dt)
	case .Playing:
		playing_update(dt)
	}

	rl.BeginDrawing()
	rl.ClearBackground({40, 50, 70, 255})
	switch g.screen {
	case .Main_Menu:
		main_menu_draw()
	case .Name_Entry:
		name_entry_draw()
	case .Controls:
		controls_draw()
	case .Options:
		options_draw()
	case .Playing:
		playing_draw()
	}
	rl.EndDrawing()

	free_all(context.temp_allocator)
}

// One frame of the live game: world simulation (unless frozen for a menu/death),
// milestone bookkeeping, and the camera follow.
playing_update :: proc(dt: f32) {
	// Finish easing in from the title hand-off. Purely visual -- the world runs
	// underneath, so the fade never stalls play.
	if g.play_fade_t > 0 {
		g.play_fade_t -= dt
	}

	// Shake decays even while the world is frozen (pause/menus), so a shake caught
	// under an overlay settles out rather than jittering a static scene.
	g.shake_t = max(g.shake_t - dt, 0)

	// The world freezes for the upgrade choice and the game-over screen; otherwise
	// it advances, and crossing the Hol milestone opens the (one-time) upgrade offer.
	if g.victory {
		victory_menu_update()
	} else if g.choosing_upgrade {
		upgrade_choice_update()
	} else if g.game_over {
		game_over_menu_update()
	} else if g.paused {
		pause_menu_update()
	} else if g.dialogue.active {
		// A dialogue box freezes the world like the other overlays; only the box
		// itself advances.
		dialogue_update(&g.dialogue, dt)
	} else {
		// Esc / Start freezes the world and raises the pause overlay; the world stays
		// drawn underneath so it reads as an in-place pause, not a screen change.
		if input_pause_pressed() {
			g.paused = true
			g.pause_sel = 0
			update_camera()
			return
		}
		update_world(dt)
		// Crossing the milestone arms the flashing HUD prompt rather than yanking the
		// player straight into the menu; they open it on their own with the prompt key.
		milestones := UPGRADE_MILESTONES
		if g.upgrade_milestone < len(milestones) && g.player.hol >= milestones[g.upgrade_milestone] {
			g.upgrade_milestone += 1
			g.upgrades_pending += 1
		}
		if g.upgrades_pending > 0 && input_upgrade_pressed() {
			upgrade_choice_open()
		}
	}

	update_camera()
}

// Draw the live game: world through the camera, then the screen-space HUD and any
// overlays (upgrade prompt/choice, game over, cursor).
playing_draw :: proc() {
	// Parallax backdrop sits behind the world, drawn in screen space before the
	// camera transform (a no-op for maps without a sheet).
	parallax_draw(g.tilemap, g.camera)

	rl.BeginMode2D(g.camera)
	tilemap_draw(g.tilemap)
	checkpoint_draw()
	npcs_draw(g.npcs, g.npc_assets)
	hellbots_draw(g.hellbots, g.hellbot_assets)
	weelbots_draw(g.weelbots, g.weelbot_assets)
	insects_draw(g.insects, g.insect_assets)
	if boss_is_engaged(&g.boss) {
		boss_draw(g.boss, g.boss_assets)
	}
	player_draw(g.player)
	hellbots_draw_flames(g.hellbots) // additive glow, drawn last so it reads on top
	rl.EndMode2D()

	// The flashbang's white-out sits over the world but under the HUD, so the screen
	// blinds while the readouts stay legible.
	draw_flashbang_overlay()

	draw_hud()
	if boss_is_engaged(&g.boss) {
		draw_boss_hud()
	}
	if g.upgrades_pending > 0 && !g.choosing_upgrade && !g.game_over && !g.victory {
		draw_upgrade_prompt()
	}
	if g.victory {
		victory_menu_draw()
	} else if g.choosing_upgrade {
		upgrade_choice_draw()
	} else if g.game_over {
		game_over_menu_draw()
	} else if g.paused {
		pause_menu_draw()
	} else if g.dialogue.active {
		dialogue_draw(&g.dialogue)
		draw_cursor()
	} else {
		tutorial_draw() // first-run input prompts, only over the live (unpaused) world
		draw_cursor()
	}

	// Ease in from the title outro's black: the veil thins quadratically, so it
	// lingers dark for a beat and then clears gently into the level.
	if g.play_fade_t > 0 {
		t := clamp(g.play_fade_t / PLAY_FADE_IN_DUR, 0, 1)
		rl.DrawRectangle(0, 0, rl.GetScreenWidth(), rl.GetScreenHeight(), {0, 0, 0, u8(255 * t * t)})
	}

	rl.DrawFPS(10, 10)
}

EXIT_HINT_DUR :: 1.5 // seconds the locked-exit hint lingers after leaving the zone

// Enemies still standing in the room. The killing blow is what opens the exits,
// so a bot mid-death-animation (state .Dead, still active) no longer counts.
enemies_alive :: proc() -> int {
	n := 0
	for hb in g.hellbots {
		if hb.active && hb.state != .Dead {
			n += 1
		}
	}
	for wb in g.weelbots {
		if wb.active && wb.state != .Dead {
			n += 1
		}
	}
	for it in g.insects {
		if it.active {
			n += 1
		}
	}
	for bug in g.boss.bugs {
		if bug.active {
			n += 1
		}
	}
	return n
}

// Advance one frame of simulation: player, enemies, and the combat between them.
update_world :: proc(dt: f32) {
	// Accumulated in f64 so the HUD timer stays millisecond-accurate across a long run
	// (f32 loses sub-millisecond precision once the total climbs past a few minutes).
	// Only ticks during live play (pause/death/upgrade freeze the world), and not in
	// the base hub -- the run clock starts when the player steps into level1.
	if !g.in_hub {
		g.run_time += f64(dt)
	}
	player_update(&g.player, g.tilemap, g.hellbots, g.weelbots, g.insects, &g.boss, g.camera, dt)
	npcs_update(g.npcs, dt)

	// Talking to an NPC: an interact press inside a talk range opens the scene the
	// dialogue file keys to interaction. Bail out so the world freezes under the
	// box from this frame on (see playing_update).
	if input_interact_pressed() && npc_player_in_talk_range(g.npcs, g.player.box) {
		if dialogue_start_interact(&g.dialogue) {
			return
		}
	}

	// Waves: once every live enemy is down and the room still owes one, wake the
	// next wave. This runs before the exit check (which also demands the last
	// wave), so clearing wave 1 can't slip the player out ahead of wave 2.
	if g.wave < g.max_wave && enemies_alive() == 0 {
		g.wave += 1
		wake_wave(g.wave)
	}

	checkpoint_update(dt)

	// Stepping into an exit zone warps to the linked level; everything below
	// operates on this frame's (about-to-be-discarded) world, so bail out first.
	// Outside the base hub the exit stays sealed until every enemy in the room is
	// slain (across every wave); bumping a sealed exit raises a short HUD hint.
	g.exit_hint_t = max(g.exit_hint_t - dt, 0)
	if target, ok := tilemap_player_exit(g.tilemap, g.player.box); ok {
		if g.in_hub || (g.wave >= g.max_wave && enemies_alive() == 0) {
			load_level(target)
			return
		}
		g.exit_hint_t = EXIT_HINT_DUR
	}

	// Stepping into the arena trigger seals the room: the gate drops and the fight
	// begins. Gated on boss_fight_active so the event only fires once.
	if !g.boss_fight_active {
		if event, ok := tilemap_player_trigger(g.tilemap, g.player.box); ok && event == "boss_fight" {
			start_boss_fight()
		}
	}

	player_pos := player_center(g.player)
	for &hb in g.hellbots {
		hellbot_update(&hb, player_pos, g.tilemap, g.camera, dt)
	}
	for &wb in g.weelbots {
		weelbot_update(&wb, player_pos, g.tilemap, g.camera, dt)
	}
	for &it in g.insects {
		insect_update(&it, player_pos, g.tilemap, g.camera, dt)
	}

	// Levera runs her attack cycle and phases. Crossing into phase 2 raises a summon
	// flag the moment the brood should appear.
	if boss_is_engaged(&g.boss) {
		boss_update(&g.boss, &g.player, g.tilemap, dt)
		// Spawn cinematic: a rumble that builds as she materializes (re-armed every
		// frame so it sustains), capped by a hard kick as the fight proper begins
		// and the theme comes back.
		if g.boss.active && g.boss.state == .Spawn {
			p := clamp(g.boss.state_time / BOSS_SPAWN_DUR, 0, 1)
			screen_shake(BOSS_SPAWN_RUMBLE * (0.3 + 0.7 * p), 0.1)
		}
		if g.boss.spawn_finished {
			g.boss.spawn_finished = false
			rl.ResumeMusicStream(g.music)
			screen_shake(BOSS_SPAWN_KICK, BOSS_SPAWN_KICK_DUR)
		}
		if g.boss.summon_pending {
			boss_summon_flybots()
			g.boss.summon_pending = false
		}
	}

	// Burn the player while they stand in any bot's flame cone.
	burning := false
	for hb in g.hellbots {
		if hellbot_flame_hits(hb, player_pos, g.tilemap) {
			burning = true
			break
		}
	}
	player_apply_burn(&g.player, burning, dt)

	// Resolve weelbot laser bolts and insect venom globs against the player, then
	// tick any lingering poison.
	weelbots_hit_player(g.weelbots, &g.player)
	insects_hit_player(g.insects, &g.player)
	if boss_is_engaged(&g.boss) {
		boss_hit_player(&g.boss, &g.player, dt)
	}
	// Bolts/globs a Daring Dash bounced back this frame now bite the pack.
	player_reflected_hits_enemies(&g.player, g.hellbots, g.weelbots, g.insects, &g.boss)
	player_apply_venom(&g.player, dt)

	if player_is_dead(g.player) && !g.game_over {
		g.game_over = true
		g.game_over_sel = 0
		rl.PlaySound(sfx.game_over)
	}

	// Victory: the killing blow flags boss_defeated; we hold off the overlay until her
	// death clip has fully played out (boss no longer engaged) so the world reads as
	// won, not frozen mid-animation.
	if g.boss_defeated && !boss_is_engaged(&g.boss) && !g.victory {
		g.victory = true
		g.victory_sel = 0
	}
}

// Start the run over from scratch: the player drops back in the base hub with a
// clean slate -- no banked Hol, no earned upgrades, the milestone offers re-armed,
// and any banked checkpoint forgotten (dying with one resumes there via
// checkpoint_respawn instead of coming through here). Progress wiped before the
// reload so player_reset recomputes health/aura from the now-empty upgrade set.
// The run timer sits at zero until they step out into level1 again.
restart_game :: proc() {
	g.checkpoint_set = false
	delete(g.checkpoint_level)
	g.checkpoint_level = {}
	g.run_time = 0
	g.dialogue.first_run = false // any restarted run is past the first; "first_run" scenes retire
	g.enemies_killed = 0
	g.victory = false
	g.boss_defeated = false
	g.player.hol = 0
	g.player.upgrades = {}
	g.upgrade_milestone = 0
	g.upgrades_pending = 0
	g.upgrade_offer_counts = {}
	load_level("base")
	// load_level carries HP across room transitions; a fresh run starts at full.
	g.player.hp = player_max_hp(g.player)
}

// Format a run duration (seconds) as MM:SS.mmm. Rounding to whole milliseconds is
// done on the i64 total so the minute/second/millisecond fields stay consistent.
format_run_time :: proc(seconds: f64) -> cstring {
	total_ms := i64(seconds * 1000 + 0.5)
	mins := i32(total_ms / 60000)
	secs := i32(total_ms / 1000 % 60)
	millis := i32(total_ms % 1000)
	return rl.TextFormat("%02d:%02d.%03d", mins, secs, millis)
}

// Player health and aura bars, pinned to the top-left under the FPS counter.
draw_hud :: proc() {
	x, y, w, h: i32 = 10, 30, 200, 14
	max_hp := player_max_hp(g.player)
	frac := clamp(f32(g.player.hp) / f32(max_hp), 0, 1)
	rl.DrawRectangle(x - 2, y - 2, w + 4, h + 4, {0, 0, 0, 160})
	rl.DrawRectangle(x, y, i32(f32(w) * frac), h, {60, 200, 80, 255})
	rl.DrawText(rl.TextFormat("HP %d/%d", i32(g.player.hp), i32(max_hp)), x + 6, y + 2, 10, rl.WHITE)

	// Aura shield bar, drawn just below HP in blue.
	ay := y + h + 4
	aura_max := player_aura_max(g.player)
	afrac := clamp(g.player.aura / aura_max, 0, 1)
	rl.DrawRectangle(x - 2, ay - 2, w + 4, h + 4, {0, 0, 0, 160})
	rl.DrawRectangle(x, ay, i32(f32(w) * afrac), h, {70, 150, 240, 255})
	rl.DrawText(rl.TextFormat("AURA %d/%d", i32(g.player.aura), i32(aura_max)), x + 6, ay + 2, 10, rl.WHITE)

	// Special-attack charges as a row of pips (filled = available, hollow = spent),
	// generic so the readout doesn't bake in any one attack's name. A "SPECIALS"
	// label sits to the right of the pips.
	fy := ay + h + 6
	cr: i32 = 4 // pip radius
	gap: i32 = 4 // space between pips
	pip_color := rl.Color{255, 150, 60, 255}
	for i in 0 ..< FIREBALL_START_AMMO {
		center := rl.Vector2{f32(x + cr + i32(i) * (cr * 2 + gap)), f32(fy + cr)}
		if i < g.player.fireballs_left {
			rl.DrawCircleV(center, f32(cr), pip_color)
		} else {
			dim := pip_color
			dim.a = 110
			rl.DrawRing(center, f32(cr) - 1.5, f32(cr), 0, 360, 16, dim)
		}
	}
	label_x := x + i32(FIREBALL_START_AMMO) * (cr * 2 + gap) + 4
	rl.DrawText("SPECIALS", label_x, fy, 10, rl.WHITE)

	// Hol currency total, with a small white coin-mote echoing the kill pickups.
	hy := fy + 14
	hol_color := rl.Color{235, 245, 255, 255}
	rl.DrawCircle(x + cr, hy + 5, f32(cr), hol_color)
	rl.DrawText(rl.TextFormat("HOL  %d", i32(g.player.hol)), x + cr * 2 + gap, hy, 12, hol_color)

	// Earned upgrades, listed under the Hol total so active powerups are visible.
	uy := hy + 16
	for u in Upgrade {
		if g.player.upgrades[u] {
			rl.DrawText(upgrade_info[u].name, x, uy, 10, {255, 220, 120, 255})
			uy += 12
		}
	}

	// Run timer, pinned to the bottom-right corner. Hidden in the base hub, where
	// the run hasn't started yet. The live readout shows tenths (MM:SS.d) -- a
	// millisecond field churns too fast to read; the victory screen still reports
	// the final time millisecond-accurate.
	if g.in_hub {
		return
	}
	total_tenths := i64(g.run_time * 10)
	timer := rl.TextFormat("%02d:%02d.%d", i32(total_tenths / 600), i32(total_tenths / 10 % 60), i32(total_tenths % 10))
	tsize: i32 = 22
	tw := rl.MeasureText(timer, tsize)
	tx := i32(rl.GetScreenWidth()) - tw - 12
	ty := i32(rl.GetScreenHeight()) - tsize - 10
	rl.DrawText(timer, tx + 2, ty + 2, tsize, {0, 0, 0, 160}) // drop shadow
	rl.DrawText(timer, tx, ty, tsize, rl.RAYWHITE)

	// Locked-exit hint: the player bumped an exit while enemies remain. Centered
	// above the timer line, fading out over the last part of its linger.
	if g.exit_hint_t > 0 {
		n := enemies_alive()
		hint := rl.TextFormat("SLAY ALL ENEMIES TO PROCEED  (%d LEFT)", i32(n))
		hsize: i32 = 20
		alpha := u8(255 * clamp(g.exit_hint_t / (EXIT_HINT_DUR * 0.5), 0, 1))
		hw := rl.MeasureText(hint, hsize)
		hx := (i32(rl.GetScreenWidth()) - hw) / 2
		hy2 := i32(rl.GetScreenHeight()) - hsize - 48
		// Semi-transparent backing panel so the hint reads against a busy world;
		// it fades with the text.
		pad: i32 = 12
		panel := rl.Rectangle{f32(hx - pad), f32(hy2 - pad + 2), f32(hw + pad * 2), f32(hsize + pad * 2 - 4)}
		rl.DrawRectangleRounded(panel, 0.4, 8, {8, 8, 14, u8(f32(alpha) * 0.72)})
		rl.DrawRectangleRoundedLinesEx(panel, 0.4, 8, 2, {255, 120, 90, u8(f32(alpha) * 0.8)})
		rl.DrawText(hint, hx + 2, hy2 + 2, hsize, {0, 0, 0, alpha / 2})
		rl.DrawText(hint, hx, hy2, hsize, {255, 120, 90, alpha})
	}
}

BOSS_HUD_INTRO_DELAY :: 0.5 // spawn-cinematic seconds before the name/bar swing in
BOSS_HUD_FILL_DUR :: 1.8 // seconds the bar takes to fill at the cinematic's tail

// Levera's name and HP bar, centered along the top of the screen for the duration
// of the fight. The bar tracks her health (and visibly refills during the phase-1
// to phase-2 transition); the fill warms from green toward red in phase 2 to mark
// the escalation. During the spawn cinematic the name and empty bar swing in from
// opposite sides on the title menu's curve, and the bar fills as she finishes
// materializing, landing full exactly as the fight begins.
draw_boss_hud :: proc() {
	sw := rl.GetScreenWidth()
	bw: i32 = 460 // bar width
	bh: i32 = 16
	x := sw / 2 - bw / 2
	y: i32 = 40

	frac := clamp(f32(g.boss.hp) / BOSS_MAX_HP, 0, 1)
	name_dx, bar_dx: f32
	if g.boss.active && g.boss.state == .Spawn {
		t := g.boss.state_time - BOSS_HUD_INTRO_DELAY
		name_dx = swing_in_offset(t, MENU_INTRO_DUR, true)
		bar_dx = swing_in_offset(t - MENU_INTRO_STAGGER, MENU_INTRO_DUR, false)
		fill_start :: BOSS_SPAWN_DUR - BOSS_HUD_FILL_DUR
		frac = clamp((g.boss.state_time - fill_start) / BOSS_HUD_FILL_DUR, 0, 1)
	}
	x += i32(bar_dx)

	// Name, centered above the bar.
	name: cstring = BOSS_NAME
	nsize: i32 = 22
	nw := rl.MeasureText(name, nsize)
	rl.DrawText(name, sw / 2 - nw / 2 + i32(name_dx), y - nsize - 4, nsize, {235, 225, 245, 255})

	// Bar frame and fill.
	rl.DrawRectangle(x - 3, y - 3, bw + 6, bh + 6, {0, 0, 0, 180})
	rl.DrawRectangle(x, y, bw, bh, {40, 30, 45, 255})
	fill := g.boss.phase >= 2 ? rl.Color{210, 70, 90, 255} : rl.Color{150, 200, 70, 255}
	rl.DrawRectangle(x, y, i32(f32(bw) * frac), bh, fill)
	rl.DrawRectangleLines(x, y, bw, bh, {0, 0, 0, 200})
}

// Flashing "[btn] Upgrade Available" notice pinned to the HUD's top-right while an
// upgrade is unclaimed. The glyph tracks the active device (back button on a pad,
// Q on keyboard) so it matches what the player should press to open the screen.
draw_upgrade_prompt :: proc() {
	tex := input.device == .Gamepad ? g.upgrade_prompt_pad : g.upgrade_prompt_kb

	label: cstring = "UPGRADE AVAILABLE"
	fsize: i32 = 30
	tw := rl.MeasureText(label, fsize)

	icon: f32 = 42 // glyph drawn square, scaled to sit a touch taller than the text
	gap: i32 = 10
	pad: i32 = 14 // inner padding between the panel edge and its contents
	margin: i32 = 14

	content := i32(icon) + gap + tw
	panel_w := content + pad * 2
	panel_h := i32(icon) + pad * 2
	px := rl.GetScreenWidth() - margin - panel_w
	py: i32 = 14

	// Smooth pulse between dim and full so the notice reads as "flashing" without a
	// harsh on/off blink. A slight breathing scale plus a glow halo makes it pop.
	t := 0.5 + 0.5 * math.sin(f32(rl.GetTime()) * 6)
	glow := u8(40 + 120 * t)
	border_a := u8(140 + 115 * t)

	// Soft outer glow halo so the panel reads even against busy backgrounds.
	for i in 0 ..< 4 {
		o := i32(i) * 3
		rl.DrawRectangleRoundedLines(
			{f32(px - o), f32(py - o), f32(panel_w + o * 2), f32(panel_h + o * 2)},
			0.35, 8, rl.Color{255, 200, 90, glow / u8(i + 2)},
		)
	}

	// Solid dark backing panel with a bright pulsing gold border.
	panel := rl.Rectangle{f32(px), f32(py), f32(panel_w), f32(panel_h)}
	rl.DrawRectangleRounded(panel, 0.35, 8, rl.Color{20, 20, 30, 235})
	rl.DrawRectangleRoundedLinesEx(panel, 0.35, 8, 3, rl.Color{255, 210, 110, border_a})

	tint := rl.Color{255, 255, 255, 255}
	// Pulse only the text brightness so it stays fully legible at its dimmest.
	text_color := rl.Color{255, u8(225 - 35 * (1 - t)), u8(150 - 60 * (1 - t)), 255}

	ix := px + pad
	iy := py + pad
	src := rl.Rectangle{0, 0, f32(tex.width), f32(tex.height)}
	dst := rl.Rectangle{f32(ix), f32(iy), icon, icon}
	rl.DrawTexturePro(tex, src, dst, {0, 0}, 0, tint)
	rl.DrawText(label, ix + i32(icon) + gap, iy + (i32(icon) - fsize) / 2, fsize, text_color)
}

// Replacement cursor for mouse/keyboard play. The OS cursor is hidden at init,
// so when the mouse is the active device we draw our own crosshair reticle at the
// pointer in screen space -- the in-world aiming aid shows the rifle's heading,
// while this shows exactly where the cursor sits. On gamepad there's no cursor.
CURSOR_COLOR :: rl.Color{255, 230, 140, 220}
CURSOR_R :: 7.0 // reticle ring radius, screen px
draw_cursor :: proc() {
	if input.device != .Mouse_Keyboard {
		return
	}
	m := rl.GetMousePosition()
	rl.DrawRing(m, CURSOR_R - 1, CURSOR_R, 0, 360, 32, CURSOR_COLOR)
	rl.DrawCircleV(m, 1.5, CURSOR_COLOR)
}

// The flashbang's white screen-flash: a single full-screen white veil that fades
// from a mild peak to nothing over its lifetime. A linear fade with a sub-full
// peak keeps it a soft bloom rather than a harsh strobe, for light-sensitive play.
draw_flashbang_overlay :: proc() {
	if g.player.flashbang_t <= 0 {
		return
	}
	frac := clamp(g.player.flashbang_t / FLASHBANG_FLASH_TIME, 0, 1)
	a := u8(f32(FLASHBANG_FLASH_PEAK) * frac)
	rl.DrawRectangle(0, 0, rl.GetScreenWidth(), rl.GetScreenHeight(), {255, 255, 255, a})
}

// A ring of small white sparks orbiting above a stunned enemy, so the daze reads
// at a glance. `elapsed` is how long the stun has run, which spins the orbit.
STUN_MARKER_DOTS :: 3
STUN_MARKER_RADIUS :: 5.0 // orbit radius, world px
STUN_MARKER_RISE :: 5.0 // how far above the box top the ring floats
draw_stun_marker :: proc(box: rl.Rectangle, elapsed: f32) {
	center := rl.Vector2{box.x + box.width / 2, box.y - STUN_MARKER_RISE}
	spin := elapsed * 4.5 // radians; circles a few times over the stun
	for i in 0 ..< STUN_MARKER_DOTS {
		ang := spin + f32(i) * (2 * math.PI / STUN_MARKER_DOTS)
		// Flatten the orbit on Y so it reads as a ring seen near edge-on.
		dot := center + {math.cos(ang) * STUN_MARKER_RADIUS, math.sin(ang) * STUN_MARKER_RADIUS * 0.45}
		rl.DrawCircleV(dot, 1.3, {255, 255, 255, 220})
	}
}

SPAWN_FADE_DUR :: 0.9 // seconds a woken enemy takes to materialize in
SPAWN_SHIMMER_COLOR :: rl.Color{140, 220, 255, 255} // cool teleport glow, apart from any attack palette

// Sprite tint for an enemy `fade` seconds from fully materialized: alpha climbs
// from nothing to solid as the fade runs out. Plain white for settled enemies,
// so draw paths can use this unconditionally.
spawn_fade_tint :: proc(fade: f32) -> rl.Color {
	if fade <= 0 {
		return rl.WHITE
	}
	return {255, 255, 255, u8(255 * (1 - clamp(fade / SPAWN_FADE_DUR, 0, 1)))}
}

// Additive shimmer over a materializing enemy: a broad halo and a hot core, both
// brightest the instant the wave wakes and dying off as the sprite's own alpha
// climbs, so it reads as light condensing into the body. A fast flicker rides on
// the brightness to sell the "unstable while forming" look.
spawn_shimmer_draw :: proc(dst: rl.Rectangle, fade: f32) {
	t := clamp(fade / SPAWN_FADE_DUR, 0, 1) // 1 just woken -> 0 solid
	flicker := 0.85 + 0.15 * math.sin(fade * 45)
	center := rl.Vector2{dst.x + dst.width / 2, dst.y + dst.height / 2}
	size := max(dst.width, dst.height)

	rl.BeginBlendMode(.ADDITIVE)
	rlgl.SetTexture(rlgl.GetTextureIdDefault())
	rlgl.Begin(rlgl.QUADS)
	halo := SPAWN_SHIMMER_COLOR
	halo.a = u8(70 * t * flicker)
	shimmer_quad(center, size * (1.3 + 0.9 * t), halo)
	core := SPAWN_SHIMMER_COLOR
	core.a = u8(150 * t * flicker)
	shimmer_quad(center, size * (0.4 + 0.6 * t), core)
	rlgl.End()
	rlgl.SetTexture(0)
	rl.EndBlendMode()
}

// One screen-aligned quad, fed into the open rlgl QUADS batch. Texcoords map the
// default white texture so the color comes through flat.
@(private = "file")
shimmer_quad :: proc(center: rl.Vector2, size: f32, col: rl.Color) {
	h := size * 0.5
	rlgl.Color4ub(col.r, col.g, col.b, col.a)
	rlgl.TexCoord2f(0, 0)
	rlgl.Vertex2f(center.x - h, center.y - h)
	rlgl.TexCoord2f(0, 1)
	rlgl.Vertex2f(center.x - h, center.y + h)
	rlgl.TexCoord2f(1, 1)
	rlgl.Vertex2f(center.x + h, center.y + h)
	rlgl.TexCoord2f(1, 0)
	rlgl.Vertex2f(center.x + h, center.y - h)
}

// Amplitudes are world px (the camera zoom multiplies them on screen).
BOSS_SPAWN_RUMBLE :: 2.2 // peak of the build-up while she materializes
BOSS_SPAWN_KICK :: 4.0 // the punctuating jolt as she wakes
BOSS_SPAWN_KICK_DUR :: 0.45

// Kick (or re-arm) the screenshake: jitter of up to `mag` world px, fading
// quadratically over `dur` seconds.
screen_shake :: proc(mag, dur: f32) {
	g.shake_mag = mag
	g.shake_dur = dur
	g.shake_t = dur
}

update_camera :: proc() {
	screen_w := f32(rl.GetScreenWidth())
	screen_h := f32(rl.GetScreenHeight())
	g.camera.offset = {screen_w / 2, screen_h / 2}

	// Follow the player, but clamp so we never show outside the map bounds.
	target := player_center(g.player)
	half_w := screen_w / (2 * g.camera.zoom)
	half_h := screen_h / (2 * g.camera.zoom)
	map_w := tilemap_pixel_width(g.tilemap)
	map_h := tilemap_pixel_height(g.tilemap)

	if map_w > 2 * half_w {
		target.x = clamp(target.x, half_w, map_w - half_w)
	} else {
		target.x = map_w / 2
	}
	if map_h > 2 * half_h {
		target.y = clamp(target.y, half_h, map_h - half_h)
	} else {
		target.y = map_h / 2
	}

	// Shake rides on top of the clamped follow, so it can nudge past the map edge
	// by a few px -- invisible at these amplitudes, and it keeps the jitter honest
	// instead of flattening against the bounds.
	if g.shake_t > 0 {
		falloff := g.shake_t / g.shake_dur
		mag := g.shake_mag * falloff * falloff
		target.x += f32(rl.GetRandomValue(-100, 100)) / 100 * mag
		target.y += f32(rl.GetRandomValue(-100, 100)) / 100 * mag
	}
	g.camera.target = target
}

// The visible world rectangle for `cam`, derived by projecting the screen corners
// back into world space (so it respects zoom, offset, and rotation). Used to gate
// enemy aggro on whether a bot is actually on screen.
camera_view_bounds :: proc(cam: rl.Camera2D) -> rl.Rectangle {
	top_left := rl.GetScreenToWorld2D({0, 0}, cam)
	bottom_right := rl.GetScreenToWorld2D({f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())}, cam)
	return {top_left.x, top_left.y, bottom_right.x - top_left.x, bottom_right.y - top_left.y}
}

// Begin the shared poison overlay shader for an entity whose venom DOT (`timer`)
// is ticking, returning whether it was begun -- callers draw the sprite and, if
// true, follow with rl.EndShaderMode(). The green throbs via a fast pulse and
// stays semitransparent so the underlying sprite still reads through it.
poison_overlay_begin :: proc(timer: f32) -> bool {
	if timer <= 0 {
		return false
	}
	pulse := 0.5 + 0.5 * math.sin(timer * 18)
	strength := f32(0.3 + 0.4 * pulse) // 0.3..0.7: green reads but never fully hides the sprite
	rl.SetShaderValue(g.poison_shader, g.poison_loc, &strength, .FLOAT)
	rl.BeginShaderMode(g.poison_shader)
	return true
}

// In a web build, this is called when the browser changes size.
parent_window_size_changed :: proc(w, h: int) {
	rl.SetWindowSize(c.int(w), c.int(h))
}

shutdown :: proc() {
	player_destroy(&g.player)
	hellbots_destroy(g.hellbots, &g.hellbot_assets)
	weelbots_destroy(g.weelbots, &g.weelbot_assets)
	insects_destroy(g.insects, &g.insect_assets)
	delete(g.npcs)
	npc_assets_destroy(&g.npc_assets)
	boss_assets_destroy(&g.boss_assets)
	rl.UnloadShader(g.poison_shader)
	rl.UnloadTexture(g.upgrade_prompt_pad)
	rl.UnloadTexture(g.upgrade_prompt_kb)
	rl.UnloadTexture(g.checkpoint_tex)
	delete(g.level_name)
	delete(g.checkpoint_level)
	controls_destroy(g.control_rows)
	menu_prompts_destroy(g.menu_prompts)
	dialogue_destroy(&g.dialogue)
	tutorial_glyphs_destroy(g.tutorial.glyphs)
	tilemap_destroy(&g.tilemap)
	tilemap_destroy(&g.menu_tilemap)
	rl.UnloadMusicStream(g.music)
	sound_shutdown()
	rl.CloseAudioDevice()
	rl.CloseWindow()
}

should_run :: proc() -> bool {
	when ODIN_OS != .JS {
		// Never run this proc in browser. It contains a 16 ms sleep on web!
		if rl.WindowShouldClose() {
			g.run = false
		}
	}

	return g.run
}
