package game

import "core:math"
import "core:strings"
import rl "vendor:raylib"

// The weelbot is a wheeled gunner: it rolls along the ground toward the player and
// snipes with a semi-automatic laser rifle. Unlike the hellbot's analytic flame
// cone, its shots are real projectiles, so they can miss or be dodged in flight.
// The rifle is a separate sprite overlaid on the body and rotated to track the
// player, exactly the way the player's own rifle is drawn.

WEELBOT_FRAME :: 32
WEELBOT_HITBOX_W :: 14
WEELBOT_HITBOX_H :: 18
WEELBOT_OFFSET_X :: (WEELBOT_FRAME - WEELBOT_HITBOX_W) / 2 // 9: box centered in frame
WEELBOT_OFFSET_Y :: WEELBOT_FRAME - WEELBOT_HITBOX_H // 14: feet on the frame's bottom edge

// Sprite sheets: idle/attack are single poses, the aggroed roll is a 5-frame loop.
WEELBOT_MOVE_FRAMES :: 5
WEELBOT_MOVE_FPS :: 12.0

// Movement: rolls a little quicker than the hellbot walks, under the same
// gravity/collision as the player.
WEELBOT_MOVE_SPEED :: 72.0
WEELBOT_GRAVITY :: 900.0
WEELBOT_MAX_FALL :: 600.0

// Aggro is sticky: once the player crosses SIGHT_RANGE the bot commits. ATTACK_RANGE
// is the firing distance, randomized per spawn by +/- RANGE_JITTER so a pack doesn't
// shoot in lockstep and so they hold slightly different standoffs.
WEELBOT_SIGHT_RANGE :: 340.0
WEELBOT_ATTACK_RANGE :: 160.0
WEELBOT_RANGE_JITTER :: 28 // +/- pixels

// Combat: a fragile bot that trades staying power for a fast trigger.
WEELBOT_MAX_HP :: 14
WEELBOT_DEATH_FRAMES :: 6
WEELBOT_DEATH_FPS :: 12.0
WEELBOT_FIRE_COOLDOWN :: 0.42 // seconds between shots (semi-auto, short cooldown)
WEELBOT_BULLET_DAMAGE :: 8
WEELBOT_BULLET_SPEED :: 380.0
WEELBOT_MAX_BULLETS :: 12 // in-flight bolts per bot
WEELBOT_ATTACK_POSE :: 0.16 // seconds the firing pose holds after a shot
WEELBOT_FLASH_TIME :: 0.12 // seconds the white hit-flash takes to fade

// Rifle overlay. The gun sprite's opaque pixels span x[12..26] y[21..26]; the pivot
// sits at the grip on the gun's centerline, and the barrel reaches the muzzle at the
// sprite's right edge. Mirrored across the frame's center column when facing left.
WEELBOT_GUN_PIVOT_X :: 14
WEELBOT_GUN_PIVOT_Y :: 23
WEELBOT_GUN_BARREL :: 12 // muzzle distance from the pivot, world px

// Each shot kicks the rifle back along its barrel and tips the muzzle up; the kick
// spikes to 1 on fire and decays.
WEELBOT_RECOIL_KICK :: 2.0 // peak pushback along the barrel, world px
WEELBOT_RECOIL_ANGLE :: 8.0 // peak muzzle climb, degrees
WEELBOT_RECOIL_DAMP :: 14.0 // higher == recoil settles faster

// Enemy laser palette: a cool green, distinct from the player's warm-yellow bolts.
WEELBOT_LASER_GLOW_COLOR :: rl.Color{120, 255, 140, 90}
WEELBOT_LASER_CORE_COLOR :: rl.Color{200, 255, 210, 255}

Weelbot_State :: enum {
	Idle, // no target acquired
	Move, // rolling toward the player
	Attack, // planted, holding the firing pose
	Dead, // playing the death animation, then removed
}

