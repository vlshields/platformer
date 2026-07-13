package game

import "core:math"
import "core:strings"
import rl "vendor:raylib"

// The flybot/insect's projectile deals flat dmg on impact and then applies a dot status curse (poison)
// Player can only be poisoned if the shield is down.

INSECT_FRAME :: 16
INSECT_HITBOX_W :: 16
INSECT_HITBOX_H :: 16
INSECT_FLAP_FRAMES :: 8
INSECT_FLAP_FPS :: 16.0

INSECT_DEATH_FRAME :: 32
INSECT_DEATH_FRAMES :: 10
INSECT_DEATH_FPS :: 15.0

// The minibug: the flybot's little sibling -- identical AI, venom, and health,
// just a smaller body on its own sheets (flap frames are the same 16px square,
// the death burst is 20x28).
MINIBUG_HITBOX_W :: 10
MINIBUG_HITBOX_H :: 10
MINIBUG_FLAP_FRAMES :: 4
MINIBUG_DEATH_FRAME_W :: 20
MINIBUG_DEATH_FRAME_H :: 28
INSECT_SPEED :: 95.0 // peak flight speed, px/s
INSECT_HOVER_HEIGHT :: 64.0 // how far above the player it tries to perch
INSECT_ARRIVE_RADIUS :: 40.0 // within this of the hover point it slows to a hover
INSECT_STEER_DAMP :: 6.0 // higher == snappier course corrections
INSECT_BOB_AMP :: 5.0 // hover bob amplitude, px
INSECT_BOB_FREQ :: 3.0 // hover bob rate, rad/s

INSECT_HOVER_SPREAD :: 70.0 // horizontal jitter of the hover point, +/- px
INSECT_HOVER_HEIGHT_VARY :: 30.0 // vertical jitter of the hover point, +/- px

INSECT_SWAY_AMP :: 22.0 // horizontal weave amplitude while attacking, px
INSECT_SWAY_FREQ :: 2.2 // base weave rate, rad/s (jittered per insect)

INSECT_SIGHT_RANGE :: 360.0
INSECT_ATTACK_RANGE :: 190.0

INSECT_MAX_HP :: 12
INSECT_ATTACK_COOLDOWN :: 1.8 // seconds between venom spits
INSECT_FLASH_TIME :: 0.12 // seconds the white hit-flash takes to fade
INSECT_MAX_VENOM :: 4 // in-flight globs per insect

INSECT_VENOM_SPEED :: 240.0
INSECT_VENOM_IMPACT_DAMAGE :: 3
INSECT_VENOM_DOT_DAMAGE :: 1 // per tick
INSECT_VENOM_DOT_INTERVAL :: 0.4 // seconds between poison ticks
INSECT_VENOM_DOT_DURATION :: 1.6 // seconds the poison lingers (6 ticks)

// Venom palette: a sickly chartreuse, distinct from the bots' green laser fire.
INSECT_VENOM_GLOW_COLOR :: rl.Color{170, 255, 70, 90}
INSECT_VENOM_CORE_COLOR :: rl.Color{210, 255, 130, 255}

// Venom splash: small droplets thrown back off a platform tile when venom strikes
// it (the venom cousin of the laser's impact sparks). Shared by every venom
// shooter -- the insects here and the boss (globs and beam) in enemy_boss.odin.
VENOM_SPLASH_PER_HIT :: 5
VENOM_SPLASH_SPEED :: 110.0 // px/s, scaled by a random 0.4..1.0 per droplet
VENOM_SPLASH_LIFE :: 0.35 // seconds, scaled by a random 0.6..1.0 per droplet
VENOM_SPLASH_GRAVITY :: 380.0 // px/s^2, so droplets arc down as they fade
VENOM_SPLASH_SPREAD :: 60 // degrees either side of the rebound direction

INSECT_MAX_SPLASH :: 16 // per insect; a burst is 5 droplets living ~0.35s

// Throw a small fan of venom droplets back off the surface, centered on the
// impact's rebound (the reverse of its travel) and spread to either side.
venom_splash_spawn :: proc(pool: []Spark, at, incoming: rl.Vector2) {
	base := math.atan2(-incoming.y, -incoming.x) // rebound direction, radians
	spawned := 0
	for &s in pool {
		if s.life > 0 {
			continue
		}
		ang := base + math.to_radians(f32(rl.GetRandomValue(-VENOM_SPLASH_SPREAD, VENOM_SPLASH_SPREAD)))
		spd := VENOM_SPLASH_SPEED * f32(rl.GetRandomValue(40, 100)) / 100
		s = {
			pos  = at,
			vel  = {math.cos(ang), math.sin(ang)} * spd,
			life = VENOM_SPLASH_LIFE * f32(rl.GetRandomValue(60, 100)) / 100,
		}
		spawned += 1
		if spawned >= VENOM_SPLASH_PER_HIT {
			break
		}
	}
}

