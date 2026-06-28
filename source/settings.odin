package game

import rl "vendor:raylib"

// Player-adjustable settings, surfaced through the options menu. Held in memory
// for the session -- there's no on-disk persistence yet, so these reset to their
// defaults each launch. The options menu writes these fields directly and the
// systems that read them (input aiming, audio volumes) pick the change up live.
Settings :: struct {
	master_volume: f32, // 0..1, scales everything via rl.SetMasterVolume
	music_volume:  f32, // 0..1, the looping theme
	sfx_volume:    f32, // 0..1, every one-shot effect
	aim_deadzone:  f32, // radial dead zone for the gamepad aim stick, 0..1
}

settings: Settings

// Bounds and default for the aim dead-zone knob. Min stays above zero so a stick
// with a little rest drift never aims on its own; max caps it before the dead zone
// eats so much of the stick's travel that aiming feels mushy.
AIM_DEADZONE_MIN :: 0.05
AIM_DEADZONE_MAX :: 0.40
AIM_DEADZONE_DEFAULT :: 0.20

settings_init :: proc() {
	settings.master_volume = 1.0
	settings.music_volume = 1.0
	settings.sfx_volume = 1.0
	settings.aim_deadzone = AIM_DEADZONE_DEFAULT
}

// Push the current volume settings into raylib. Master scales the whole mix; the
// music stream and every sfx clip get their own level on top. Called once after the
// audio device is up and again whenever the options sliders move.
settings_apply_audio :: proc() {
	rl.SetMasterVolume(settings.master_volume)
	rl.SetMusicVolume(g.music, settings.music_volume)
	sound_set_volume(settings.sfx_volume)
}