Weelbot :: struct {
	box:           rl.Rectangle, // collision box, in world pixels
	vel:           rl.Vector2,
	on_ground:     bool,
	facing_left:   bool,
	active:        bool,
	hp:            int,
	flash:         f32, // 1 on taking a hit, decays to 0 (white hit-flash)
	stun:          f32, // > 0 while flashbang-stunned: AI frozen until it counts down
	poison_timer:  f32, // > 0 while the poison cocktail's DOT is ticking down
	poison_tick:   f32, // counts down between poison damage ticks
	wave:          int, // spawn wave; enemies past wave 1 start dormant (inactive)
	spawn_fade:    f32, // > 0 while materializing in: sprite fades up under a shimmer
	state:         Weelbot_State,
	anim_time:     f32,
	aggro:         bool,
	attack_range:  f32, // this bot's randomized preferred firing distance
	fire_cooldown: f32, // > 0 while the trigger is locked out
	attack_pose:   f32, // > 0 while the firing pose holds after a shot
	aim_angle:     f32, // degrees, absolute; the gun tracks the player each frame
	gun_recoil:    f32, // 0..1 rifle recoil, spikes on fire and decays
	bullets:       [WEELBOT_MAX_BULLETS]Bullet,
}

// Textures are shared across every weelbot, so they live in one holder rather than
// being reloaded per instance.
Weelbot_Assets :: struct {
	idle:         rl.Texture2D,
	move:         rl.Texture2D,
	attack:       rl.Texture2D,
	death:        rl.Texture2D,
	gun:          rl.Texture2D,
	flash_shader: rl.Shader,
	flash_loc:    i32, // location of the shader's `flash` uniform
}

weelbot_assets_load :: proc() -> Weelbot_Assets {
	// Reuse the hellbot's generic hit-flash shader source (blends toward white by
	// `flash`); each enemy keeps its own shader instance for clean ownership.
	shader := rl.LoadShaderFromMemory(nil, strings.clone_to_cstring(HELLBOT_FLASH_FS, context.temp_allocator))
	return {
		idle = rl.LoadTexture("assets/sprites/enemies/enemy_weelbot_idle.png"),
		move = rl.LoadTexture("assets/sprites/enemies/enemy_weelbot_agroed.png"),
		attack = rl.LoadTexture("assets/sprites/enemies/enemy_weelbot_attacking.png"),
		death = rl.LoadTexture("assets/sprites/enemies/enemy_weelbot_death.png"),
		gun = rl.LoadTexture("assets/sprites/enemies/weelbot_gun.png"),
		flash_shader = shader,
		flash_loc = rl.GetShaderLocation(shader, "flash"),
	}
}

weelbots_spawn :: proc(spawns: []Spawn_Point, allocator := context.allocator) -> []Weelbot {
	wbs := make([]Weelbot, len(spawns), allocator)
	weelbots_reset(wbs, spawns)
	return wbs
}

// (Re)initialize each bot at its spawn point: full health, idle, with a freshly
// randomized standoff range and a desynced first shot. Used both on first spawn and
// to restore the pack when the level restarts. Bots past wave 1 sit dormant
// (inactive) until the game wakes their wave.
weelbots_reset :: proc(wbs: []Weelbot, spawns: []Spawn_Point) {
	for s, i in spawns {
		if i >= len(wbs) {
			break
		}
		jitter := f32(rl.GetRandomValue(-WEELBOT_RANGE_JITTER, WEELBOT_RANGE_JITTER))
		wbs[i] = Weelbot {
			// Spawn point is a Tiled "point": place the box so its feet rest there.
			box           = {s.pos.x - WEELBOT_HITBOX_W / 2, s.pos.y - WEELBOT_HITBOX_H, WEELBOT_HITBOX_W, WEELBOT_HITBOX_H},
			wave          = s.wave,
			active        = s.wave <= 1,
			hp            = WEELBOT_MAX_HP,
			attack_range  = WEELBOT_ATTACK_RANGE + jitter,
			// Desync packs so they don't all fire on the same frame.
			fire_cooldown = f32(rl.GetRandomValue(0, 100)) / 100 * WEELBOT_FIRE_COOLDOWN,
			state         = .Idle,
		}
	}
}

