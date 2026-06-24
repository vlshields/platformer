package game

import "core:c"
import "core:log"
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
	camera:         rl.Camera2D,
}

g: Game

init :: proc() {
	g.run = true
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT})
	rl.InitWindow(WINDOW_W, WINDOW_H, "Platformer")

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

	g.camera = {
		zoom = CAMERA_ZOOM,
	}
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
	player_draw(g.player)
	hellbots_draw_flames(g.hellbots) // additive glow, drawn last so it reads on top
	rl.EndMode2D()

	draw_hud()
	if g.game_over {
		draw_game_over()
	}
	rl.DrawFPS(10, 10)
	rl.EndDrawing()

	free_all(context.temp_allocator)
}

// Advance one frame of simulation: player, enemies, and the combat between them.
update_world :: proc(dt: f32) {
	player_update(&g.player, g.tilemap, g.hellbots, g.weelbots, g.camera, dt)
	player_pos := player_center(g.player)
	for &hb in g.hellbots {
		hellbot_update(&hb, player_pos, g.tilemap, dt)
	}
	for &wb in g.weelbots {
		weelbot_update(&wb, player_pos, g.tilemap, g.camera, dt)
	}

	// Burn the player while they stand in any bot's flame cone.
	burning := false
	for hb in g.hellbots {
		if hellbot_flame_hits(hb, player_pos) {
			burning = true
			break
		}
	}
	player_apply_burn(&g.player, burning, dt)

	// Resolve weelbot laser bolts against the player.
	weelbots_hit_player(g.weelbots, &g.player)

	if player_is_dead(g.player) {
		g.game_over = true
	}
}

// Restore the player and the whole hellbot pack to their level-start state.
restart_game :: proc() {
	player_reset(&g.player)
	hellbots_reset(g.hellbots, g.tilemap.hellbot_spawns)
	weelbots_reset(g.weelbots, g.tilemap.weelbot_spawns)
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
