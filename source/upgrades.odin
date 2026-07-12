// Powerups: permanent upgrades the player earns at Hol milestones. Crossing a
// milestone pauses the game and offers a choice of (up to) three upgrades drawn
// from the pool the player doesn't already own; the pick is applied and kept for
// the rest of the run. The pool grows over time -- add an Upgrade variant and its
// Upgrade_Info entry, and the choice screen picks it up automatically.

package game

import rl "vendor:raylib"

// Every upgrade in the pool. Used as an index into the player's `upgrades` set and
// the `upgrade_info` table, so a new powerup is just a new variant here plus its
// entry below (and wherever its effect is checked).
Upgrade :: enum {
	Daring_Dash,
	Vitality,
	Flashbang,
	Poison_Cocktail,
	Mission_Critical,
	Extra_Aura,
	Bounce_Around,
	Status_Quo,
	Sniper,
}

// Display copy for one upgrade. `desc` is drawn with raylib's multiline DrawText,
// so embedded newlines hard-wrap it to fit the choice card.
Upgrade_Info :: struct {
	name: cstring,
	desc: cstring,
}

upgrade_info := [Upgrade]Upgrade_Info {
	.Daring_Dash =  {
		name = "DARING DASH",
		desc = "Your dash reflects\nincoming projectiles\nback at the enemy\nthat fired them.\n\nFlamethrowers are\nunaffected.",
	},
	.Vitality =  {
		name = "VITALITY",
		desc = "Toughen up:\n+25 to your\nmaximum health.",
	},
	.Flashbang =  {
		name = "FLASHBANG",
		desc = "Your special becomes\na flash grenade that\nstuns every enemy\nin sight for 5s.",
	},
	.Poison_Cocktail =  {
		name = "POISON COCKTAIL",
		desc = "Your special becomes\na venom bottle that\nshatters on impact:\n15 damage, plus 11\nmore poison damage\nover 4 seconds.",
	},
	.Mission_Critical =  {
		name = "MISSION CRITICAL",
		desc = "Your primary attack\nprojectiles have a\n3% chance to deal\ncritical damage.",
	},
	.Extra_Aura =  {
		name = "EXTRA AURA",
		desc = "+10 aura to\nyour shield.",
	},
	.Bounce_Around =  {
		name = "BOUNCE AROUND",
		desc = "Your primary attack\nprojectiles ricochet\nto the nearest enemy\nin view, up to two\ntimes.",
	},
	.Status_Quo =  {
		name = "STATUS QUO",
		desc = "Your primary attack\ndeals double damage\nto enemies suffering\na status effect\n(stun or poison).",
	},
	.Sniper =  {
		name = "SNIPER",
		desc = "Hold fire to charge\na piercing laser;\nrelease to fire it:\n16 base damage to\nall in its path. The\nboss stops it.\n\nYour rifle no longer\nautofires.",
	},
}

// Mutually exclusive picks: owning either keeps the other out of the offer.
// Sniper rewires the rifle away from autofired projectiles, so Bounce Around's
// ricochet would have nothing to act on.
@(private = "file")
upgrade_excluded :: proc(u: Upgrade, owned: [Upgrade]bool) -> bool {
	#partial switch u {
	case .Sniper:
		return owned[.Bounce_Around]
	case .Bounce_Around:
		return owned[.Sniper]
	}
	return false
}

// Total Hol earned at which an upgrade is offered. Each threshold the player's
// banked Hol crosses arms one offer; past the last one, no more are granted.
UPGRADE_MILESTONES :: [?]int{40, 100, 210}

MAX_UPGRADE_CHOICES :: 3

// Choice-screen layout, in screen pixels.
UPGRADE_CARD_W :: 240
UPGRADE_CARD_H :: 300
UPGRADE_CARD_GAP :: 28

// Open the upgrade choice screen with up to three upgrades the player doesn't yet
// own. The unowned pool is shuffled and the first few taken, so once the pool grows
// past three the offer is a random draw rather than always the same lowest variants.
// Freezes the world (see update()) until a pick is made. With nothing left to offer,
// the prompt is simply dismissed without a screen.
upgrade_choice_open :: proc() {
	g.upgrades_pending -= 1

	pool: [len(Upgrade)]Upgrade
	pool_n := 0
	for u in Upgrade {
		if !g.player.upgrades[u] && !upgrade_excluded(u, g.player.upgrades) {
			pool[pool_n] = u
			pool_n += 1
		}
	}

	// Fisher-Yates shuffle so any unowned upgrade has an equal shot at the slots.
	for i := pool_n - 1; i > 0; i -= 1 {
		j := int(rl.GetRandomValue(0, i32(i)))
		pool[i], pool[j] = pool[j], pool[i]
	}

	n := min(pool_n, MAX_UPGRADE_CHOICES)
	for i in 0 ..< n {
		g.upgrade_choices[i] = pool[i]
	}
	g.upgrade_n = n
	g.upgrade_sel = 0
	g.choosing_upgrade = n > 0
}