weelbots_destroy :: proc(wbs: []Weelbot, assets: ^Weelbot_Assets) {
	rl.UnloadTexture(assets.idle)
	rl.UnloadTexture(assets.move)
	rl.UnloadTexture(assets.attack)
	rl.UnloadTexture(assets.death)
	rl.UnloadTexture(assets.gun)
	rl.UnloadShader(assets.flash_shader)
	delete(wbs)
}

// Knock `amount` off this bot's health; crossing zero kicks off the death
// animation (which plays once, then the bot deactivates). Its in-flight bolts are
// left to expire on their own so a kill doesn't blink away shots already on the way.
// Returns true on the killing blow so the caller can pay out the kill reward.
weelbot_damage :: proc(wb: ^Weelbot, amount: int) -> (killed: bool) {
	if wb.state == .Dead || !wb.active {
		return false
	}
	wb.hp -= amount
	wb.flash = 1 // pop the white hit-flash
	if wb.hp <= 0 {
		wb.hp = 0
		wb.state = .Dead
		rl.PlaySound(sfx.enemy_dies)
		wb.anim_time = 0
		wb.vel.x = 0
		killed = true
	}
	return killed
}

weelbot_update :: proc(wb: ^Weelbot, target: rl.Vector2, tm: Tilemap, cam: rl.Camera2D, dt: f32) {
	// A retired bot is inactive, but its bolts keep flying until they land or expire.
	if !wb.active {
		weelbot_update_bullets(wb, tm, dt)
		return
	}

	// The hit-flash fades regardless of state (it can fire on the killing blow).
	wb.flash = max(0, wb.flash - dt / WEELBOT_FLASH_TIME)
	wb.spawn_fade = max(0, wb.spawn_fade - dt)

	// Dead: stop fighting, fall to rest, play the death clip out, then retire. Its
	// bolts keep flying so a kill doesn't blink away shots already on the way.
	if wb.state == .Dead {
		wb.vel.x = 0
		wb.vel.y = min(wb.vel.y + WEELBOT_GRAVITY * dt, WEELBOT_MAX_FALL)
		wb.on_ground = tilemap_move_box(&wb.box, &wb.vel, tm, dt)
		wb.anim_time += dt
		weelbot_update_bullets(wb, tm, dt)
		if wb.anim_time >= f32(WEELBOT_DEATH_FRAMES) / WEELBOT_DEATH_FPS {
			wb.active = false
		}
		return
	}

	// Stunned by a flashbang: freeze the AI and hold position (gravity still settles
	// it), but let shots already in the air keep flying until the daze wears off.
	if wb.stun > 0 {
		wb.stun = max(0, wb.stun - dt)
		wb.vel.x = 0
		wb.vel.y = min(wb.vel.y + WEELBOT_GRAVITY * dt, WEELBOT_MAX_FALL)
		wb.on_ground = tilemap_move_box(&wb.box, &wb.vel, tm, dt)
		weelbot_update_bullets(wb, tm, dt)
		return
	}

	wb.fire_cooldown = max(0, wb.fire_cooldown - dt)
	wb.attack_pose = max(0, wb.attack_pose - dt)
	// Recoil bleeds toward zero so each shot's kick is a brief snap.
	wb.gun_recoil = math.lerp(wb.gun_recoil, f32(0), min(WEELBOT_RECOIL_DAMP * dt, 1))

	center := weelbot_center(wb^)
	to_target := target - center
	dist_sq := to_target.x * to_target.x + to_target.y * to_target.y

	// Aggro requires both line-of-sight range and that the bot is actually on screen:
	// a bot lurking offscreen stays dormant and won't chase the player it can't see.
	// Aggro is sticky, so once awake it keeps pursuing even if it later rolls offscreen.
	if !wb.aggro && dist_sq <= WEELBOT_SIGHT_RANGE * WEELBOT_SIGHT_RANGE {
		if rl.CheckCollisionRecs(wb.box, camera_view_bounds(cam)) {
			wb.aggro = true
		}
	}

	// Close the horizontal gap until within the standoff range, then plant.
	move_dir: f32 = 0
	if wb.aggro {
		wb.facing_left = to_target.x < 0
		if abs(to_target.x) > wb.attack_range {
			move_dir = to_target.x < 0 ? -1 : 1
		}
	}

	// Ledge-aware: a grounded bot won't roll past the edge of its platform, so it
	// holds at the brink instead of rolling off to chase the player into a pit.
	if move_dir != 0 && wb.on_ground && !tilemap_ground_ahead(tm, wb.box, move_dir) {
		move_dir = 0
	}

	// Physics: gravity, then sweep the box against the tilemap.
	wb.vel.x = move_dir * WEELBOT_MOVE_SPEED
	wb.vel.y = min(wb.vel.y + WEELBOT_GRAVITY * dt, WEELBOT_MAX_FALL)
	wb.on_ground = tilemap_move_box(&wb.box, &wb.vel, tm, dt)

	// Aim the rifle: track the player while aggroed, else rest pointing forward.
	pivot := weelbot_gun_pivot(wb^)
	if wb.aggro {
		wb.aim_angle = math.to_degrees(math.atan2(target.y - pivot.y, target.x - pivot.x))
	} else {
		wb.aim_angle = wb.facing_left ? 180 : 0
	}

	// Fire when aggroed, the target sits within range, and the trigger is free.
	if wb.aggro && dist_sq <= wb.attack_range * wb.attack_range && wb.fire_cooldown <= 0 {
		weelbot_fire(wb)
		wb.fire_cooldown = WEELBOT_FIRE_COOLDOWN
		wb.attack_pose = WEELBOT_ATTACK_POSE
	}

	// Animation: the firing pose wins, then rolling, then resting.
	new_state := weelbot_pick_state(wb.attack_pose > 0, move_dir != 0)
	if new_state != wb.state {
		wb.state = new_state
		wb.anim_time = 0
	} else {
		wb.anim_time += dt
	}

	weelbot_update_bullets(wb, tm, dt)
}

