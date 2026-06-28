package game

import "core:math"
import "core:strings"
import rl "vendor:raylib"

// The insect is an airborne harasser: it hovers above the player at mid-close
// range and spits a venomous glob that bites on impact and then poisons over
// time. Unlike the grounded bots it ignores gravity, steering freely toward a
// hover point that tracks the player. Its venom is a real projectile, so it can
// be dodged in flight, and the lingering poison is shrugged off entirely if the
// player's aura shield is up when the glob lands (see player_hit_by_venom).

INSECT_FRAME :: 16
INSECT_HITBOX_W :: 16
INSECT_HITBOX_H :: 16
INSECT_OFFSET_X :: 0 // hitbox is the whole frame
INSECT_OFFSET_Y :: 0

// The flap sheet is an 8-frame wing-flap loop, played fast so the wings blur.
INSECT_FLAP_FRAMES :: 8
INSECT_FLAP_FPS :: 16.0

// Death is a one-shot burst on its own sheet. Its frames are 32x32 -- double the
// 16x16 body -- so the explosion can spill past the hitbox; we center the larger
// frame on the box when drawing (see insect_draw_death).
INSECT_DEATH_FRAME :: 32
INSECT_DEATH_FRAMES :: 10
INSECT_DEATH_FPS :: 15.0
INSECT_DEATH_OFFSET :: (INSECT_DEATH_FRAME - INSECT_FRAME) / 2 // 8px: centers 32 on 16

// Flight: free movement, no gravity. It steers toward a hover point and eases in
// as it arrives so it settles rather than overshooting.
INSECT_SPEED :: 95.0 // peak flight speed, px/s
INSECT_HOVER_HEIGHT :: 64.0 // how far above the player it tries to perch
INSECT_ARRIVE_RADIUS :: 40.0 // within this of the hover point it slows to a hover
INSECT_STEER_DAMP :: 6.0 // higher == snappier course corrections
INSECT_BOB_AMP :: 5.0 // hover bob amplitude, px
INSECT_BOB_FREQ :: 3.0 // hover bob rate, rad/s

// Per-insect scatter on the hover point so a swarm fans out around the player
// instead of stacking on one spot -- this also varies each one's effective
// attack distance, so they don't all open fire at the same range.
INSECT_HOVER_SPREAD :: 70.0 // horizontal jitter of the hover point, +/- px
INSECT_HOVER_HEIGHT_VARY :: 30.0 // vertical jitter of the hover point, +/- px

// While engaged the insect weaves side-to-side like a real harrying bug rather
// than parking dead-still. Each one gets a randomized phase and rate so the
// swarm's weave never syncs up.
INSECT_SWAY_AMP :: 22.0 // horizontal weave amplitude while attacking, px
INSECT_SWAY_FREQ :: 2.2 // base weave rate, rad/s (jittered per insect)

// Aggro is sticky once the player is both within sight range and on screen.
// ATTACK_RANGE is how close (straight-line) the player must be before it spits.
INSECT_SIGHT_RANGE :: 360.0
INSECT_ATTACK_RANGE :: 190.0

// Combat: fragile but persistent. A slow trigger keeps the poison from stacking
// into a death sentence.
INSECT_MAX_HP :: 12
INSECT_ATTACK_COOLDOWN :: 1.8 // seconds between venom spits
INSECT_FLASH_TIME :: 0.12 // seconds the white hit-flash takes to fade
INSECT_MAX_VENOM :: 4 // in-flight globs per insect

// Venom glob and the poison it inflicts. The impact bite is soaked by the aura
// like any hit; the damage-over-time is the insect's signature and bypasses the
// shield -- but only lands at all if the shield was down on impact.
INSECT_VENOM_SPEED :: 240.0
INSECT_VENOM_IMPACT_DAMAGE :: 10
INSECT_VENOM_DOT_DAMAGE :: 1 // per tick
INSECT_VENOM_DOT_INTERVAL :: 0.25 // seconds between poison ticks
INSECT_VENOM_DOT_DURATION :: 1.5 // seconds the poison lingers (6 ticks)