venom_splash_update :: proc(pool: []Spark, dt: f32) {
	for &s in pool {
		if s.life <= 0 {
			continue
		}
		s.life -= dt
		s.vel.y += VENOM_SPLASH_GRAVITY * dt
		s.pos += s.vel * dt
	}
}

// Splash droplets fade and shrink as their life runs out.
venom_splash_draw :: proc(pool: []Spark) {
	for s in pool {
		if s.life <= 0 {
			continue
		}
		t := clamp(s.life / VENOM_SPLASH_LIFE, 0, 1)
		col := INSECT_VENOM_CORE_COLOR
		col.a = u8(255 * t)
		rl.DrawCircleV(s.pos, 0.8 + 1.2 * t, col)
	}
}

// Body variants sharing the insect brain: the kind only picks the sheets and
// the hitbox size.
Insect_Kind :: enum {
	Flybot,
	Minibug,
}

Insect :: struct {
	kind:          Insect_Kind,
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
	wave:          int, // spawn wave; enemies past wave 1 start dormant (inactive)
	spawn_fade:    f32, // > 0 while materializing in: sprite fades up under a shimmer
	anim_time:     f32,
	bob_phase:     f32, // advances each frame to drive the hover bob
	hover_offset:  rl.Vector2, // per-insect scatter so a swarm fans out instead of stacking
	sway_phase:    f32, // advances while aggroed to drive the side-to-side weave
	sway_freq:     f32, // this insect's weave rate, jittered off INSECT_SWAY_FREQ
	aggro:         bool,
	fire_cooldown: f32, // > 0 while the trigger is locked out
	venom:         [INSECT_MAX_VENOM]Bullet,
	splash:        [INSECT_MAX_SPLASH]Spark, // droplets off globs striking tiles
}

// Textures are shared across every insect, so they live in one holder rather than
// being reloaded per instance.
Insect_Assets :: struct {
	flap:         rl.Texture2D,
	death:        rl.Texture2D,
	mini_flap:    rl.Texture2D,
	mini_death:   rl.Texture2D,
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
		mini_flap = rl.LoadTexture("assets/sprites/enemies/enemy_mini_bug.png"),
		mini_death = rl.LoadTexture("assets/sprites/enemies/enemy_mini_bug_death.png"),
		flash_shader = shader,
		flash_loc = rl.GetShaderLocation(shader, "flash"),
	}
}

// Both insect kinds live in the one slice: flybots first, then minibugs. Either
// list may be empty.
insects_spawn :: proc(flybots, minibugs: []Spawn_Point, allocator := context.allocator) -> []Insect {
	ins := make([]Insect, len(flybots) + len(minibugs), allocator)
	insects_reset(ins[:len(flybots)], flybots, .Flybot)
	insects_reset(ins[len(flybots):], minibugs, .Minibug)
	return ins
}