@(private = "file")
weelbot_pick_state :: proc(firing, moving: bool) -> Weelbot_State {
	if firing {
		return .Attack
	}
	if moving {
		return .Move
	}
	return .Idle
}

@(private = "file")
weelbot_fire :: proc(wb: ^Weelbot) {
	rad := math.to_radians(wb.aim_angle)
	dir := rl.Vector2{math.cos(rad), math.sin(rad)}
	muzzle := weelbot_gun_pivot(wb^) + dir * WEELBOT_GUN_BARREL
	wb.gun_recoil = 1 // full kick this shot; decays over the next frames
	rl.PlaySound(sfx.weelbot_fire)
	for &b in wb.bullets {
		if !b.alive {
			b = {pos = muzzle, vel = dir * WEELBOT_BULLET_SPEED, alive = true}
			return
		}
	}
}

// Advance every live bolt, retiring it when it strikes a solid tile or leaves the
// map. Collision with the player is resolved separately (see weelbots_hit_player)
// so the bolt can carry the player pointer-free update signature.
@(private = "file")
weelbot_update_bullets :: proc(wb: ^Weelbot, tm: Tilemap, dt: f32) {
	map_w := tilemap_pixel_width(tm)
	map_h := tilemap_pixel_height(tm)
	for &b in wb.bullets {
		if !b.alive {
			continue
		}
		b.pos += b.vel * dt
		tx := int(math.floor(b.pos.x / f32(tm.tile_w)))
		ty := int(math.floor(b.pos.y / f32(tm.tile_h)))
		if tilemap_is_solid(tm, tx, ty) {
			b.alive = false
		} else if b.pos.x < 0 || b.pos.y < 0 || b.pos.x > map_w || b.pos.y > map_h {
			b.alive = false
		}
	}
}