// Venom palette: a sickly chartreuse, distinct from the bots' green laser fire.
INSECT_VENOM_GLOW_COLOR :: rl.Color{170, 255, 70, 90}
INSECT_VENOM_CORE_COLOR :: rl.Color{210, 255, 130, 255}

Insect :: struct {
	box:           rl.Rectangle, // collision box, in world pixels
	home:          rl.Vector2, // spawn center; idle insects bob around it
	vel:           rl.Vector2,
	facing_left:   bool,
	active:        bool, // alive and fighting; false once killed
	dying:         bool, // husk playing the death burst, then removed
	death_time:    f32, // advances while the death clip plays
	hp:            int,
	flash:         f32, // 1 on taking a hit, decays to 0 (white hit-flash)
	stun:          f32, // > 0 while flashbang-stunned: hover/attack AI frozen
	poison_timer:  f32, // > 0 while the poison cocktail's DOT is ticking down
	poison_tick:   f32, // counts down between poison damage ticks
	anim_time:     f32,
	bob_phase:     f32, // advances each frame to drive the hover bob
	hover_offset:  rl.Vector2, // per-insect scatter so a swarm fans out instead of stacking
	sway_phase:    f32, // advances while aggroed to drive the side-to-side weave
	sway_freq:     f32, // this insect's weave rate, jittered off INSECT_SWAY_FREQ
	aggro:         bool,
	fire_cooldown: f32, // > 0 while the trigger is locked out
	venom:         [INSECT_MAX_VENOM]Bullet,
}

// Textures are shared across every insect, so they live in one holder rather than
// being reloaded per instance.
Insect_Assets :: struct {
	flap:         rl.Texture2D,
	death:        rl.Texture2D,
	flash_shader: rl.Shader,
	flash_loc:    i32, // location of the shader's `flash` uniform
}

insect_assets_load :: proc() -> Insect_Assets {
	// Reuse the hellbot's generic hit-flash shader source (blends toward white by
	// `flash`); each enemy keeps its own shader instance for clean ownership.
	shader := rl.LoadShaderFromMemory(nil, strings.clone_to_cstring(HELLBOT_FLASH_FS, context.temp_allocator))
	return {
		flap = rl.LoadTexture("assets/sprites/enemies/enemy_flybot.png"),
		death = rl.LoadTexture("assets/sprites/enemies/enemy_flybot_death.png"),
		flash_shader = shader,
		flash_loc = rl.GetShaderLocation(shader, "flash"),
	}
}

insects_spawn :: proc(spawns: []rl.Vector2, allocator := context.allocator) -> []Insect {
	ins := make([]Insect, len(spawns), allocator)
	insects_reset(ins, spawns)
	return ins
}

// (Re)initialize each insect at its spawn point: full health, idle, with a
// desynced first shot so a swarm doesn't spit in lockstep. Used both on first
// spawn and to restore the swarm when the level restarts.
insects_reset :: proc(ins: []Insect, spawns: []rl.Vector2) {
	for s, i in spawns {
		if i >= len(ins) {
			break
		}
		ins[i] = Insect {
			// Spawn point is a Tiled "point": center the box on it (the insect flies).
			box           = {s.x - INSECT_HITBOX_W / 2, s.y - INSECT_HITBOX_H / 2, INSECT_HITBOX_W, INSECT_HITBOX_H},
			home          = s,
			active        = true,
			hp            = INSECT_MAX_HP,
			// Desync swarms so they don't all fire on the same frame.
			fire_cooldown = f32(rl.GetRandomValue(0, 100)) / 100 * INSECT_ATTACK_COOLDOWN,
			bob_phase     = f32(rl.GetRandomValue(0, 628)) / 100, // 0..2pi
			// Scatter each insect's hover point so a swarm spreads out, and desync
			// its weave so they don't all bob in lockstep.
			hover_offset  = {
				f32(rl.GetRandomValue(-100, 100)) / 100 * INSECT_HOVER_SPREAD,
				f32(rl.GetRandomValue(-100, 100)) / 100 * INSECT_HOVER_HEIGHT_VARY,
			},
			sway_phase    = f32(rl.GetRandomValue(0, 628)) / 100, // 0..2pi
			sway_freq     = INSECT_SWAY_FREQ * (f32(rl.GetRandomValue(75, 125)) / 100),
		}
	}
}

