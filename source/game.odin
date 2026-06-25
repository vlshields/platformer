package game

import "core:c"
import "core:log"
import "core:strings"
import rl "vendor:raylib"

WINDOW_W :: 1280
WINDOW_H :: 720
CAMERA_ZOOM :: 3.0

Game :: struct {
	run:            bool,
	game_over:      bool,
	tilemap:        Tilemap,
	player:         Player,
	hellbots:       []Hellbot,
	hellbot_assets: Hellbot_Assets,
	weelbots:       []Weelbot,
	weelbot_assets: Weelbot_Assets,
	insects:        []Insect,
	insect_assets:  Insect_Assets,
	camera:         rl.Camera2D,
}

g: Game

init :: proc() {
	g.run = true
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT})
	rl.InitWindow(WINDOW_W, WINDOW_H, "Platformer")
	rl.HideCursor() // the aiming aid replaces the cursor as the mouse's aim indicator

	input_init()

	tm, ok := tilemap_load("assets/maps/level1.tmx")
	if !ok {
		log.error("Failed to load level1.tmx")
	}
	g.tilemap = tm

	player_init(&g.player, tm.spawn)

	g.hellbot_assets = hellbot_assets_load()
	g.hellbots = hellbots_spawn(g.tilemap.hellbot_spawns)

	g.weelbot_assets = weelbot_assets_load()
	g.weelbots = weelbots_spawn(g.tilemap.weelbot_spawns)

	g.insect_assets = insect_assets_load()
	g.insects = insects_spawn(g.tilemap.insect_spawns)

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

	tilemap_destroy(&g.tilemap)
	delete(g.hellbots)
	delete(g.weelbots)
	delete(g.insects)

	g.tilemap = tm
	g.player.spawn = tm.spawn
	player_reset(&g.player)
	g.hellbots = hellbots_spawn(tm.hellbot_spawns)
	g.weelbots = weelbots_spawn(tm.weelbot_spawns)
	g.insects = insects_spawn(tm.insect_spawns)
	g.game_over = false
}

update :: proc() {
	dt := rl.GetFrameTime()

	// Resolve which device is driving before anything reads input this frame.
	input_begin_frame()

	// Gameplay is frozen on the game-over screen; only the restart key is live.
	if g.game_over {
		if input_restart_pressed() {
			restart_game()
		}
	} else {
		update_world(dt)
	}

	update_camera()

	rl.BeginDrawing()
	rl.ClearBackground({40, 50, 70, 255})

	rl.BeginMode2D(g.camera)
	tilemap_draw(g.tilemap)
	hellbots_draw(g.hellbots, g.hellbot_assets)
	weelbots_draw(g.weelbots, g.weelbot_assets)
	insects_draw(g.insects, g.insect_assets)
	player_draw(g.player)
	hellbots_draw_flames(g.hellbots) // additive glow, drawn last so it reads on top
	rl.EndMode2D()

	draw_hud()
	if g.game_over {
		draw_game_over()
	} else {
		draw_cursor()
	}
	rl.DrawFPS(10, 10)
	rl.EndDrawing()

	free_all(context.temp_allocator)
}

// Advance one frame of simulation: player, enemies, and the combat between them.
update_world :: proc(dt: f32) {
	player_update(&g.player, g.tilemap, g.hellbots, g.weelbots, g.insects, g.camera, dt)

	// Stepping into an exit zone warps to the linked level; everything below
	// operates on this frame's (about-to-be-discarded) world, so bail out first.
	if target, ok := tilemap_player_exit(g.tilemap, g.player.box); ok {
		load_level(target)
		return
	}

	player_pos := player_center(g.player)
	for &hb in g.hellbots {
		hellbot_update(&hb, player_pos, g.tilemap, dt)
	}
	for &wb in g.weelbots {
		weelbot_update(&wb, player_pos, g.tilemap, g.camera, dt)
	}
	for &it in g.insects {
		insect_update(&it, player_pos, g.tilemap, g.camera, dt)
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
	player_apply_venom(&g.player, dt)

	if player_is_dead(g.player) {
		g.game_over = true
	}
}

// Restore the player and the whole hellbot pack to their level-start state.
restart_game :: proc() {
	player_reset(&g.player)
	hellbots_reset(g.hellbots, g.tilemap.hellbot_spawns)
	weelbots_reset(g.weelbots, g.tilemap.weelbot_spawns)
	insects_reset(g.insects, g.tilemap.insect_spawns)
	g.game_over = false
}

// Player health and aura bars, pinned to the top-left under the FPS counter.
draw_hud :: proc() {
	x, y, w, h: i32 = 10, 30, 200, 14
	frac := clamp(f32(g.player.hp) / PLAYER_MAX_HP, 0, 1)
	rl.DrawRectangle(x - 2, y - 2, w + 4, h + 4, {0, 0, 0, 160})
	rl.DrawRectangle(x, y, i32(f32(w) * frac), h, {60, 200, 80, 255})
	rl.DrawText(rl.TextFormat("HP %d/%d", i32(g.player.hp), i32(PLAYER_MAX_HP)), x + 6, y + 2, 10, rl.WHITE)

	// Aura shield bar, drawn just below HP in blue.
	ay := y + h + 4
	afrac := clamp(g.player.aura / AURA_MAX, 0, 1)
	rl.DrawRectangle(x - 2, ay - 2, w + 4, h + 4, {0, 0, 0, 160})
	rl.DrawRectangle(x, ay, i32(f32(w) * afrac), h, {70, 150, 240, 255})
	rl.DrawText(rl.TextFormat("AURA %d/%d", i32(g.player.aura), i32(AURA_MAX)), x + 6, ay + 2, 10, rl.WHITE)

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

// Full-screen death overlay with a restart prompt.
draw_game_over :: proc() {
	w := rl.GetScreenWidth()
	h := rl.GetScreenHeight()
	rl.DrawRectangle(0, 0, w, h, {0, 0, 0, 170})

	title: cstring = "YOU DIED"
	prompt: cstring = "Press R or Enter to restart"
	tsize: i32 = 64
	psize: i32 = 20
	tw := rl.MeasureText(title, tsize)
	pw := rl.MeasureText(prompt, psize)
	rl.DrawText(title, w / 2 - tw / 2, h / 2 - tsize, tsize, {230, 60, 50, 255})
	rl.DrawText(prompt, w / 2 - pw / 2, h / 2 + 12, psize, rl.RAYWHITE)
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

// In a web build, this is called when the browser changes size.
parent_window_size_changed :: proc(w, h: int) {
	rl.SetWindowSize(c.int(w), c.int(h))
}

shutdown :: proc() {
	player_destroy(&g.player)
	hellbots_destroy(g.hellbots, &g.hellbot_assets)
	weelbots_destroy(g.weelbots, &g.weelbot_assets)
	insects_destroy(g.insects, &g.insect_assets)
	tilemap_destroy(&g.tilemap)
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