// Test every bot's live bolts against the player, dealing damage on the first hit
// from each bolt. Damage is a no-op while the player is invulnerable (mid-dash), but
// the bolt is still consumed so it doesn't punch through. Mirrors how player bullets
// resolve against hellbots, kept on the game side so the bot update stays decoupled.
weelbots_hit_player :: proc(wbs: []Weelbot, p: ^Player) {
	for &wb in wbs {
		for &b in wb.bullets {
			// A reflected bolt belongs to the player now; it's resolved against
			// enemies elsewhere and never bites its bouncer.
			if !b.alive || b.reflected {
				continue
			}
			if rl.CheckCollisionPointRec(b.pos, p.box) {
				// A Daring Dash bounces the bolt back instead of eating it.
				if player_try_reflect(p, &b) {
					continue
				}
				player_damage(p, WEELBOT_BULLET_DAMAGE)
				b.alive = false
			}
		}
	}
}

weelbots_draw :: proc(wbs: []Weelbot, assets: Weelbot_Assets) {
	for wb in wbs {
		// In-flight bolts outlive the bot, so draw them even once it's inactive.
		for b in wb.bullets {
			if b.alive {
				weelbot_draw_laser(b)
			}
		}
		if !wb.active {
			continue
		}

		tex: rl.Texture2D
		frames := 1
		fps: f32 = 1
		loop := true
		switch wb.state {
		case .Dead:
			tex, frames, fps, loop = assets.death, WEELBOT_DEATH_FRAMES, WEELBOT_DEATH_FPS, false
		case .Move:
			tex, frames, fps = assets.move, WEELBOT_MOVE_FRAMES, WEELBOT_MOVE_FPS
		case .Attack:
			tex = assets.attack
		case .Idle:
			tex = assets.idle
		}

		frame := int(wb.anim_time * fps)
		if loop {
			frame %= frames
		} else {
			frame = min(frame, frames - 1)
		}
		src := rl.Rectangle{f32(frame * WEELBOT_FRAME), 0, WEELBOT_FRAME, WEELBOT_FRAME}
		if wb.facing_left {
			src.width = -WEELBOT_FRAME
		}
		dst := rl.Rectangle {
			wb.box.x - WEELBOT_OFFSET_X,
			wb.box.y - WEELBOT_OFFSET_Y,
			WEELBOT_FRAME,
			WEELBOT_FRAME,
		}

		tint := spawn_fade_tint(wb.spawn_fade)

		// Route a flashing bot through the hit-flash shader; the uniform must be set
		// per bot, and Begin/EndShaderMode flush the batch so values don't bleed.
		if wb.flash > 0 {
			flash := wb.flash
			rl.SetShaderValue(assets.flash_shader, assets.flash_loc, &flash, .FLOAT)
			rl.BeginShaderMode(assets.flash_shader)
			rl.DrawTexturePro(tex, src, dst, {}, 0, tint)
			rl.EndShaderMode()
		} else if poison_overlay_begin(wb.poison_timer) {
			rl.DrawTexturePro(tex, src, dst, {}, 0, tint)
			rl.EndShaderMode()
		} else {
			rl.DrawTexturePro(tex, src, dst, {}, 0, tint)
		}
		if wb.spawn_fade > 0 {
			spawn_shimmer_draw(dst, wb.spawn_fade)
		}

		// The rifle is part of the body, so it rides along while alive but vanishes
		// with the death animation, which is a self-contained clip.
		if wb.state != .Dead {
			weelbot_draw_gun(wb, assets.gun)
		}

		// A slim health bar floats above any bot that's hurt but still alive.
		if wb.state != .Dead && wb.hp < WEELBOT_MAX_HP {
			weelbot_draw_health(wb)
		}

		// Dazed sparks circle a flashbang-stunned bot.
		if wb.stun > 0 {
			draw_stun_marker(wb.box, FLASHBANG_STUN - wb.stun)
		}
	}
}

