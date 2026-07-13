

package game

import rl "vendor:raylib"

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

// Mutually exclusive picks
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


UPGRADE_MILESTONES :: [?]int{40, 100, 210}

MAX_UPGRADE_CHOICES :: 3

UPGRADE_CARD_W :: 240
UPGRADE_CARD_H :: 300
UPGRADE_CARD_GAP :: 28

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

	// Fisher-Yates shuffle, then a stable sort by how often each upgrade has been
	// offered this run: the slots fill from the least-shown tier (shuffled within
	// it), so a passed-over upgrade only returns once fresher ones run out.
	for i := pool_n - 1; i > 0; i -= 1 {
		j := int(rl.GetRandomValue(0, i32(i)))
		pool[i], pool[j] = pool[j], pool[i]
	}
	for i in 1 ..< pool_n {
		u := pool[i]
		j := i
		for j > 0 && g.upgrade_offer_counts[pool[j - 1]] > g.upgrade_offer_counts[u] {
			pool[j] = pool[j - 1]
			j -= 1
		}
		pool[j] = u
	}

	n := min(pool_n, MAX_UPGRADE_CHOICES)
	for i in 0 ..< n {
		g.upgrade_choices[i] = pool[i]
		g.upgrade_offer_counts[pool[i]] += 1
	}
	g.upgrade_n = n
	g.upgrade_sel = 0
	g.choosing_upgrade = n > 0
}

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
	
    // the OS cursor is hidden, so keep our reticle for mouse picks
	draw_cursor() 
}
