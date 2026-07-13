package game

import "core:math"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

// Levera's phase-3 attendants: three healing bugs summoned once at the final
// phase change (never re-summoned, never respawned). Each circles her on a shared
// orbit and feeds her a mending beam worth HEALBUG_HEAL_RATE hp/s until it's
// shot down, so the last phase becomes kill-the-healers-first. They carry no
// attack of their own; player offense against them lives in player.odin alongside
// the other enemies. They live inside the Boss (they exist only for her fight)
// and are ticked/drawn from her update and draw.

HEALBUG_FRAME :: 32 // one sheet covers idle/move/healing: an 8-frame cycle
HEALBUG_FRAMES :: 8
HEALBUG_FPS :: 12.0
HEALBUG_HITBOX_W :: 18
HEALBUG_HITBOX_H :: 20
HEALBUG_OFFSET_X :: (HEALBUG_FRAME - HEALBUG_HITBOX_W) / 2 // 7: box centered in frame
HEALBUG_OFFSET_Y :: (HEALBUG_FRAME - HEALBUG_HITBOX_H) / 2 // 6

// Death cells are double the body (the burst spreads); centered on the box.
HEALBUG_DEATH_CELL :: 64
HEALBUG_DEATH_FRAMES :: 11
HEALBUG_DEATH_FPS :: 15.0

HEALBUG_COUNT :: 3
HEALBUG_MAX_HP :: 50
HEALBUG_HEAL_RATE :: 3.0 // hp/s fed to the boss, per bug
HEALBUG_FLASH_TIME :: 0.12

// Hovering flight toward a point on the orbit ellipse: eased steering, no
// gravity, with a gentle bob layered on top. The bugs ignore the tilemap
// entirely (they're fliers weaving around the boss, never near the ground).
HEALBUG_SPEED :: 120.0
HEALBUG_ARRIVE_RADIUS :: 30.0
HEALBUG_STEER_DAMP :: 4.0
HEALBUG_BOB_AMP :: 4.0
HEALBUG_BOB_FREQ :: 2.6

// The trio circles the boss on a shared ellipse, spaced evenly, sweeping the full
// 360 degrees -- every healer swings through the player-facing side once a lap
// instead of hiding behind her. The ellipse is flat on purpose: the boss hovers
// over the arena, so the orbit's low point must stay well clear of the platforms.
HEALBUG_ORBIT_RADIUS_X :: 56.0
HEALBUG_ORBIT_RADIUS_Y :: 26.0
HEALBUG_ORBIT_SPEED :: 0.9 // rad/s: a lap every ~7s

// The mending beam: a restorative green, deliberately softer than the venom
// chartreuse so heal reads apart from harm.
HEALBUG_BEAM_GLOW_W :: 7.0
HEALBUG_BEAM_CORE_W :: 2.5
HEALBUG_BEAM_GLOW_COLOR :: rl.Color{90, 255, 140, 80}
HEALBUG_BEAM_CORE_COLOR :: rl.Color{200, 255, 215, 170}

Healing_Bug :: struct {
	box:          rl.Rectangle,
	vel:          rl.Vector2,
	facing_left:  bool,
	active:       bool, // alive and healing; false once killed
	dying:        bool, // husk playing the death burst, then removed
	death_time:   f32,
	hp:           int,
	flash:        f32, // 1 on taking a hit, decays to 0 (white hit-flash)
	poison_timer: f32, // > 0 while the poison cocktail's DOT is ticking down
	poison_tick:  f32, // counts down between poison damage ticks
	anim_time:    f32,
	bob_phase:    f32,
	orbit:        f32, // current angle on the shared ring around the boss
}

// Materialize the trio out of the boss, spaced evenly around the orbit. Called
// once, on entering the phase-3 summon pose.
healbugs_spawn :: proc(b: ^Boss) {
	origin := boss_center(b^)
	for &bug, i in b.bugs {
		bug = Healing_Bug {
			box       = {origin.x - HEALBUG_HITBOX_W / 2, origin.y - HEALBUG_HITBOX_H / 2, HEALBUG_HITBOX_W, HEALBUG_HITBOX_H},
			active    = true,
			hp        = HEALBUG_MAX_HP,
			orbit     = f32(i) * (2 * math.PI / HEALBUG_COUNT),
			// Desync the cycles so the trio doesn't flap and pulse in lockstep.
			anim_time = f32(rl.GetRandomValue(0, 100)) / 100,
			bob_phase = f32(rl.GetRandomValue(0, 628)) / 100, // 0..2pi
		}
	}
}