// The rifle overlay, rotated to the aim angle about its pivot -- the same scheme as
// the player's gun. Facing left flips the frame vertically (and mirrors the pivot's
// row) so the gun stays upright instead of hanging upside down; the pivot's column
// mirrors across the frame center so the grip lands at the bot's far hand.
@(private = "file")
weelbot_draw_gun :: proc(wb: Weelbot, gun: rl.Texture2D) {
	gsrc := rl.Rectangle{0, 0, WEELBOT_FRAME, wb.facing_left ? -WEELBOT_FRAME : WEELBOT_FRAME}
	gorigin := rl.Vector2 {
		WEELBOT_GUN_PIVOT_X,
		wb.facing_left ? WEELBOT_FRAME - WEELBOT_GUN_PIVOT_Y : WEELBOT_GUN_PIVOT_Y,
	}
	// Recoil: shove the gun back along its barrel and tip the muzzle up. The climb
	// flips sign with facing so the muzzle rises (not dips) on either side.
	rad := math.to_radians(wb.aim_angle)
	back := rl.Vector2{math.cos(rad), math.sin(rad)} * (-WEELBOT_RECOIL_KICK * wb.gun_recoil)
	climb := (wb.facing_left ? WEELBOT_RECOIL_ANGLE : -WEELBOT_RECOIL_ANGLE) * wb.gun_recoil
	pivot := weelbot_gun_pivot(wb)
	gdst := rl.Rectangle{pivot.x + back.x, pivot.y + back.y, WEELBOT_FRAME, WEELBOT_FRAME}
	rl.DrawTexturePro(gun, gsrc, gdst, gorigin, wb.aim_angle + climb, spawn_fade_tint(wb.spawn_fade))
}

// World-space rifle pivot: the gun's grip at the bot's hands. The column mirrors
// across the frame center when facing left so the grip tracks the flipped body.
@(private = "file")
weelbot_gun_pivot :: proc(wb: Weelbot) -> rl.Vector2 {
	col := f32(wb.facing_left ? WEELBOT_FRAME - WEELBOT_GUN_PIVOT_X : WEELBOT_GUN_PIVOT_X)
	return {wb.box.x - WEELBOT_OFFSET_X + col, wb.box.y - WEELBOT_OFFSET_Y + WEELBOT_GUN_PIVOT_Y}
}

// A green laser bolt: a hot core line wrapped in a translucent glow, capped with a
// bright muzzle-side dot. Mirrors the player's bolt, recolored to read as enemy fire.
@(private = "file")
weelbot_draw_laser :: proc(b: Bullet) {
	// Reflected bolts fly at a boosted speed, so normalize by the speed they're
	// actually moving at to keep the streak the right length.
	spd := WEELBOT_BULLET_SPEED * (b.reflected ? f32(REFLECT_SPEED_BOOST) : 1)
	dir := b.vel / spd
	tail := b.pos - dir * LASER_LEN
	glow := b.reflected ? REFLECT_GLOW_COLOR : WEELBOT_LASER_GLOW_COLOR
	core := b.reflected ? REFLECT_CORE_COLOR : WEELBOT_LASER_CORE_COLOR
	rl.DrawLineEx(tail, b.pos, LASER_GLOW_W, glow)
	rl.DrawLineEx(tail, b.pos, LASER_CORE_W, core)
	rl.DrawCircleV(b.pos, LASER_CORE_W, rl.WHITE)
}

@(private = "file")
weelbot_draw_health :: proc(wb: Weelbot) {
	w: f32 = WEELBOT_FRAME
	h: f32 = 3
	x := wb.box.x + wb.box.width / 2 - w / 2
	y := wb.box.y - WEELBOT_OFFSET_Y - 4
	frac := clamp(f32(wb.hp) / WEELBOT_MAX_HP, 0, 1)
	rl.DrawRectangleRec({x - 1, y - 1, w + 2, h + 2}, {0, 0, 0, 180})
	rl.DrawRectangleRec({x, y, w * frac, h}, {220, 60, 40, 255})
}

weelbot_center :: proc(wb: Weelbot) -> rl.Vector2 {
	return {wb.box.x + wb.box.width / 2, wb.box.y + wb.box.height / 2}
}
