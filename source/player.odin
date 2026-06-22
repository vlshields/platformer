package game

import "core:math"
import rl "vendor:raylib"

// The sprite sheets are 32x32 frames, but the character only fills part of each
// frame. The collision box is the tighter silhouette of the standing poses
// (~14 wide x 24 tall), with the feet sitting on the bottom edge of the frame.
// Drawing offsets map the box back onto the full frame.
FRAME_SIZE :: 32
HITBOX_W :: 14
HITBOX_H :: 24
HITBOX_OFFSET_X :: (FRAME_SIZE - HITBOX_W) / 2 // 9: box is horizontally centered in the frame
HITBOX_OFFSET_Y :: FRAME_SIZE - HITBOX_H // 8: feet on the frame's bottom edge

// Tuned in pixels/second; 1 world unit == 1 pixel, tiles are 16px.
MOVE_SPEED :: 110.0
GRAVITY :: 900.0
JUMP_SPEED :: 295.0 // ~3 tiles of jump height
MAX_FALL_SPEED :: 600.0
MAX_JUMPS :: 2 // ground jump + one air (double) jump
LAND_MIN_SPEED :: 200.0 // impact speed below which we skip the landing recovery

Anim_State :: enum {
	Idle,
	Run,
	Jump,
	Fall,
	Land,
}

Animation :: struct {
	texture: rl.Texture2D,
	frames:  int,
	fps:     f32,
	loop:    bool,
}

Bullet :: struct {
	pos:   rl.Vector2,
	vel:   rl.Vector2,
	alive: bool,
}

// A spark thrown off when a laser splashes against a solid tile. `life` counts
// down; the spark is free when it reaches zero.
Spark :: struct {
	pos:  rl.Vector2,
	vel:  rl.Vector2,
	life: f32,
}

Player :: struct {
	box:           rl.Rectangle, // collision box, in world pixels
	vel:           rl.Vector2,
	on_ground:     bool,
	facing_left:   bool,
	jumps_left:    int,
	state:         Anim_State,
	anim_time:     f32,
	anims:         [Anim_State]Animation,
	rifle:         rl.Texture2D,
	aim_angle:     f32, // degrees, screen-space (0 = right, +90 = down)
	fire_timer:    f32,
	gun_recoil:    f32, // 0..1 rifle recoil, spikes on fire and decays
	bullets:       [MAX_BULLETS]Bullet,
	sparks:        [MAX_SPARKS]Spark,
}

// Rifle overlay: pivot is on the frame's center column at the gun's centerline
// (measured from the sprite's opaque pixels, which span y[20..24]). It sits
// between the frame's mid-center (16,16) and bottom-center (16,32). The muzzle
// is at the right edge of the opaque pixels, so the barrel reaches ~12px out.
RIFLE_PIVOT_X :: 16
RIFLE_PIVOT_Y :: 22
RIFLE_BARREL_LEN :: 12
// Aim arc, measured from straight-forward. Total sweep is 2*AIM_LIMIT, kept
// just under 180 degrees so the gun never spins all the way around.
AIM_LIMIT :: 85.0

MAX_BULLETS :: 64
BULLET_SPEED :: 460.0
FIRE_COOLDOWN :: 0.14 // seconds between shots

// Each shot kicks the rifle: a normalized 0..1 recoil that spikes to 1 on fire
// and decays, driving a barrel-ward pushback and an upward muzzle climb in draw.
GUN_RECOIL_KICK :: 3.0 // peak pushback along the barrel, world px
GUN_RECOIL_ANGLE :: 11.0 // peak muzzle climb, degrees
GUN_RECOIL_DAMP :: 16.0 // higher == recoil settles faster

// Bullets render as glowing laser streaks (raylib has no particle system, so we
// draw a beam with line primitives): a translucent outer glow over a hot core.
LASER_LEN :: 9.0 // streak length trailing the bullet, world px
LASER_CORE_W :: 1.6
LASER_GLOW_W :: 3.5
LASER_GLOW_COLOR :: rl.Color{255, 90, 40, 90}
LASER_CORE_COLOR :: rl.Color{255, 230, 140, 255}