healbug_damage :: proc(bug: ^Healing_Bug, amount: int) -> (killed: bool) {
	if !bug.active {
		return false
	}
	bug.hp -= amount
	bug.flash = 1
	if bug.hp <= 0 {
		bug.hp = 0
		bug.active = false
		bug.dying = true
		rl.PlaySound(sfx.enemy_dies)
		bug.death_time = 0
		bug.vel = {}
		killed = true
	}
	return killed
}

// Pop a bug straight into its death burst without a payout -- the trio goes down
// with the boss on her killing blow.
healbug_kill :: proc(bug: ^Healing_Bug) {
	if !bug.active {
		return
	}
	bug.active = false
	bug.dying = true
	bug.death_time = 0
	bug.vel = {}
}

healbug_center :: proc(bug: Healing_Bug) -> rl.Vector2 {
	return {bug.box.x + bug.box.width / 2, bug.box.y + bug.box.height / 2}
}

// Advance each living bug along its orbit around the boss and bank the trio's
// combined healing into her. Fractional hp accumulates in heal_acc so the
// 3 hp/s per bug lands exactly on her integer health.
healbugs_update :: proc(b: ^Boss, dt: f32) {
	origin := boss_center(b^)
	beaming := 0
	for &bug in b.bugs {
		if !bug.active {
			if bug.dying {
				bug.death_time += dt
				if bug.death_time >= f32(HEALBUG_DEATH_FRAMES) / HEALBUG_DEATH_FPS {
					bug.dying = false
				}
			}
			continue
		}
		bug.flash = max(0, bug.flash - dt / HEALBUG_FLASH_TIME)
		bug.anim_time += dt
		bug.bob_phase += dt

		bug.orbit += HEALBUG_ORBIT_SPEED * dt
		hover := origin + rl.Vector2{math.cos(bug.orbit) * HEALBUG_ORBIT_RADIUS_X, math.sin(bug.orbit) * HEALBUG_ORBIT_RADIUS_Y}
		hover.y += math.sin(bug.bob_phase * HEALBUG_BOB_FREQ) * HEALBUG_BOB_AMP
		to := hover - healbug_center(bug)
		gap := math.sqrt(to.x * to.x + to.y * to.y)
		desired := rl.Vector2{}
		if gap > 0.001 {
			speed: f32 = HEALBUG_SPEED
			if gap < HEALBUG_ARRIVE_RADIUS {
				speed *= gap / HEALBUG_ARRIVE_RADIUS // ease in so it settles, not overshoots
			}
			desired = to / gap * speed
		}
		bug.vel = math.lerp(bug.vel, desired, min(HEALBUG_STEER_DAMP * dt, 1))
		bug.facing_left = origin.x < healbug_center(bug).x // beam issues toward the boss
		bug.box.x += bug.vel.x * dt
		bug.box.y += bug.vel.y * dt
		beaming += 1
	}

	if b.active && beaming > 0 {
		b.heal_acc += HEALBUG_HEAL_RATE * f32(beaming) * dt
		whole := int(b.heal_acc)
		if whole > 0 {
			b.heal_acc -= f32(whole)
			b.hp = min(BOSS_MAX_HP, b.hp + whole)
		}
	}
}

// `beaming` is the boss's alive flag: no boss core to mend, no beams. Takes the
// bugs as a slice (not the whole Boss) to spare the draw path a 16KB+ copy.
healbugs_draw :: proc(bugs: []Healing_Bug, beaming: bool, target: rl.Vector2, assets: Boss_Assets) {
	if beaming {
		healbugs_draw_beams(bugs, target)
	}
	for bug in bugs {
		if !bug.active {
			if bug.dying {
				healbug_draw_death(bug, assets)
			}
			continue
		}

		frame := int(bug.anim_time * HEALBUG_FPS) % HEALBUG_FRAMES
		src := rl.Rectangle{f32(frame * HEALBUG_FRAME), 0, HEALBUG_FRAME, HEALBUG_FRAME}
		if bug.facing_left {
			src.width = -HEALBUG_FRAME
		}
		dst := rl.Rectangle{bug.box.x - HEALBUG_OFFSET_X, bug.box.y - HEALBUG_OFFSET_Y, HEALBUG_FRAME, HEALBUG_FRAME}

		if bug.flash > 0 {
			flash := bug.flash
			rl.SetShaderValue(assets.flash_shader, assets.flash_loc, &flash, .FLOAT)
			rl.BeginShaderMode(assets.flash_shader)
			rl.DrawTexturePro(assets.bug_flap, src, dst, {}, 0, rl.WHITE)
			rl.EndShaderMode()
		} else if poison_overlay_begin(bug.poison_timer) {
			rl.DrawTexturePro(assets.bug_flap, src, dst, {}, 0, rl.WHITE)
			rl.EndShaderMode()
		} else {
			rl.DrawTexturePro(assets.bug_flap, src, dst, {}, 0, rl.WHITE)
		}

		if bug.hp < HEALBUG_MAX_HP {
			healbug_draw_health(bug)
		}
	}
}