// Drive the choice screen: move the highlight, or confirm a pick (which grants the
// upgrade and resumes play). Number keys jump straight to a card; the mouse can
// hover to highlight and click to confirm.
upgrade_choice_update :: proc() {
	// Mouse hover re-targets the highlight; a click on a card confirms it.
	mouse := rl.GetMousePosition()
	for i in 0 ..< g.upgrade_n {
		if rl.CheckCollisionPointRec(mouse, upgrade_card_rect(i)) {
			if g.upgrade_sel != i {
				rl.PlaySound(sfx.ui_nav)
			}
			g.upgrade_sel = i
			if rl.IsMouseButtonPressed(.LEFT) {
				rl.PlaySound(sfx.ui_confirm)
				upgrade_choice_confirm()
				return
			}
		}
	}

	if nav := input_menu_nav(); nav != 0 {
		g.upgrade_sel = (g.upgrade_sel + nav + g.upgrade_n) % g.upgrade_n
	}

	if idx := input_menu_index(); idx >= 1 && idx <= g.upgrade_n {
		g.upgrade_sel = idx - 1
		rl.PlaySound(sfx.ui_confirm)
		upgrade_choice_confirm()
		return
	}

	if input_menu_confirm() {
		upgrade_choice_confirm()
	}
}

@(private = "file")
upgrade_choice_confirm :: proc() {
	picked := g.upgrade_choices[g.upgrade_sel]
	g.player.upgrades[picked] = true
	// Picking an upgrade fully restores health, to its new ceiling -- so a Vitality
	// pick heals the headroom it adds rather than leaving it unfilled.
	g.player.hp = player_max_hp(g.player)
	// Extra Aura's bonus is granted as current aura too, topping off the shield to
	// its new, higher cap rather than leaving the added headroom empty.
	if picked == .Extra_Aura {
		g.player.aura += EXTRA_AURA_BONUS
	}
	g.choosing_upgrade = false
}

// The screen rect for choice card `i`, centered as a row so both the hit-test and
// the draw agree on where each card sits.
@(private = "file")
upgrade_card_rect :: proc(i: int) -> rl.Rectangle {
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	row_w := f32(g.upgrade_n) * UPGRADE_CARD_W + f32(g.upgrade_n - 1) * UPGRADE_CARD_GAP
	x0 := (sw - row_w) / 2
	y := (sh - UPGRADE_CARD_H) / 2
	return {x0 + f32(i) * (UPGRADE_CARD_W + UPGRADE_CARD_GAP), y, UPGRADE_CARD_W, UPGRADE_CARD_H}
}

// Dim the frozen world and lay out the choice cards. The highlighted card gets a
// brighter frame; each card shows its number key, name, and wrapped description.
upgrade_choice_draw :: proc() {
	w := rl.GetScreenWidth()
	h := rl.GetScreenHeight()
	rl.DrawRectangle(0, 0, w, h, {0, 0, 0, 180})

	title: cstring = "CHOOSE AN UPGRADE"
	tsize: i32 = 32
	tw := rl.MeasureText(title, tsize)
	header_y := i32(upgrade_card_rect(0).y) - tsize - 24
	rl.DrawText(title, w / 2 - tw / 2, header_y, tsize, {235, 245, 255, 255})

	for i in 0 ..< g.upgrade_n {
		card := upgrade_card_rect(i)
		info := upgrade_info[g.upgrade_choices[i]]
		selected := i == g.upgrade_sel

		bg := selected ? rl.Color{40, 55, 80, 255} : rl.Color{24, 30, 44, 235}
		border := selected ? rl.Color{255, 220, 120, 255} : rl.Color{90, 110, 140, 255}
		rl.DrawRectangleRec(card, bg)
		rl.DrawRectangleLinesEx(card, selected ? 3 : 2, border)

		ix := i32(card.x) + 16
		// Number-key hint pinned to the card's top-left.
		rl.DrawText(rl.TextFormat("%d", i32(i + 1)), ix, i32(card.y) + 12, 22, {150, 170, 200, 255})

		nsize: i32 = 22
		nw := rl.MeasureText(info.name, nsize)
		rl.DrawText(info.name, i32(card.x + card.width / 2) - nw / 2, i32(card.y) + 52, nsize, {255, 230, 140, 255})

		rl.DrawText(info.desc, ix, i32(card.y) + 104, 16, {210, 220, 235, 255})
	}

	prompt: cstring = "1-3 / move + Enter / click to choose"
	psize: i32 = 16
	pw := rl.MeasureText(prompt, psize)
	footer_y := i32(upgrade_card_rect(0).y + UPGRADE_CARD_H) + 20
	rl.DrawText(prompt, w / 2 - pw / 2, footer_y, psize, {180, 195, 215, 255})

	draw_cursor() // the OS cursor is hidden, so keep our reticle for mouse picks
}