// (Re)initialize each insect at its spawn point: full health, idle, with a
// desynced first shot so a swarm doesn't spit in lockstep. Used both on first
// spawn and to restore the swarm when the level restarts. Insects past wave 1 sit
// dormant (inactive) until the game wakes their wave.
insects_reset :: proc(ins: []Insect, spawns: []Spawn_Point, kind: Insect_Kind) {
	w: f32 = kind == .Minibug ? MINIBUG_HITBOX_W : INSECT_HITBOX_W
	h: f32 = kind == .Minibug ? MINIBUG_HITBOX_H : INSECT_HITBOX_H
	for s, i in spawns {
		if i >= len(ins) {
			break
		}
		ins[i] = Insect {
			kind          = kind,
			// Spawn point is a Tiled "point": center the box on it (the insect flies).
			box           = {s.pos.x - w / 2, s.pos.y - h / 2, w, h},
			home          = s.pos,
			wave          = s.wave,
			active        = s.wave <= 1,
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
	rl.UnloadTexture(assets.mini_flap)
	rl.UnloadTexture(assets.mini_death)
	rl.UnloadShader(assets.flash_shader)
	delete(ins)
}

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
	it.spawn_fade = max(0, it.spawn_fade - dt)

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

// Advance every live glob, retiring it on a solid tile (with a splash of droplets
// back off the surface) or silently off the map. Collision with the player is
// resolved separately (see insects_hit_player).
@(private = "file")
insect_update_venom :: proc(it: ^Insect, tm: Tilemap, dt: f32) {
	venom_splash_update(it.splash[:], dt)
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
			venom_splash_spawn(it.splash[:], b.pos, b.vel)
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
	for &it in ins {
		// In-flight globs and settling splash outlive the insect, so draw them even
		// once it's inactive.
		for b in it.venom {
			if b.alive {
				insect_draw_venom(b)
			}
		}
		venom_splash_draw(it.splash[:])
		if !it.active {
			// The husk lingers only while the death burst is still playing.
			if it.dying {
				insect_draw_death(it, assets)
			}
			continue
		}

		// Both kinds flap on 16px-square frames; only the sheet and frame count
		// differ. The frame centers on the box, which the minibug's is smaller than.
		tex := assets.flap
		frames := INSECT_FLAP_FRAMES
		if it.kind == .Minibug {
			tex = assets.mini_flap
			frames = MINIBUG_FLAP_FRAMES
		}
		frame := int(it.anim_time * INSECT_FLAP_FPS) % frames
		src := rl.Rectangle{f32(frame * INSECT_FRAME), 0, INSECT_FRAME, INSECT_FRAME}
		if it.facing_left {
			src.width = -INSECT_FRAME
		}
		dst := rl.Rectangle {
			it.box.x - (INSECT_FRAME - it.box.width) / 2,
			it.box.y - (INSECT_FRAME - it.box.height) / 2,
			INSECT_FRAME,
			INSECT_FRAME,
		}

		tint := spawn_fade_tint(it.spawn_fade)

		// Route a flashing insect through the hit-flash shader; the uniform must be
		// set per insect, and Begin/EndShaderMode flush the batch so values don't bleed.
		if it.flash > 0 {
			flash := it.flash
			rl.SetShaderValue(assets.flash_shader, assets.flash_loc, &flash, .FLOAT)
			rl.BeginShaderMode(assets.flash_shader)
			rl.DrawTexturePro(tex, src, dst, {}, 0, tint)
			rl.EndShaderMode()
		} else if poison_overlay_begin(it.poison_timer) {
			rl.DrawTexturePro(tex, src, dst, {}, 0, tint)
			rl.EndShaderMode()
		} else {
			rl.DrawTexturePro(tex, src, dst, {}, 0, tint)
		}
		if it.spawn_fade > 0 {
			spawn_shimmer_draw(dst, it.spawn_fade)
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

// The death burst, on its own per-kind sheet (32x32 flybot, 20x28 minibug). The
// frame is bigger than the body, so center it on the box and let it bleed past
// the hitbox. No hit-flash shader: the burst is its own finished art.
@(private = "file")
insect_draw_death :: proc(it: Insect, assets: Insect_Assets) {
	tex := assets.death
	fw, fh: f32 = INSECT_DEATH_FRAME, INSECT_DEATH_FRAME
	if it.kind == .Minibug {
		tex = assets.mini_death
		fw, fh = MINIBUG_DEATH_FRAME_W, MINIBUG_DEATH_FRAME_H
	}
	frame := min(int(it.death_time * INSECT_DEATH_FPS), INSECT_DEATH_FRAMES - 1)
	src := rl.Rectangle{f32(frame) * fw, 0, fw, fh}
	if it.facing_left {
		src.width = -fw
	}
	dst := rl.Rectangle {
		it.box.x - (fw - it.box.width) / 2,
		it.box.y - (fh - it.box.height) / 2,
		fw,
		fh,
	}
	rl.DrawTexturePro(tex, src, dst, {}, 0, rl.WHITE)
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
	// Float the bar just above the drawn frame, which centers on the box.
	y := it.box.y - (INSECT_FRAME - it.box.height) / 2 - 3
	frac := clamp(f32(it.hp) / INSECT_MAX_HP, 0, 1)
	rl.DrawRectangleRec({x - 1, y - 1, w + 2, h + 2}, {0, 0, 0, 180})
	rl.DrawRectangleRec({x, y, w * frac, h}, {220, 60, 40, 255})
}

insect_center :: proc(it: Insect) -> rl.Vector2 {
	return {it.box.x + it.box.width / 2, it.box.y + it.box.height / 2}
}