// Impact sparks: a quick burst sprayed back off the tile a laser hits.
MAX_SPARKS :: 128
SPARKS_PER_HIT :: 6
SPARK_SPEED :: 130.0 // px/s, scaled by a random 0.4..1.0 per spark
SPARK_LIFE :: 0.35 // seconds, scaled by a random 0.6..1.0 per spark
SPARK_SPREAD :: 60 // degrees either side of the rebound direction
SPARK_GRAVITY :: 420.0 // px/s^2, so sparks arc downward as they fade

// While the landing crouch plays, the rifle dips with the body and eases back up.
RIFLE_LAND_DROP :: 4.0 // peak downward offset, world px

player_init :: proc(p: ^Player, spawn: rl.Vector2) {
	p.anims[.Idle] = {rl.LoadTexture("assets/sprites/player/player_idle.png"), 8, 8, true}
	p.anims[.Run] = {rl.LoadTexture("assets/sprites/player/player_run.png"), 8, 12, true}
	p.anims[.Jump] = {rl.LoadTexture("assets/sprites/player/player_jump.png"), 4, 12, false}
	p.anims[.Fall] = {rl.LoadTexture("assets/sprites/player/player_falling.png"), 4, 10, false}
	p.anims[.Land] = {rl.LoadTexture("assets/sprites/player/player_land.png"), 12, 24, false}
	p.rifle = rl.LoadTexture("assets/sprites/player/player_rifle.png")

	// Spawn point is a Tiled "point": place the box so its feet rest there.
	p.box = {spawn.x - HITBOX_W / 2, spawn.y - HITBOX_H, HITBOX_W, HITBOX_H}
	p.state = .Idle
}

player_destroy :: proc(p: ^Player) {
	for anim in p.anims {
		rl.UnloadTexture(anim.texture)
	}
	rl.UnloadTexture(p.rifle)
}

player_update :: proc(p: ^Player, tm: Tilemap, camera: rl.Camera2D, dt: f32) {
	ground_at_start := p.on_ground
	if ground_at_start {
		p.jumps_left = MAX_JUMPS
	}

	// --- input ---
	dir: f32 = 0
	if rl.IsKeyDown(.LEFT) || rl.IsKeyDown(.A) {
		dir -= 1
	}
	if rl.IsKeyDown(.RIGHT) || rl.IsKeyDown(.D) {
		dir += 1
	}
	// While the landing animation is recovering, plant the player so it doesn't
	// slide. A jump can still cancel out of it (handled below).
	if player_land_active(p^) {
		dir = 0
	}
	p.vel.x = dir * MOVE_SPEED
	if dir != 0 {
		p.facing_left = dir < 0
	}

	jump_pressed := rl.IsKeyPressed(.SPACE) || rl.IsKeyPressed(.UP) || rl.IsKeyPressed(.W)
	jumped := false
	if jump_pressed && p.jumps_left > 0 {
		p.vel.y = -JUMP_SPEED
		p.jumps_left -= 1
		p.on_ground = false
		jumped = true
	}

	// --- physics ---
	p.vel.y = min(p.vel.y + GRAVITY * dt, MAX_FALL_SPEED)
	was_airborne := !p.on_ground
	impact_speed := p.vel.y // fall speed this frame, before collision zeroes it
	player_move_and_collide(p, tm, dt)
	player_clamp_to_map(p, tm)

	// Rifle recoil bleeds toward zero so each shot's kick is a brief snap.
	p.gun_recoil = math.lerp(p.gun_recoil, f32(0), min(GUN_RECOIL_DAMP * dt, 1))

	// Walking off a ledge spends the ground jump, leaving just the air jump.
	if ground_at_start && !p.on_ground && !jumped {
		p.jumps_left = min(p.jumps_left, MAX_JUMPS - 1)
	}

	// --- animation state ---
	hard_landing := was_airborne && p.on_ground && impact_speed > LAND_MIN_SPEED
	new_state := player_pick_state(p^, hard_landing)
	if new_state != p.state {
		p.state = new_state
		p.anim_time = 0
	} else {
		p.anim_time += dt
	}

	player_update_aim_and_fire(p, tm, camera, dt)
}