insects_destroy :: proc(ins: []Insect, assets: ^Insect_Assets) {
	rl.UnloadTexture(assets.flap)
	rl.UnloadTexture(assets.death)
	rl.UnloadShader(assets.flash_shader)
	delete(ins)
}

// Knock `amount` off this insect's health; crossing zero kills it. Death drops it
// out of the fight (active = false) but starts a one-shot death burst (dying), and
// leaves its in-flight globs to expire on their own so a kill doesn't blink away
// venom already on the way.
// Returns true on the killing blow so the caller can pay out the kill reward.
insect_damage :: proc(it: ^Insect, amount: int) -> (killed: bool) {
	if !it.active {
		return false
	}
	it.hp -= amount
	it.flash = 1 // pop the white hit-flash
	if it.hp <= 0 {
		it.hp = 0
		it.active = false
		it.dying = true
		rl.PlaySound(sfx.enemy_dies)
		it.death_time = 0
		it.vel = {}
		killed = true
	}
	return killed
}

insect_update :: proc(it: ^Insect, target: rl.Vector2, tm: Tilemap, cam: rl.Camera2D, dt: f32) {
	// A dead insect is inactive, but plays its death burst out and its globs keep
	// flying until they land or expire.
	if !it.active {
		if it.dying {
			it.death_time += dt
			if it.death_time >= f32(INSECT_DEATH_FRAMES) / INSECT_DEATH_FPS {
				it.dying = false
			}
		}
		insect_update_venom(it, tm, dt)
		return
	}

	it.flash = max(0, it.flash - dt / INSECT_FLASH_TIME)

	// Stunned by a flashbang: freeze the hover/attack AI and hang in place; globs
	// already spat keep flying until the daze wears off.
	if it.stun > 0 {
		it.stun = max(0, it.stun - dt)
		insect_update_venom(it, tm, dt)
		return
	}

	it.fire_cooldown = max(0, it.fire_cooldown - dt)
	it.anim_time += dt
	it.bob_phase += dt
	if it.aggro {
		it.sway_phase += dt
	}

	center := insect_center(it^)
	to_target := target - center
	dist_sq := to_target.x * to_target.x + to_target.y * to_target.y

	// Aggro requires both line-of-sight range and that the insect is actually on
	// screen; once awake it stays committed even if it later drifts offscreen.
	if !it.aggro && dist_sq <= INSECT_SIGHT_RANGE * INSECT_SIGHT_RANGE {
		if rl.CheckCollisionRecs(it.box, camera_view_bounds(cam)) {
			it.aggro = true
			rl.PlaySound(sfx.flybot_aggro)
		}
	}

	// Steer toward a hover point: above the player when aggroed, else above home.
	// A bob on the Y keeps it visibly floating instead of locking dead-still.
	// When aggroed the point is scattered by this insect's hover_offset (so a
	// swarm fans out) and swept side-to-side by a per-insect weave (so it harries
	// rather than parks).
	bob := math.sin(it.bob_phase * INSECT_BOB_FREQ) * INSECT_BOB_AMP
	hover := it.home
	if it.aggro {
		sway := math.sin(it.sway_phase * it.sway_freq) * INSECT_SWAY_AMP
		hover = {
			target.x + it.hover_offset.x + sway,
			target.y - INSECT_HOVER_HEIGHT + it.hover_offset.y,
		}
	}
	hover.y += bob

	// Keep the hover point on screen: if the player hugs a screen edge the raw
	// hover point (offset above the player and scattered) can land outside the
	// view, which would send the insect flying off to perch where the player
	// can't see it. Clamp it into the camera bounds, leaving a half-box margin
	// so the whole sprite stays visible.
	view := camera_view_bounds(cam)
	half_w := it.box.width / 2
	half_h := it.box.height / 2
	hover.x = clamp(hover.x, view.x + half_w, view.x + view.width - half_w)
	hover.y = clamp(hover.y, view.y + half_h, view.y + view.height - half_h)

	to_hover := hover - center
	gap := math.sqrt(to_hover.x * to_hover.x + to_hover.y * to_hover.y)
	desired_vel := rl.Vector2{}
	if gap > 0.001 {
		speed: f32 = INSECT_SPEED
		if gap < INSECT_ARRIVE_RADIUS {
			speed *= gap / INSECT_ARRIVE_RADIUS // ease in so it settles, not overshoots
		}
		desired_vel = to_hover / gap * speed
	}
	it.vel = math.lerp(it.vel, desired_vel, min(INSECT_STEER_DAMP * dt, 1))

	// Face the player while engaged so the venom reads as aimed.
	if it.aggro {
		it.facing_left = to_target.x < 0
	}

	// Move with the same world collision as everything else, so it can't fly
	// through walls; gravity is simply never applied.
	tilemap_move_box(&it.box, &it.vel, tm, dt)

	// Spit venom when aggroed, the player sits within range, and the trigger is free.
	if it.aggro && dist_sq <= INSECT_ATTACK_RANGE * INSECT_ATTACK_RANGE && it.fire_cooldown <= 0 {
		insect_fire(it, target)
		it.fire_cooldown = INSECT_ATTACK_COOLDOWN
	}

	insect_update_venom(it, tm, dt)
}

