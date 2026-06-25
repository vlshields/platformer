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
MOVE_SPEED :: 250.0
GRAVITY :: 800.0
JUMP_SPEED :: 295.0 // ~3 tiles of jump height
MAX_FALL_SPEED :: 600.0
MAX_JUMPS :: 2 // ground jump + one air (double) jump
LAND_MIN_SPEED :: 200.0 // impact speed below which we skip the landing recovery

PLAYER_MAX_HP :: 75
BULLET_DAMAGE :: 4 // each laser bolt's bite out of an enemy's health

// Aura shield: a regenerating buffer that soaks damage before it reaches HP.
// Overflow past the aura spills into HP. HP itself never regenerates -- only the
// aura does, after a quiet spell with no incoming damage. The recharge delay is
// longer when a hit drops the aura all the way to empty (a "break").
AURA_MAX :: 50
AURA_REGEN_RATE :: 25.0 // aura points restored per second once recharging
AURA_REGEN_DELAY :: 2.0 // seconds of no damage before a partial aura recharges
AURA_BROKEN_DELAY :: 4.0 // seconds before a fully-broken aura recharges

// Dash: a brief horizontal burst that grants invulnerability for its whole
// duration, then locks out behind a cooldown. The dash is flat -- gravity is
// suspended while it runs -- so it reads as a clean lunge in air or on ground.
DASH_SPEED :: 410.0 // px/s, ~3.3x walk speed
DASH_DURATION :: 0.26 // seconds the burst (and its i-frames) lasts
DASH_COOLDOWN :: 0.7 // seconds before another dash is allowed