@(private = "file")
player_update_aim_and_fire :: proc(p: ^Player, tm: Tilemap, camera: rl.Camera2D, dt: f32) {
	p.fire_timer -= dt

	pivot := player_rifle_pivot(p^)
	mouse := rl.GetScreenToWorld2D(rl.GetMousePosition(), camera)
	mouse_is_left := mouse.x < pivot.x

	// Standing still and firing behind us swings the whole body around to face
	// the shot. (Only when planted: mid-run we keep facing our movement.)
	standing := p.on_ground && p.vel.x == 0
	if standing && rl.IsMouseButtonPressed(.LEFT) && mouse_is_left != p.facing_left {
		p.facing_left = mouse_is_left
	}

	// Aim the rifle at the cursor, clamped to the forward arc.
	forward: f32 = p.facing_left ? 180 : 0
	desired := math.to_degrees(math.atan2(mouse.y - pivot.y, mouse.x - pivot.x))
	delta := clamp(angle_norm(desired - forward), -AIM_LIMIT, AIM_LIMIT)
	p.aim_angle = forward + delta

	// Can only shoot with feet on the ground -- never while jumping or falling.
	if p.on_ground && rl.IsMouseButtonDown(.LEFT) && p.fire_timer <= 0 {
		player_fire(p)
		p.fire_timer = FIRE_COOLDOWN
	}

	player_update_bullets(p, tm, dt)
}

// World-space rifle pivot: the gun's centerline at the player's hands. During the
// landing crouch the pivot dips so the gun rides down with the compressed sprite.
@(private = "file")
player_rifle_pivot :: proc(p: Player) -> rl.Vector2 {
	return {
		p.box.x - HITBOX_OFFSET_X + RIFLE_PIVOT_X,
		p.box.y - HITBOX_OFFSET_Y + RIFLE_PIVOT_Y + player_rifle_land_drop(p),
	}
}

// Downward rifle offset over the landing animation: a single ease-in/out dip
// (sine bump) that mirrors the body compressing on impact and springing back.
@(private = "file")
player_rifle_land_drop :: proc(p: Player) -> f32 {
	if !player_land_active(p) {
		return 0
	}
	land := p.anims[.Land]
	t := p.anim_time / (f32(land.frames) / land.fps) // 0..1 across the anim
	return RIFLE_LAND_DROP * math.sin(t * math.PI)
}

@(private = "file")
player_fire :: proc(p: ^Player) {
	rad := math.to_radians(p.aim_angle)
	dir := rl.Vector2{math.cos(rad), math.sin(rad)}
	muzzle := player_rifle_pivot(p^) + dir * RIFLE_BARREL_LEN
	p.gun_recoil = 1 // full kick this shot; decays over the next frames
	for &b in p.bullets {
		if !b.alive {
			b = {pos = muzzle, vel = dir * BULLET_SPEED, alive = true}
			return
		}
	}
}

@(private = "file")
player_update_bullets :: proc(p: ^Player, tm: Tilemap, dt: f32) {
	map_w := tilemap_pixel_width(tm)
	map_h := tilemap_pixel_height(tm)
	for &b in p.bullets {
		if !b.alive {
			continue
		}
		b.pos += b.vel * dt
		tx := tile_floor(b.pos.x, f32(tm.tile_w))
		ty := tile_floor(b.pos.y, f32(tm.tile_h))
		if tilemap_is_solid(tm, tx, ty) {
			spawn_impact_sparks(p, b.pos, b.vel)
			b.alive = false
		} else if b.pos.x < 0 || b.pos.y < 0 || b.pos.x > map_w || b.pos.y > map_h {
			b.alive = false
		}
	}
	player_update_sparks(p, dt)
}