@(private = "file")
insect_fire :: proc(it: ^Insect, target: rl.Vector2) {
	muzzle := insect_center(it^)
	to_target := target - muzzle
	dist := math.sqrt(to_target.x * to_target.x + to_target.y * to_target.y)
	dir := dist > 0.001 ? to_target / dist : rl.Vector2{0, 1}
	for &b in it.venom {
		if !b.alive {
			b = {pos = muzzle, vel = dir * INSECT_VENOM_SPEED, alive = true}
			return
		}
	}
}

// Advance every live glob, retiring it when it strikes a solid tile or leaves the
// map. Collision with the player is resolved separately (see insects_hit_player).
@(private = "file")
insect_update_venom :: proc(it: ^Insect, tm: Tilemap, dt: f32) {
	map_w := tilemap_pixel_width(tm)
	map_h := tilemap_pixel_height(tm)
	for &b in it.venom {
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

// Test every insect's live globs against the player. The first glob to land deals
// its impact bite and (if the shield was down) inoculates the lingering poison;
// it's consumed either way so it doesn't punch through. Kept on the game side so
// the insect update stays decoupled from the player, mirroring weelbots_hit_player.
insects_hit_player :: proc(ins: []Insect, p: ^Player) {
	for &it in ins {
		for &b in it.venom {
			// A reflected glob belongs to the player now; it's resolved against
			// enemies elsewhere and never bites its bouncer.
			if !b.alive || b.reflected {
				continue
			}
			if rl.CheckCollisionPointRec(b.pos, p.box) {
				// A Daring Dash bounces the glob back instead of eating it.
				if player_try_reflect(p, &b) {
					continue
				}
				player_hit_by_venom(p)
				b.alive = false
			}
		}
	}
}

insects_draw :: proc(ins: []Insect, assets: Insect_Assets) {
	for it in ins {
		// In-flight globs outlive the insect, so draw them even once it's inactive.
		for b in it.venom {
			if b.alive {
				insect_draw_venom(b)
			}
		}
		if !it.active {
			// The husk lingers only while the death burst is still playing.
			if it.dying {
				insect_draw_death(it, assets)
			}
			continue
		}

		frame := int(it.anim_time * INSECT_FLAP_FPS) % INSECT_FLAP_FRAMES
		src := rl.Rectangle{f32(frame * INSECT_FRAME), 0, INSECT_FRAME, INSECT_FRAME}
		if it.facing_left {
			src.width = -INSECT_FRAME
		}
		dst := rl.Rectangle{it.box.x - INSECT_OFFSET_X, it.box.y - INSECT_OFFSET_Y, INSECT_FRAME, INSECT_FRAME}

		// Route a flashing insect through the hit-flash shader; the uniform must be
		// set per insect, and Begin/EndShaderMode flush the batch so values don't bleed.
		if it.flash > 0 {
			flash := it.flash
			rl.SetShaderValue(assets.flash_shader, assets.flash_loc, &flash, .FLOAT)
			rl.BeginShaderMode(assets.flash_shader)
			rl.DrawTexturePro(assets.flap, src, dst, {}, 0, rl.WHITE)
			rl.EndShaderMode()
		} else if poison_overlay_begin(it.poison_timer) {
			rl.DrawTexturePro(assets.flap, src, dst, {}, 0, rl.WHITE)
			rl.EndShaderMode()
		} else {
			rl.DrawTexturePro(assets.flap, src, dst, {}, 0, rl.WHITE)
		}

		// A slim health bar floats above any insect that's hurt but still alive.
		if it.hp < INSECT_MAX_HP {
			insect_draw_health(it)
		}

		// Dazed sparks circle a flashbang-stunned insect.
		if it.stun > 0 {
			draw_stun_marker(it.box, FLASHBANG_STUN - it.stun)
		}
	}
}

// The death burst, on its own 32x32 sheet. The frame is double the body, so center
// it on the 16x16 box -- offsetting by INSECT_DEATH_OFFSET on both axes -- and let
// it bleed past the hitbox. No hit-flash shader: the burst is its own finished art.
@(private = "file")
insect_draw_death :: proc(it: Insect, assets: Insect_Assets) {
	frame := min(int(it.death_time * INSECT_DEATH_FPS), INSECT_DEATH_FRAMES - 1)
	src := rl.Rectangle{f32(frame * INSECT_DEATH_FRAME), 0, INSECT_DEATH_FRAME, INSECT_DEATH_FRAME}
	if it.facing_left {
		src.width = -INSECT_DEATH_FRAME
	}
	dst := rl.Rectangle {
		it.box.x - INSECT_DEATH_OFFSET,
		it.box.y - INSECT_DEATH_OFFSET,
		INSECT_DEATH_FRAME,
		INSECT_DEATH_FRAME,
	}
	rl.DrawTexturePro(assets.death, src, dst, {}, 0, rl.WHITE)
}

// A venom glob: a hot core dot wrapped in a translucent glow, trailing a short
// streak along its travel so the spit reads as moving.
@(private = "file")
insect_draw_venom :: proc(b: Bullet) {
	// Reflected globs fly at a boosted speed; normalize by their actual speed so
	// the trailing streak stays the right length.
	spd := INSECT_VENOM_SPEED * (b.reflected ? f32(REFLECT_SPEED_BOOST) : 1)
	dir := b.vel / spd
	tail := b.pos - dir * LASER_LEN
	glow := b.reflected ? REFLECT_GLOW_COLOR : INSECT_VENOM_GLOW_COLOR
	core := b.reflected ? REFLECT_CORE_COLOR : INSECT_VENOM_CORE_COLOR
	rl.DrawLineEx(tail, b.pos, LASER_GLOW_W, glow)
	rl.DrawCircleV(b.pos, 2.2, glow)
	rl.DrawCircleV(b.pos, 1.4, core)
}

@(private = "file")
insect_draw_health :: proc(it: Insect) {
	w: f32 = INSECT_FRAME
	h: f32 = 2
	x := it.box.x + it.box.width / 2 - w / 2
	y := it.box.y - INSECT_OFFSET_Y - 3
	frac := clamp(f32(it.hp) / INSECT_MAX_HP, 0, 1)
	rl.DrawRectangleRec({x - 1, y - 1, w + 2, h + 2}, {0, 0, 0, 180})
	rl.DrawRectangleRec({x, y, w * frac, h}, {220, 60, 40, 255})
}

insect_center :: proc(it: Insect) -> rl.Vector2 {
	return {it.box.x + it.box.width / 2, it.box.y + it.box.height / 2}
}