Anim_State :: enum {
	Idle,
	Run,
	Jump,
	Fall,
	Land,
	Dash,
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

// A frozen echo of the player sprite, dropped along the dash path. Each one
// fades from a cool tint to nothing over its `life`, forming the dash trail.
Afterimage :: struct {
	texture:     rl.Texture2D,
	frame:       int,
	pos:         rl.Vector2, // draw top-left, already in frame space
	facing_left: bool,
	life:        f32,
}

Player :: struct {
	box:           rl.Rectangle, // collision box, in world pixels
	spawn:         rl.Vector2, // respawn point (feet), in world pixels
	hp:            int,
	aura:          f32, // shield buffer, 0..AURA_MAX; soaks damage before HP
	aura_delay:    f32, // > 0 while the aura is locked out of recharging
	burn_tick:     f32, // counts down between flamethrower damage ticks
	venom_timer:   f32, // > 0 while insect poison is ticking down
	venom_tick:    f32, // counts down between poison damage ticks
	vel:           rl.Vector2,
	on_ground:     bool,
	facing_left:   bool,
	jumps_left:    int,
	state:         Anim_State,
	anim_time:     f32,
	anims:         [Anim_State]Animation,
	rifle:         rl.Texture2D,
	aim_angle:     f32, // degrees, screen-space (0 = right, +90 = down); derived each frame
	aim_vert:      f32, // held aim as a tilt off forward (+ = up), clamped to the arc
	fire_timer:    f32,
	gun_recoil:    f32, // 0..1 rifle recoil, spikes on fire and decays
	bullets:       [MAX_BULLETS]Bullet,
	sparks:        [MAX_SPARKS]Spark,
	dash_timer:    f32, // > 0 while the dash burst is active
	dash_cooldown: f32, // > 0 while the dash is locked out
	dash_dir:      f32, // -1 or +1, the locked direction of the active dash
	invuln_timer:  f32, // > 0 while the player cannot take damage
	afterimages:   [MAX_AFTERIMAGES]Afterimage,
	afterimage_t:  f32, // counts down to the next trail echo while dashing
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

// Aiming aid: a thin guide line from the muzzle along the current aim, capped
// with a reticle ring. Shown for both mouse and gamepad (it replaces the OS
// cursor entirely) so the player always reads the rifle's heading the same way.
AIM_AID_LEN :: 100.0 // guide-line length out from the muzzle, world px
AIM_AID_COLOR :: rl.Color{255, 230, 140, 120} // dim tint of the laser core
AIM_RETICLE_R :: 4.0 // reticle ring radius, world px

// Impact sparks: a quick burst sprayed back off the tile a laser hits.
MAX_SPARKS :: 128
SPARKS_PER_HIT :: 6
SPARK_SPEED :: 130.0 // px/s, scaled by a random 0.4..1.0 per spark
SPARK_LIFE :: 0.35 // seconds, scaled by a random 0.6..1.0 per spark
SPARK_SPREAD :: 60 // degrees either side of the rebound direction
SPARK_GRAVITY :: 420.0 // px/s^2, so sparks arc downward as they fade

// Dash trail: echoes of the player sprite spaced along the lunge, each fading
// from a cool tint to clear. Raylib has no particle system, so these are just
// faded re-draws of the current animation frame (cf. the laser/spark code).
MAX_AFTERIMAGES :: 24
AFTERIMAGE_LIFE :: 0.26 // seconds an echo takes to fade out
AFTERIMAGE_INTERVAL :: 0.02 // seconds between echoes while dashing
AFTERIMAGE_TINT :: rl.Color{120, 200, 255, 170} // peak (cool blue) tint, scaled by life

// While the landing crouch plays, the rifle dips with the body and eases back up.
RIFLE_LAND_DROP :: 4.0 // peak downward offset, world px

player_init :: proc(p: ^Player, spawn: rl.Vector2) {
	p.anims[.Idle] = {rl.LoadTexture("assets/sprites/player/player_idle.png"), 8, 8, true}
	p.anims[.Run] = {rl.LoadTexture("assets/sprites/player/player_run.png"), 8, 12, true}
	p.anims[.Jump] = {rl.LoadTexture("assets/sprites/player/player_jump.png"), 4, 12, false}
	p.anims[.Fall] = {rl.LoadTexture("assets/sprites/player/player_falling.png"), 4, 10, false}
	p.anims[.Land] = {rl.LoadTexture("assets/sprites/player/player_land.png"), 12, 24, false}
	// 8 frames played once across the dash burst: 8 / DASH_DURATION ~= 30.8 fps, so
	// the clip lands on its final pose right as the burst ends.
	p.anims[.Dash] = {rl.LoadTexture("assets/sprites/player/player_dash.png"), 8, 31, false}
	p.rifle = rl.LoadTexture("assets/sprites/player/player_rifle.png")

	// Spawn point is a Tiled "point": place the box so its feet rest there.
	p.spawn = spawn
	p.box = {spawn.x - HITBOX_W / 2, spawn.y - HITBOX_H, HITBOX_W, HITBOX_H}
	p.hp = PLAYER_MAX_HP
	p.aura = AURA_MAX
	p.state = .Idle
}

// Restore the player to a clean starting state at the spawn point: full health,
// no in-flight bullets/sparks/trail, all timers cleared. Used to (re)start a run.
player_reset :: proc(p: ^Player) {
	p.box = {p.spawn.x - HITBOX_W / 2, p.spawn.y - HITBOX_H, HITBOX_W, HITBOX_H}
	p.vel = {}
	p.hp = PLAYER_MAX_HP
	p.aura = AURA_MAX
	p.aura_delay = 0
	p.burn_tick = 0
	p.venom_timer = 0
	p.venom_tick = 0
	p.state = .Idle
	p.jumps_left = MAX_JUMPS
	p.fire_timer = 0
	p.gun_recoil = 0
	p.dash_timer = 0
	p.dash_cooldown = 0
	p.invuln_timer = 0
	p.afterimage_t = 0
	p.bullets = {}
	p.sparks = {}
	p.afterimages = {}
}

// Take a hit. Damage is ignored while invulnerable (e.g. mid-dash). The aura
// shield soaks the blow first; only what spills past it bites into HP, which
// clamps down to zero (the game-over check in update() acts on the death). Any
// damage stalls the aura's recharge -- longer if this hit broke it outright.
player_damage :: proc(p: ^Player, amount: int) {
	if player_is_invulnerable(p^) {
		return
	}
	remaining := f32(amount)
	absorbed := min(p.aura, remaining)
	p.aura -= absorbed
	remaining -= absorbed
	if remaining > 0 {
		p.hp = max(0, p.hp - int(remaining))
	}
	p.aura_delay = p.aura <= 0 ? AURA_BROKEN_DELAY : AURA_REGEN_DELAY
}

// Tick the aura's recharge. After AURA_*_DELAY seconds clear of damage, the aura
// refills at a steady rate up to its cap. HP is never touched here.
player_update_aura :: proc(p: ^Player, dt: f32) {
	if p.aura_delay > 0 {
		p.aura_delay = max(0, p.aura_delay - dt)
		return
	}
	if p.aura < AURA_MAX {
		p.aura = min(AURA_MAX, p.aura + AURA_REGEN_RATE * dt)
	}
}

player_is_dead :: proc(p: Player) -> bool {
	return p.hp <= 0
}

// Apply standing-in-fire damage. While burning (and not shielded), tick a fixed
// bite of damage at a steady interval rather than every frame, so DPS is stable
// regardless of framerate. The timer resets out of the fire so re-entry stings
// immediately.
player_apply_burn :: proc(p: ^Player, burning: bool, dt: f32) {
	if !burning || player_is_invulnerable(p^) {
		p.burn_tick = 0
		return
	}
	p.burn_tick -= dt
	if p.burn_tick <= 0 {
		player_damage(p, HELLBOT_FLAME_TICK_DAMAGE)
		p.burn_tick = HELLBOT_FLAME_TICK_INTERVAL
	}
}

// Take an insect's venom glob. The impact bite is soaked by the aura like any
// hit. The lingering poison, though, only takes hold if the shield was down on
// impact ("if the shield is active, the DOT does not occur") -- a raised aura
// keeps the venom out of the bloodstream entirely. A fresh hit refreshes the
// poison's duration rather than stacking.
player_hit_by_venom :: proc(p: ^Player) {
	if player_is_invulnerable(p^) {
		return
	}
	shielded := p.aura > 0
	player_damage(p, INSECT_VENOM_IMPACT_DAMAGE)
	if !shielded {
		p.venom_timer = INSECT_VENOM_DOT_DURATION
		p.venom_tick = INSECT_VENOM_DOT_INTERVAL
	}
}

// Tick the venom poison. It bites a fixed bite of damage at a steady interval and
// bypasses the aura (it's already in the blood), straight into HP. I-frames (a
// dash) pause the bite but don't cure it. HP never drops the player below the
// game-over check, which acts on the death in update().
player_apply_venom :: proc(p: ^Player, dt: f32) {
	if p.venom_timer <= 0 {
		return
	}
	p.venom_timer = max(0, p.venom_timer - dt)
	if player_is_invulnerable(p^) {
		return
	}
	p.venom_tick -= dt
	if p.venom_tick <= 0 {
		p.hp = max(0, p.hp - INSECT_VENOM_DOT_DAMAGE)
		p.venom_tick = INSECT_VENOM_DOT_INTERVAL
	}
}

player_destroy :: proc(p: ^Player) {
	for anim in p.anims {
		rl.UnloadTexture(anim.texture)
	}
	rl.UnloadTexture(p.rifle)
}

player_update :: proc(p: ^Player, tm: Tilemap, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, camera: rl.Camera2D, dt: f32) {
	ground_at_start := p.on_ground
	if ground_at_start {
		p.jumps_left = MAX_JUMPS
	}

	// --- input ---
	dir := input_move_x() // [-1, 1]; analog from the left stick, full tilt on keys
	// While the landing animation is recovering, plant the player so it doesn't
	// slide. A jump can still cancel out of it (handled below).
	if player_land_active(p^) {
		dir = 0
	}

	// --- dash ---
	dashing := player_update_dash(p, dir, dt)
	if dashing {
		// The dash overrides walk control: a fixed burst along its locked direction.
		p.vel.x = p.dash_dir * DASH_SPEED
		p.facing_left = p.dash_dir < 0
	} else {
		p.vel.x = dir * MOVE_SPEED
		if dir != 0 {
			p.facing_left = dir < 0
		}
	}

	jump_pressed := input_jump_pressed()
	jumped := false
	if jump_pressed && p.jumps_left > 0 && !dashing {
		p.vel.y = -JUMP_SPEED
		p.jumps_left -= 1
		p.on_ground = false
		jumped = true
	}

	// --- physics ---
	// A dash is flat: gravity is suspended and vertical motion pinned to zero so
	// the lunge holds a straight line in mid-air.
	if dashing {
		p.vel.y = 0
	} else {
		p.vel.y = min(p.vel.y + GRAVITY * dt, MAX_FALL_SPEED)
	}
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
	new_state := player_pick_state(p^, hard_landing, dashing)
	if new_state != p.state {
		p.state = new_state
		p.anim_time = 0
	} else {
		p.anim_time += dt
	}

	player_update_trail(p, dashing, dt)
	player_update_aura(p, dt)
	player_update_aim_and_fire(p, tm, hellbots, weelbots, insects, camera, dt)
}

// Advance dash and invulnerability timers and start a new dash on key press.
// Returns whether the dash burst is active this frame. SHIFT dashes along the
// movement input, or the way we face when there's no input; either way the
// direction is locked for the whole burst.
@(private = "file")
player_update_dash :: proc(p: ^Player, dir, dt: f32) -> bool {
	p.dash_cooldown = max(0, p.dash_cooldown - dt)
	p.invuln_timer = max(0, p.invuln_timer - dt)
	p.dash_timer = max(0, p.dash_timer - dt)

	dash_pressed := input_dash_pressed()
	can_dash := p.dash_timer <= 0 && p.dash_cooldown <= 0 && !player_land_active(p^)
	if dash_pressed && can_dash {
		// dir is analog, so snap to a unit direction for the fixed-speed burst.
		p.dash_dir = dir != 0 ? math.sign(dir) : (p.facing_left ? -1 : 1)
		p.dash_timer = DASH_DURATION
		p.dash_cooldown = DASH_COOLDOWN
		p.invuln_timer = DASH_DURATION // i-frames last exactly as long as the dash
		p.afterimage_t = 0 // drop the first echo immediately
	}

	return p.dash_timer > 0
}

// True while the player is shielded from damage (currently only during a dash).
// There's no damage system yet; this is the hook a future one should check.
player_is_invulnerable :: proc(p: Player) -> bool {
	return p.invuln_timer > 0
}

// Drop fading echoes of the sprite at a fixed cadence while dashing, and age
// every live echo toward zero.
@(private = "file")
player_update_trail :: proc(p: ^Player, dashing: bool, dt: f32) {
	if dashing {
		p.afterimage_t -= dt
		if p.afterimage_t <= 0 {
			spawn_afterimage(p)
			p.afterimage_t = AFTERIMAGE_INTERVAL
		}
	}
	for &a in p.afterimages {
		if a.life > 0 {
			a.life -= dt
		}
	}
}

// Capture the current sprite frame as a trail echo, reusing a dead slot or, if
// the pool is full, overwriting the faintest (closest to gone) echo.
@(private = "file")
spawn_afterimage :: proc(p: ^Player) {
	img := Afterimage {
		texture     = p.anims[p.state].texture,
		frame       = player_anim_frame(p^),
		pos         = {p.box.x - HITBOX_OFFSET_X, p.box.y - HITBOX_OFFSET_Y},
		facing_left = p.facing_left,
		life        = AFTERIMAGE_LIFE,
	}
	faintest := 0
	for &a, i in p.afterimages {
		if a.life <= 0 {
			a = img
			return
		}
		if a.life < p.afterimages[faintest].life {
			faintest = i
		}
	}
	p.afterimages[faintest] = img
}

@(private = "file")
player_update_aim_and_fire :: proc(p: ^Player, tm: Tilemap, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, camera: rl.Camera2D, dt: f32) {
	p.fire_timer -= dt

	pivot := player_rifle_pivot(p^)
	if aim, ok := input_aim_point(pivot, camera); ok {
		// Which way the aim points horizontally. A dead-center column (aiming
		// straight up/down -- on the gamepad the stick's X is deadzoned to 0 there)
		// leaves facing unchanged so the body doesn't jitter at the vertical.
		want_left := p.facing_left
		if aim.x < pivot.x {
			want_left = true
		} else if aim.x > pivot.x {
			want_left = false
		}

		// Turn the body to face the aim so the rifle stays in its forward arc and
		// never swings past straight up/down -- to shoot behind you, you turn around.
		// Gamepad: the body tracks the stick continuously, even mid-run (twin-stick).
		// Mouse: only on a fire press while standing, so a resting cursor behind us
		// doesn't spin the sprite.
		if want_left != p.facing_left {
			if input.device == .Gamepad {
				p.facing_left = want_left
			} else if p.on_ground && p.vel.x == 0 && input_fire_pressed() {
				p.facing_left = want_left
			}
		}

		// Capture the aim as a vertical tilt off forward (+ = up), clamped to the
		// arc. Storing it relative to forward -- not as an absolute angle -- is what
		// lets the gun mirror cleanly when we turn around (see below).
		forward: f32 = p.facing_left ? 180 : 0
		desired := math.to_degrees(math.atan2(aim.y - pivot.y, aim.x - pivot.x))
		delta := clamp(angle_norm(desired - forward), -AIM_LIMIT, AIM_LIMIT)
		p.aim_vert = p.facing_left ? delta : -delta
	}

	// Re-derive the absolute aim angle from the held tilt and the *current* facing
	// every frame, even with no fresh aim input. So running the other way (which
	// flips facing via movement) mirrors the rifle into the new forward arc instead
	// of leaving it pinned backwards and drawing upside down.
	forward := p.facing_left ? f32(180) : 0
	p.aim_angle = forward + (p.facing_left ? p.aim_vert : -p.aim_vert)

	// Can only shoot with feet on the ground -- never while jumping or falling.
	if p.on_ground && input_fire_down() && p.fire_timer <= 0 {
		player_fire(p)
		p.fire_timer = FIRE_COOLDOWN
	}

	player_update_bullets(p, tm, hellbots, weelbots, insects, dt)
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
player_update_bullets :: proc(p: ^Player, tm: Tilemap, hellbots: []Hellbot, weelbots: []Weelbot, insects: []Insect, dt: f32) {
	map_w := tilemap_pixel_width(tm)
	map_h := tilemap_pixel_height(tm)
	for &b in p.bullets {
		if !b.alive {
			continue
		}
		b.pos += b.vel * dt
		if bullet_hits_hellbot(b, hellbots) || bullet_hits_weelbot(b, weelbots) || bullet_hits_insect(b, insects) {
			spawn_impact_sparks(p, b.pos, b.vel)
			b.alive = false
			continue
		}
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

// Test a bullet against every live hellbot, damaging the first one it strikes.
@(private = "file")
bullet_hits_hellbot :: proc(b: Bullet, hellbots: []Hellbot) -> bool {
	for &hb in hellbots {
		if !hb.active || hb.state == .Dead {
			continue
		}
		if rl.CheckCollisionPointRec(b.pos, hb.box) {
			hellbot_damage(&hb, BULLET_DAMAGE)
			return true
		}
	}
	return false
}

// Test a bullet against every live weelbot, damaging the first one it strikes.
@(private = "file")
bullet_hits_weelbot :: proc(b: Bullet, weelbots: []Weelbot) -> bool {
	for &wb in weelbots {
		if !wb.active {
			continue
		}
		if rl.CheckCollisionPointRec(b.pos, wb.box) {
			weelbot_damage(&wb, BULLET_DAMAGE)
			return true
		}
	}
	return false
}

// Test a bullet against every live insect, damaging the first one it strikes.
@(private = "file")
bullet_hits_insect :: proc(b: Bullet, insects: []Insect) -> bool {
	for &it in insects {
		if !it.active {
			continue
		}
		if rl.CheckCollisionPointRec(b.pos, it.box) {
			insect_damage(&it, BULLET_DAMAGE)
			return true
		}
	}
	return false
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

// Frame index into the current animation, honoring loop vs. one-shot clamping.
// Shared by the draw and by trail-echo capture so they always agree.
@(private = "file")
player_anim_frame :: proc(p: Player) -> int {
	anim := p.anims[p.state]
	frame := int(p.anim_time * anim.fps)
	if anim.loop {
		frame %= anim.frames
	} else {
		frame = min(frame, anim.frames - 1)
	}
	return frame
}

player_draw :: proc(p: Player) {
	// Dash trail sits behind the player so the live sprite reads on top.
	for a in p.afterimages {
		if a.life <= 0 {
			continue
		}
		t := a.life / AFTERIMAGE_LIFE // 1 at spawn, 0 as it expires
		asrc := rl.Rectangle{f32(a.frame * FRAME_SIZE), 0, FRAME_SIZE, FRAME_SIZE}
		if a.facing_left {
			asrc.width = -FRAME_SIZE
		}
		adst := rl.Rectangle{a.pos.x, a.pos.y, FRAME_SIZE, FRAME_SIZE}
		tint := AFTERIMAGE_TINT
		tint.a = u8(f32(AFTERIMAGE_TINT.a) * t)
		rl.DrawTexturePro(a.texture, asrc, adst, {}, 0, tint)
	}

	anim := p.anims[p.state]
	frame := player_anim_frame(p)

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
	// While poisoned, pulse the body toward a sickly green so the venom reads.
	body_tint := rl.WHITE
	if p.venom_timer > 0 {
		pulse := 0.5 + 0.5 * math.sin(p.venom_timer * 18)
		body_tint = {u8(180 + 75 * (1 - pulse)), 255, u8(180 + 75 * (1 - pulse)), 255}
	}
	rl.DrawTexturePro(anim.texture, src, dst, {}, 0, body_tint)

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

	player_draw_aim_aid(p)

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

// The aiming guide: a fixed-length line out from the muzzle along the aim angle,
// ending in a reticle ring. The same overlay serves mouse and gamepad, so we no
// longer draw the OS cursor (hidden at init) -- this is the only aim indicator.
@(private = "file")
player_draw_aim_aid :: proc(p: Player) {
	rad := math.to_radians(p.aim_angle)
	dir := rl.Vector2{math.cos(rad), math.sin(rad)}
	origin := player_rifle_pivot(p) + dir * RIFLE_BARREL_LEN
	end := origin + dir * AIM_AID_LEN
	rl.DrawLineEx(origin, end, 1, AIM_AID_COLOR)
	rl.DrawRing(end, AIM_RETICLE_R - 1, AIM_RETICLE_R, 0, 360, 24, AIM_AID_COLOR)
	rl.DrawCircleV(end, 1, AIM_AID_COLOR)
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
player_pick_state :: proc(p: Player, hard_landing: bool, dashing: bool) -> Anim_State {
	// The dash burst owns the sprite for its whole duration, on ground or in air.
	if dashing {
		return .Dash
	}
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
	p.on_ground = tilemap_move_box(&p.box, &p.vel, tm, dt)
}

@(private = "file")
player_clamp_to_map :: proc(p: ^Player, tm: Tilemap) {
	p.box.x = clamp(p.box.x, 0, tilemap_pixel_width(tm) - p.box.width)
	if p.box.y > tilemap_pixel_height(tm) {
		// Fell out of the world: that counts as a death.
		p.hp = 0
	}
}

@(private = "file")
tile_floor :: proc(v, size: f32) -> int {
	return int(math.floor(v / size))
}