// Every live bug's mending beam in one additive rlgl batch: a pulsing translucent
// glow band under a bright core line, run from the bug into the boss's core.
@(private = "file")
healbugs_draw_beams :: proc(bugs: []Healing_Bug, target: rl.Vector2) {
	rl.BeginBlendMode(.ADDITIVE)
	rlgl.SetTexture(rlgl.GetTextureIdDefault())
	rlgl.Begin(rlgl.QUADS)
	for bug in bugs {
		if !bug.active {
			continue
		}
		from := healbug_center(bug)
		pulse := 0.75 + 0.25 * math.sin(bug.anim_time * 9)
		beam_quad(from, target, HEALBUG_BEAM_GLOW_W * pulse, HEALBUG_BEAM_GLOW_COLOR)
		beam_quad(from, target, HEALBUG_BEAM_CORE_W, HEALBUG_BEAM_CORE_COLOR)
	}
	rlgl.End()
	rlgl.SetTexture(0)
	rl.EndBlendMode()
}

// One beam segment as a quad in the open rlgl QUADS batch: the a->c line fattened
// to `width` along its normal. Texcoords map the default white texture so the
// color comes through flat.
@(private = "file")
beam_quad :: proc(a, c: rl.Vector2, width: f32, col: rl.Color) {
	d := c - a
	length := math.sqrt(d.x * d.x + d.y * d.y)
	if length < 0.001 {
		return
	}
	n := rl.Vector2{-d.y, d.x} / length * (width / 2)
	rlgl.Color4ub(col.r, col.g, col.b, col.a)
	rlgl.TexCoord2f(0, 0)
	rlgl.Vertex2f(a.x - n.x, a.y - n.y)
	rlgl.TexCoord2f(0, 1)
	rlgl.Vertex2f(a.x + n.x, a.y + n.y)
	rlgl.TexCoord2f(1, 1)
	rlgl.Vertex2f(c.x + n.x, c.y + n.y)
	rlgl.TexCoord2f(1, 0)
	rlgl.Vertex2f(c.x - n.x, c.y - n.y)
}

@(private = "file")
healbug_draw_death :: proc(bug: Healing_Bug, assets: Boss_Assets) {
	frame := min(int(bug.death_time * HEALBUG_DEATH_FPS), HEALBUG_DEATH_FRAMES - 1)
	src := rl.Rectangle{f32(frame * HEALBUG_DEATH_CELL), 0, HEALBUG_DEATH_CELL, HEALBUG_DEATH_CELL}
	if bug.facing_left {
		src.width = -HEALBUG_DEATH_CELL
	}
	c := healbug_center(bug)
	w := f32(HEALBUG_DEATH_CELL)
	dst := rl.Rectangle{c.x - w / 2, c.y - w / 2, w, w}
	rl.DrawTexturePro(assets.bug_death, src, dst, {}, 0, rl.WHITE)
}

@(private = "file")
healbug_draw_health :: proc(bug: Healing_Bug) {
	w: f32 = HEALBUG_FRAME
	h: f32 = 2
	x := bug.box.x + bug.box.width / 2 - w / 2
	y := bug.box.y - HEALBUG_OFFSET_Y - 3
	frac := clamp(f32(bug.hp) / HEALBUG_MAX_HP, 0, 1)
	rl.DrawRectangleRec({x - 1, y - 1, w + 2, h + 2}, {0, 0, 0, 180})
	rl.DrawRectangleRec({x, y, w * frac, h}, {220, 60, 40, 255})
}
