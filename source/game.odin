package game

import "core:c"
import "core:log"
import rl "vendor:raylib"

WINDOW_W :: 1280
WINDOW_H :: 720
CAMERA_ZOOM :: 3.0

Game :: struct {
	run:            bool,
	tilemap:        Tilemap,
	player:         Player,
	hellbots:       []Hellbot,
	hellbot_assets: Hellbot_Assets,
	camera:         rl.Camera2D,
}

g: Game

init :: proc() {
	g.run = true
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT})
	rl.InitWindow(WINDOW_W, WINDOW_H, "Platformer")

	tm, ok := tilemap_load("assets/maps/level1.tmx")
	if !ok {
		log.error("Failed to load level1.tmx")
	}
	g.tilemap = tm

	player_init(&g.player, tm.spawn)

	g.hellbot_assets = hellbot_assets_load()
	g.hellbots = hellbots_spawn(g.tilemap.hellbot_spawns)

	g.camera = {
		zoom = CAMERA_ZOOM,
	}
}

update :: proc() {
	dt := rl.GetFrameTime()

	player_update(&g.player, g.tilemap, g.camera, dt)
	player_pos := player_center(g.player)
	for &hb in g.hellbots {
		hellbot_update(&hb, player_pos, g.tilemap, dt)
	}
	update_camera()

	rl.BeginDrawing()
	rl.ClearBackground({40, 50, 70, 255})

	rl.BeginMode2D(g.camera)
	tilemap_draw(g.tilemap)
	hellbots_draw(g.hellbots, g.hellbot_assets)
	player_draw(g.player)
	hellbots_draw_flames(g.hellbots) // additive glow, drawn last so it reads on top
	rl.EndMode2D()

	rl.DrawFPS(10, 10)
	rl.EndDrawing()

	free_all(context.temp_allocator)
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

// In a web build, this is called when the browser changes size.
parent_window_size_changed :: proc(w, h: int) {
	rl.SetWindowSize(c.int(w), c.int(h))
}

shutdown :: proc() {
	player_destroy(&g.player)
	hellbots_destroy(g.hellbots, &g.hellbot_assets)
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