// Throw a fan of sparks back off the surface, centered on the laser's rebound
// (the reverse of its travel) and spread to either side.
@(private = "file")
spawn_impact_sparks :: proc(p: ^Player, at, incoming: rl.Vector2) {
	base := math.atan2(-incoming.y, -incoming.x) // rebound direction, radians
	spawned := 0
	for &s in p.sparks {
		if s.life > 0 {
			continue
		}
		ang := base + math.to_radians(f32(rl.GetRandomValue(-SPARK_SPREAD, SPARK_SPREAD)))
		spd := SPARK_SPEED * f32(rl.GetRandomValue(40, 100)) / 100
		s = {
			pos  = at,
			vel  = {math.cos(ang), math.sin(ang)} * spd,
			life = SPARK_LIFE * f32(rl.GetRandomValue(60, 100)) / 100,
		}
		spawned += 1
		if spawned >= SPARKS_PER_HIT {
			break
		}
	}
}

@(private = "file")
player_update_sparks :: proc(p: ^Player, dt: f32) {
	for &s in p.sparks {
		if s.life <= 0 {
			continue
		}
		s.life -= dt
		s.vel.y += SPARK_GRAVITY * dt
		s.pos += s.vel * dt
	}
}

@(private = "file")
angle_norm :: proc(a: f32) -> f32 {
	r := a
	for r > 180 {
		r -= 360
	}
	for r < -180 {
		r += 360
	}
	return r
}

player_draw :: proc(p: Player) {
	anim := p.anims[p.state]
	frame := int(p.anim_time * anim.fps)
	if anim.loop {
		frame %= anim.frames
	} else {
		frame = min(frame, anim.frames - 1)
	}

	src := rl.Rectangle{f32(frame * FRAME_SIZE), 0, FRAME_SIZE, FRAME_SIZE}
	if p.facing_left {
		src.width = -FRAME_SIZE
	}
	// Map the collision box back onto the full frame's top-left corner.
	dst := rl.Rectangle {
		p.box.x - HITBOX_OFFSET_X,
		p.box.y - HITBOX_OFFSET_Y,
		FRAME_SIZE,
		FRAME_SIZE,
	}
	rl.DrawTexturePro(anim.texture, src, dst, {}, 0, rl.WHITE)

	// Rifle overlay, rotated to the aim angle about its pivot. When facing left
	// we flip the frame vertically (and mirror the pivot's row) so the gun stays
	// upright instead of hanging upside down.
	rsrc := rl.Rectangle{0, 0, FRAME_SIZE, p.facing_left ? -FRAME_SIZE : FRAME_SIZE}
	rorigin := rl.Vector2 {
		RIFLE_PIVOT_X,
		p.facing_left ? FRAME_SIZE - RIFLE_PIVOT_Y : RIFLE_PIVOT_Y,
	}
	// Recoil: shove the gun back along its barrel and tip the muzzle up. The climb
	// flips sign with facing so the muzzle rises (not dips) on either side.
	rad := math.to_radians(p.aim_angle)
	back := rl.Vector2{math.cos(rad), math.sin(rad)} * (-GUN_RECOIL_KICK * p.gun_recoil)
	climb := (p.facing_left ? GUN_RECOIL_ANGLE : -GUN_RECOIL_ANGLE) * p.gun_recoil
	pivot := player_rifle_pivot(p)
	rdst := rl.Rectangle{pivot.x + back.x, pivot.y + back.y, FRAME_SIZE, FRAME_SIZE}
	rl.DrawTexturePro(p.rifle, rsrc, rdst, rorigin, p.aim_angle + climb, rl.WHITE)

	for b in p.bullets {
		if b.alive {
			draw_bullet_laser(b)
		}
	}

	// Impact sparks fade and shrink as their life runs out.
	for s in p.sparks {
		if s.life <= 0 {
			continue
		}
		t := clamp(s.life / SPARK_LIFE, 0, 1)
		color := LASER_CORE_COLOR
		color.a = u8(255 * t)
		rl.DrawCircleV(s.pos, 0.6 + t, color)
	}
}

// A laser bolt: a hot core line wrapped in a translucent glow, capped with a
// bright muzzle-side dot. Bullets fly at a fixed speed, so the unit direction is
// just the velocity over that speed.
@(private = "file")
draw_bullet_laser :: proc(b: Bullet) {
	dir := b.vel / BULLET_SPEED
	tail := b.pos - dir * LASER_LEN
	rl.DrawLineEx(tail, b.pos, LASER_GLOW_W, LASER_GLOW_COLOR)
	rl.DrawLineEx(tail, b.pos, LASER_CORE_W, LASER_CORE_COLOR)
	rl.DrawCircleV(b.pos, LASER_CORE_W, rl.WHITE)
}

player_center :: proc(p: Player) -> rl.Vector2 {
	return {p.box.x + p.box.width / 2, p.box.y + p.box.height / 2}
}

// --- internals ---------------------------------------------------------------

@(private = "file")
player_pick_state :: proc(p: Player, hard_landing: bool) -> Anim_State {
	if !p.on_ground {
		return p.vel.y < 0 ? .Jump : .Fall
	}
	// Just touched down hard: begin the (non-looping) landing recovery.
	if hard_landing {
		return .Land
	}
	// Stay in Land until it finishes (movement is frozen meanwhile), then settle.
	if player_land_active(p) {
		return .Land
	}
	return p.vel.x != 0 ? .Run : .Idle
}

@(private = "file")
player_land_active :: proc(p: Player) -> bool {
	if p.state != .Land {
		return false
	}
	land := p.anims[.Land]
	return p.anim_time < f32(land.frames) / land.fps
}

@(private = "file")
player_move_and_collide :: proc(p: ^Player, tm: Tilemap, dt: f32) {
	tw := f32(tm.tile_w)
	th := f32(tm.tile_h)

	// Horizontal axis.
	p.box.x += p.vel.x * dt
	if p.vel.x != 0 {
		ty0 := tile_floor(p.box.y, th)
		ty1 := tile_floor(p.box.y + p.box.height - 0.001, th)
		for ty in ty0 ..= ty1 {
			if p.vel.x > 0 {
				tx := tile_floor(p.box.x + p.box.width - 0.001, tw)
				if tilemap_is_solid(tm, tx, ty) {
					p.box.x = f32(tx) * tw - p.box.width
					p.vel.x = 0
					break
				}
			} else {
				tx := tile_floor(p.box.x, tw)
				if tilemap_is_solid(tm, tx, ty) {
					p.box.x = f32(tx + 1) * tw
					p.vel.x = 0
					break
				}
			}
		}
	}

	// Vertical axis.
	p.box.y += p.vel.y * dt
	p.on_ground = false
	tx0 := tile_floor(p.box.x, tw)
	tx1 := tile_floor(p.box.x + p.box.width - 0.001, tw)
	for tx in tx0 ..= tx1 {
		if p.vel.y > 0 {
			ty := tile_floor(p.box.y + p.box.height - 0.001, th)
			if tilemap_is_solid(tm, tx, ty) {
				p.box.y = f32(ty) * th - p.box.height
				p.vel.y = 0
				p.on_ground = true
				break
			}
		} else if p.vel.y < 0 {
			ty := tile_floor(p.box.y, th)
			if tilemap_is_solid(tm, tx, ty) {
				p.box.y = f32(ty + 1) * th
				p.vel.y = 0
				break
			}
		}
	}
}

@(private = "file")
player_clamp_to_map :: proc(p: ^Player, tm: Tilemap) {
	p.box.x = clamp(p.box.x, 0, tilemap_pixel_width(tm) - p.box.width)
	if p.box.y > tilemap_pixel_height(tm) {
		// Fell out of the world: respawn.
		p.box = {tm.spawn.x - HITBOX_W / 2, tm.spawn.y - HITBOX_H, HITBOX_W, HITBOX_H}
		p.vel = {}
	}
}

@(private = "file")
tile_floor :: proc(v, size: f32) -> int {
	return int(math.floor(v / size))
}
